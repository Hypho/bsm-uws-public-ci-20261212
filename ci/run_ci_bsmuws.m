function run_ci_bsmuws()
% Run public-source tests and couple the model, keeping results in runner temp.
    privateDir = getenv('BSM_CI_PRIVATE');
    assert(~isempty(privateDir), 'BSM-UWS CI working directory is missing.');
    resultDir = fullfile(privateDir, 'results');
    assert(isfolder(resultDir), 'BSM-UWS CI results directory is missing.');

    profile = getenv('BSM_CI_PROFILE');
    unitPassed = capture_stage(@test_bsmuws_fsm_step, resultDir, 'fsm-unit');
    if strcmp(profile, 'bootstrap') || strcmp(profile, 'candidate')
        if ~unitPassed
            error('BSMUWS:UnitFailed', 'Controller tests failed. Diagnostic bundle will be encrypted.');
        end
        if strcmp(profile, 'bootstrap')
            run_bootstrap_shard(privateDir, resultDir);
        else
            passed = capture_stage(@() simulate_candidate(privateDir), resultDir, 'fsm-candidate');
            if ~passed
                error('BSMUWS:CandidateFailed', 'Native candidate failed. Diagnostic bundle will be encrypted.');
            end
        end
        return;
    end
    openLoopPassed = capture_stage(@() simulate_case(privateDir, 'ol', ...
        'smoke', 1 / 24), resultDir, 'ol-smoke');
    fsmPassed = false;
    if unitPassed
        fsmPassed = capture_stage(@() simulate_case(privateDir, 'fsm', ...
            'smoke', 1 / 24), resultDir, 'fsm-smoke');
    end
    if ~(unitPassed && openLoopPassed && fsmPassed)
        error('BSMUWS:SmokeFailed', 'Native smoke check failed. Diagnostic bundle will be encrypted.');
    end

    if strcmp(profile, 'full')
        openLoopPassed = capture_stage(@() simulate_case(privateDir, 'ol', ...
            'full', 20), resultDir, 'ol-full');
        releaseControlPassed = capture_stage(@() simulate_case(privateDir, 'cl3', ...
            'full', 20), resultDir, 'cl3-full');
        fsmPassed = capture_stage(@() simulate_case(privateDir, 'fsm', ...
            'full', 20), resultDir, 'fsm-full');
        if ~(openLoopPassed && releaseControlPassed && fsmPassed)
            error('BSMUWS:FullFailed', 'Native 20-day run failed. Diagnostic bundle will be encrypted.');
        end
    end
end

function passed = capture_stage(action, resultDir, label)
    % Catch inside evalc so warnings, MATLAB exceptions and solver output all
    % remain in the captured string and are never printed in the run output.
    passed = false;
    transcript = evalc(['try; action(); passed = true;' ...
        'catch problem; disp(getReport(problem,''extended'',''hyperlinks'',''off'')); end']);
    write_text(fullfile(resultDir, [label '.log']), transcript);
    stage = struct('completed', passed);
    write_text(fullfile(resultDir, [label '.status.json']), jsonencode(stage));
end

function run_bootstrap_shard(privateDir, resultDir)
    shard = str2double(getenv('BSM_CI_SHARD'));
    assert(ismember(shard, 1:18), 'Invalid BSM-UWS bootstrap shard.');
    parameters = [ ...
        3.7, 1.5, 3.7, 0.7;
        2.5, 1.5, 3.7, 0.7;
        4.9, 1.5, 3.7, 0.7;
        3.7, 0.2, 3.7, 0.7;
        3.7, 2.8, 3.7, 0.7;
        3.7, 1.5, 2.4, 0.7;
        3.7, 1.5, 4.9, 0.7;
        3.7, 1.5, 3.7, 0.5;
        3.7, 1.5, 3.7, 0.9;
        4.9, 2.8, 3.7, 0.7;
        4.9, 1.5, 4.9, 0.7;
        4.9, 1.5, 3.7, 0.9;
        3.7, 2.8, 4.9, 0.7;
        3.7, 2.8, 3.7, 0.9;
        3.7, 1.5, 4.9, 0.9;
        4.1, 3.7, 4.4, 1.0];
    if shard == 17
        passed = capture_stage(@() simulate_case(privateDir, 'fsm', 'reference', 20), ...
            resultDir, 'fsm-reference');
    elseif shard == 18
        passed = capture_stage(@() simulate_case(privateDir, 'cl3', 'reference', 20), ...
            resultDir, 'cl3-reference');
    else
        phase = sprintf('bootstrap-%02d', shard);
        passed = capture_stage(@() simulate_case(privateDir, 'fsm', ...
            phase, 20, parameters(shard, :)), resultDir, ['fsm-' phase]);
    end
    if ~passed
        error('BSMUWS:BootstrapFailed', 'A native bootstrap case failed. Diagnostic bundle will be encrypted.');
    end
end

function simulate_candidate(privateDir)
    parameters = jsondecode(getenv('BSM_CI_PARAMETERS'));
    simulate_case(privateDir, 'fsm', 'candidate', 20, parameters);
end

function simulate_case(privateDir, mode, phase, horizon, parameters)
    label = [mode '-' phase];
    requestPath = fullfile(privateDir, ['request-' label '.json']);
    resultPath = fullfile(privateDir, 'results', [label '.json']);
    request = struct('case', mode, 'days', horizon, 'result_path', resultPath);
    if strcmp(mode, 'fsm')
        if nargin < 5
            parameters = [4.3, 2.7, 2.9, 0.8];
        end
        request.parameters = validate_parameters(parameters);
    end
    write_text(requestPath, jsonencode(request));

    previous = pwd;
    restore = onCleanup(@() cd(previous)); %#ok<NASGU>
    cd(fullfile(privateDir, ['model-' label]));
    evalin('base', 'clearvars');
    run_bsmuws_request(requestPath);
    metrics = jsondecode(fileread(resultPath));
    assert(isfield(metrics, 'completed') && isequal(metrics.completed, true), ...
        'Native case did not produce a completed metrics record.');
end

function row = validate_parameters(parameters)
    assert(isnumeric(parameters) && isreal(parameters) && isvector(parameters) && numel(parameters) == 4, ...
        'Parameters must be four numeric grid values.');
    row = double(parameters(:).');
    assert(all(isfinite(row)) && all(abs(row * 10 - round(row * 10)) <= 1e-8) && ...
        all(row >= [2.5, 0, 0, 0.5]) && all(row <= [5, 5, 5, 1]) && row(2) < row(3), ...
        'Parameters fall outside the public benchmark grid.');
end

function write_text(path, content)
    file = fopen(path, 'w', 'native', 'UTF-8');
    assert(file >= 0, 'Unable to write a private simulation record.');
    close = onCleanup(@() fclose(file)); %#ok<NASGU>
    fprintf(file, '%s\n', content);
end
