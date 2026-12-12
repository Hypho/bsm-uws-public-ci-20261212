function test_bsmuws_fsm_step()
% Independent transition checks for the reconstructed MATLAB controller.

    tuning = [4.3, 2.7, 2.9, 0.8];
    start = 7;
    dwell = 30 / 1440;
    beforeDwell = start + 29 / 1440;
    afterDwell = start + dwell;
    timeEntered = repmat(start, 1, 4);

    [u, state, entered] = bsmuws_fsm_step([2, 2, 2.7, 2.7], tuning, start, ...
        uint8(zeros(1, 4)), zeros(1, 4));
    assert(isequal(state, uint8([1, 1, 1, 1])));
    assert(isequal(entered, timeEntered));
    assert(isequal(u, [1, 1, 1, 1]));
    [~, stateBeforeDwell] = bsmuws_fsm_step([2, 2, 2.7, 2.7], tuning, ...
        beforeDwell, state, entered);
    assert(isequal(stateBeforeDwell, state));
    [u, state, entered] = bsmuws_fsm_step([2, 2, 2.7, 2.7], tuning, ...
        afterDwell, state, entered);
    assert(isequal(state, uint8([3, 2, 2, 3])));
    assert(isequal(u, [0.63, 0.5, 0.8, 0.63]));
    assert(all(entered == afterDwell));

    % Both pump charts. Columns below are intake and downstream water levels.
    for index = [1, 4]
        if index == 1
            sensors = [1, 3];
        else
            sensors = [3, 4];
        end
        states = [3, 2, 3, 4, 3, 5, 4, 2];
        levels = [2, 3.0; 2, 2.3; 2, 2.5; 2, 3.3; ...
            0.4, 2.8; 0.6, 2.8; 4.8, 3.3; 0.4, 4.0];
        times = [beforeDwell, afterDwell, afterDwell, afterDwell, ...
            beforeDwell, afterDwell, afterDwell, beforeDwell];
        expected = [2, 3, 4, 3, 5, 3, 1, 5];
        for n = 1:numel(states)
            prior = uint8([3, 2, 2, 3]);
            prior(index) = uint8(states(n));
            observations = [2, 2, 2.7, 2.7];
            observations(sensors) = levels(n, :);
            [~, successor] = bsmuws_fsm_step(observations, tuning, times(n), ...
                prior, timeEntered);
            assert(successor(index) == expected(n));
        end
    end

    % Strict inequalities preserve status on the threshold itself.
    prior = uint8([3, 2, 2, 3]);
    [~, state] = bsmuws_fsm_step([0.5 * 0.9, 2, tuning(2) * 1.1, 2.8], ...
        tuning, beforeDwell, prior, timeEntered);
    assert(isequal(state, prior));

    [u, state] = bsmuws_fsm_step([2, 4.8, 2.3, 4.8], tuning, afterDwell, ...
        prior, timeEntered);
    assert(state(2) == 1 && u(2) == 1);
    assert(state(3) == 1 && u(3) == 1);
    [~, state] = bsmuws_fsm_step([2, 2, 2.3, 2.7], tuning, afterDwell, ...
        prior, timeEntered);
    assert(state(2) == 3);
    [u, state] = bsmuws_fsm_step([2, 2, 3.1, 2.7], tuning, afterDwell, ...
        state, timeEntered);
    assert(state(2) == 2 && u(2) == 0.5);

    fprintf('BSM-UWS FSM transition checks passed.\n');
end
