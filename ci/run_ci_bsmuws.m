function run_ci_bsmuws()
% Run public-source tests and couple the model, keeping results in runner temp.
    privateDir = getenv('BSM_CI_PRIVATE');
    assert(~isempty(privateDir), 'BSM-UWS CI working directory is missing.');
    resultDir = fullfile(privateDir, 'results');
    assert(isfolder(resultDir), 'BSM-UWS CI results directory is missing.');

    unitPassed = capture_stage(@test_bsmuws_fsm_step, resultDir, 'fsm-unit');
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

    if strcmp(getenv('BSM_CI_PROFILE'), 'full')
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

function simulate_case(privateDir, mode, phase, horizon)
    label = [mode '-' phase];
    requestPath = fullfile(privateDir, ['request-' label '.json']);
    resultPath = fullfile(privateDir, 'results', [label '.json']);
    request = struct('case', mode, 'days', horizon, 'result_path', resultPath);
    if strcmp(mode, 'fsm')
        request.parameters = [4.3, 2.7, 2.9, 0.8];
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

function write_text(path, content)
    file = fopen(path, 'w', 'native', 'UTF-8');
    assert(file >= 0, 'Unable to write a private simulation record.');
    close = onCleanup(@() fclose(file)); %#ok<NASGU>
    fprintf(file, '%s\n', content);
end
