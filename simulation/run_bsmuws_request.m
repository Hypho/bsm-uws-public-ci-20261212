function run_bsmuws_request(request_path)
% Run the published plant, network and river models in one native simulation.

request = jsondecode(fileread(request_path));
if isempty(ver('Simulink')) || ~license('test', 'Simulink')
    error('BSMUWS:SimulinkUnavailable', 'A usable desktop Simulink license is required.');
end
mode = string(request.case);
end_day = double(request.days);
if mode == "ol"
    model = 'bsmuws_ol';
else
    model = 'bsmuws_cl3';
end

mex_wall = tic;
prepare_mex();
mex_wall_s = toc(mex_wall);
rng(20261212, 'twister');
evalin('base', 'bsmuwsinit');
load_system(model);
cleanup = onCleanup(@() close_system(model, 0)); %#ok<NASGU>
if mode == "fsm"
    attach_bsmuws_fsm(model, double(request.parameters(:)));
end

% The release reports every five minutes. Keep that grid for its evaluators.
step = 1 / 288;
if abs(end_day / step - round(end_day / step)) > 1e-7
    error('BSMUWS:OutputGrid', 'End time must be a multiple of five simulated minutes.');
end
set_param(model, 'StartTime', '0', 'StopTime', sprintf('%.17g', end_day), ...
    'OutputOption', 'SpecifiedOutputTimes', ...
    'OutputTimes', sprintf('[0:1/288:%.17g]', end_day), ...
    'SimulationMode', 'rapid-accelerator', 'ReturnWorkspaceOutputs', 'off');
% Log the same physical reporting grid in each release To File sink.
sinks = find_system(model, 'LookUnderMasks', 'all', 'FollowLinks', 'on', 'BlockType', 'ToFile');
for i = 1:numel(sinks)
    set_param(sinks{i}, 'SampleTime', '1/288');
end

simulation = tic;
evalin('base', ['sim(''', model, ''');']);
simulation_wall_s = toc(simulation);
time = evalin('base', 'tout');
if numel(time) < 3 || abs(time(end) - end_day) > 1e-8
    error('BSMUWS:Incomplete', 'Full model did not complete its requested horizon.');
end

validation = tic;
metrics = evaluate_release(time, end_day);
metrics.completed = true;
metrics.case = char(mode);
metrics.simulated_days = end_day;
metrics.native_model = model;
metrics.simulink_mode = 'rapid-accelerator';
metrics.divider_version = 'native-through-quota-v2';
metrics.mex_setup_wall_s = mex_wall_s;
metrics.simulation_wall_s = simulation_wall_s;
metrics.evaluation_wall_s = toc(validation);
metrics.matlab_release = version('-release');
if mode == "fsm"
    metrics.parameters = request.parameters;
    metrics.controller_sample_min = 1;
    metrics.controller_measurement_delay_min = 1;
end

result = fopen(request.result_path, 'w');
if result < 0
    error('BSMUWS:WriteResult', 'Cannot write metrics JSON.');
end
close_result = onCleanup(@() fclose(result)); %#ok<NASGU>
fprintf(result, '%s\n', jsonencode(metrics));
end

function prepare_mex()
sources = dir('*.c');
assert(numel(sources) == 25, 'Unexpected native release source count.');
cache_root = getenv('BSM_LOCAL_MEX_CACHE');
cache = fullfile(cache_root, [version('-release'), '-', mexext]);
names = strings(numel(sources), 1);
for i = 1:numel(sources)
    [~, stem] = fileparts(sources(i).name);
    names(i) = string(stem) + "." + string(mexext);
end
if ~isempty(cache_root) && all(isfile(fullfile(cache, names)))
    addpath(cache, '-begin');
    return
end
mexall;
if ~isempty(cache_root)
    if ~isfolder(cache)
        mkdir(cache);
    end
    for i = 1:numel(names)
        if ~isfile(fullfile(cache, names(i)))
            copyfile(names(i), cache);
        end
    end
end
end

function result = evaluate_release(time, end_day)
% Same release equations as perf_bsmuws, with portable MAT reads and no plots.
files = dir(fullfile('files1', '*.mat'));
assert(~isempty(files), 'Native model produced no time series.');
for i = 1:numel(files)
    [~, label] = fileparts(files(i).name);
    data = load(fullfile(files(i).folder, files(i).name), label);
    trace = data.(label);
    trace_time = trace(1, :)';
    trace_index = round(trace_time * 288) + 1;
    assert(all(trace_index >= 1 & trace_index <= numel(time)) && ...
        all(abs(trace_time - time(trace_index)) <= 1e-8), 'Unexpected reporting timestamps for %s.', label);
    [grid, positions] = unique(trace_index, 'last');
    assert(isequal(grid(:), (1:numel(time))'), 'Incomplete reporting grid for %s.', label);
    assignin('base', label, trace(2:end, positions)');
end
assignin('base', 'startindex', 1);
assignin('base', 'stopindex', numel(time)-1);
assignin('base', 't', time);
assignin('base', 'time_eval', time(1:end-1));
assignin('base', 'sampletime', time(2)-time(1));
assignin('base', 'starttime', 0);
assignin('base', 'stoptime', end_day);
assignin('base', 'totalt', end_day);
evalin('base', 'perf_ovf; perf_river; perf_plant_wwtp;');

result.overflow_m3 = evalin('base', 'ovf1_eval(3) + ovf2_eval(3) + ovf4_eval(3) + ovf6_eval(3)');
result.all_sewer_overflow_m3 = evalin('base', 'ovf_eval(3)');
result.effluent_quality_index = evalin('base', 'EQI');
result.river_do_exceedance_h = evalin('base', 'exc_river(2)');
result.river_nh3_exceedance_h = evalin('base', 'exc_river(1)');
result.river_min_do = evalin('base', 'river_mindo');
result.river_max_nh3 = evalin('base', 'river_maxnh3');
end
