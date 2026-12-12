function attach_bsmuws_fsm(model, parameters)
% Attach the reconstructed controller to the released CL3 hydraulic graph.

station1 = [model '/Sewer1/Storage_no overflow'];
station2 = [model '/Sewer2/overflow_no_storage1'];
diversion4 = [model '/sewer4-6/storage_firstflush2'];
station4 = [diversion4 '/STFF'];
station6 = [model '/sewer7/storage-online'];
sensor_system = {station1, station2, station4, station6};
sensor_block = {'Demux2', 'Demux3', 'Demux2', 'Demux1'};

add_block('simulink/Signal Routing/Mux', [model '/FSM levels'], 'Inputs', '4');
for i = 1:4
    tag = sprintf('BSM_FSM_Stage_%d', i);
    goto = sprintf('FSM measure %d', i);
    from = sprintf('FSM level %d', i);
    add_block('simulink/Signal Routing/Goto', [sensor_system{i} '/' goto], ...
        'GotoTag', tag, 'TagVisibility', 'global');
    connect(sensor_system{i}, sensor_block{i}, 3, goto, 1);
    add_block('simulink/Signal Routing/From', [model '/' from], 'GotoTag', tag);
    connect(model, from, 1, 'FSM levels', i);
end

add_block('simulink/Sources/Constant', [model '/FSM parameters'], ...
    'Value', mat2str(parameters(:).', 17));
add_block('simulink/Sources/Clock', [model '/FSM day']);
controller = [model '/Martins controller'];
add_block('simulink/User-Defined Functions/MATLAB Function', controller);
machine = sfroot;
chart = machine.find('-isa', 'Stateflow.EMChart', 'Path', controller);
assert(isscalar(chart), 'Missing MATLAB Function controller chart.');
chart.Script = sprintf([ ...
    'function commands = control(levels, tuning, day)\n' ...
    '%%#codegen\n' ...
    'persistent state entered\n' ...
    'if isempty(state)\n' ...
    '    state = uint8([0 0 0 0]);\n' ...
    '    entered = zeros(1,4);\n' ...
    'end\n' ...
    '[commands, state, entered] = bsmuws_fsm_step(levels, tuning, day, state, entered);\n']);
chart.ChartUpdate = 'DISCRETE';
chart.SampleTime = '1/1440';  % one minute in native model days

% The C storage blocks mark their complete output vector as feedthrough.
% Sample the sensor vector once per minute, then use the previous sample.
add_block('simulink/Discrete/Unit Delay', [model '/FSM sampled measurements'], ...
    'SampleTime', '1/1440', ...
    'InitialCondition', '[INIT_storage1(6) INIT_storage2(6) INIT_storage4(6) INIT_storage6(6)]');
connect(model, 'FSM levels', 1, 'FSM sampled measurements', 1);
connect(model, 'FSM sampled measurements', 1, 'Martins controller', 1);
connect(model, 'FSM parameters', 1, 'Martins controller', 2);
connect(model, 'FSM day', 1, 'Martins controller', 3);
add_block('simulink/Signal Routing/Demux', [model '/FSM commands'], 'Outputs', '4');
connect(model, 'Martins controller', 1, 'FSM commands', 1);

actuators = {station1, station2, diversion4, station4};
for i = 1:4
    tag = sprintf('BSM_FSM_Command_%d', i);
    goto = sprintf('FSM command %d', i);
    add_block('simulink/Signal Routing/Goto', [model '/' goto], ...
        'GotoTag', tag, 'TagVisibility', 'global');
    connect(model, 'FSM commands', i, goto, 1);
    add_block('simulink/Signal Routing/From', [actuators{i} '/FSM command'], 'GotoTag', tag);
end

% Native pump inputs take m3/day. Valve 2 accepts a normalized opening.
pump_flow(station1, 'pumpCapacity1', 'Mux1');
replace_input(station2, 'Mux1', 2, 'FSM command');
pump_flow(station4, 'pumpCapacity4', 'Mux');

% The release divider takes the through-flow limit; the paper specifies flow
% towards ST4. Convert the requested diversion using the available inflow.
add_block('simulink/Signal Routing/Demux', [diversion4 '/FSM inflow'], 'Outputs', '[5 1]');
connect(diversion4, 'Sum4', 1, 'FSM inflow', 1);
add_block('simulink/Math Operations/Gain', [diversion4 '/FSM diversion flow'], 'Gain', 'Qthrottle');
connect(diversion4, 'FSM command', 1, 'FSM diversion flow', 1);
add_block('simulink/Math Operations/Sum', [diversion4 '/FSM through flow'], 'Inputs', '+-');
connect(diversion4, 'FSM inflow', 2, 'FSM through flow', 1);
connect(diversion4, 'FSM diversion flow', 1, 'FSM through flow', 2);
add_block('simulink/Discontinuities/Saturation', [diversion4 '/FSM nonnegative flow'], ...
    'LowerLimit', '0', 'UpperLimit', 'inf');
connect(diversion4, 'FSM through flow', 1, 'FSM nonnegative flow', 1);
replace_input(diversion4, 'Mux', 2, 'FSM nonnegative flow');
end

function pump_flow(system, capacity, mux)
add_block('simulink/Math Operations/Gain', [system '/FSM pump flow'], 'Gain', capacity);
connect(system, 'FSM command', 1, 'FSM pump flow', 1);
replace_input(system, mux, 2, 'FSM pump flow');
end

function connect(system, source, from_port, destination, to_port)
inputs = get_param([system '/' destination], 'PortHandles');
outputs = get_param([system '/' source], 'PortHandles');
add_line(system, outputs.Outport(from_port), inputs.Inport(to_port), 'autorouting', 'on');
end

function replace_input(system, target, to_port, source)
inputs = get_param([system '/' target], 'PortHandles');
line = get_param(inputs.Inport(to_port), 'Line');
assert(line ~= -1, 'Expected a connected release input for %s.', target);
previous = get_param(line, 'SrcPortHandle');
previous_name = get_param(get_param(previous, 'Parent'), 'Name');
previous_port = get_param(previous, 'PortNumber');
delete_line(system, sprintf('%s/%d', previous_name, previous_port), sprintf('%s/%d', target, to_port));
connect(system, source, 1, target, to_port);
end
