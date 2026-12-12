function [commands, state, entered] = bsmuws_fsm_step(levels, tuning, timeDays, state, entered)
%BSMUWS_FSM_STEP Step the four Moore controllers reconstructed from Martins et al.
%   levels = [ST1 ST2 ST4 ST6] in meters.
%   tuning = [Lh Li1 Li2 Pdev] with Pdev expressed as a fraction.
%   timeDays and entered are elapsed simulation days.
%   commands = [Pump1 Valve2 Diversion4 Pump4], all normalized to 0..1.
%   Initialize state to uint8(zeros(1,4)) and entered to zeros(1,4).
%   Feed the returned state and entered back at the next discrete hit.
%   Diversion4 multiplies the CL3 through-flow quota at the ST4 divider.
%#codegen

    highLevel = tuning(1);
    lowLevel = tuning(2);
    upperLevel = tuning(3);
    diversion = tuning(4);
    st1 = levels(1);
    st2 = levels(2);
    st4 = levels(3);
    st6 = levels(4);
    dwellDays = 30 / (24 * 60);
    lower = 1 - 0.1;
    upper = 1 + 0.1;
    next = state;

    % Evaluate each chart once. The two pump charts have the same topology.
    next(1) = pumpState(state(1), st1, st4, highLevel, lowLevel, upperLevel, ...
        timeDays - entered(1) >= dwellDays - 1e-12, lower, upper);
    next(4) = pumpState(state(4), st4, st6, highLevel, lowLevel, upperLevel, ...
        timeDays - entered(4) >= dwellDays - 1e-12, lower, upper);

    % Figure 4. If both edges leave 2.2, prioritize high level at ST2.
    if state(2) == 0
        next(2) = uint8(1);
    elseif timeDays - entered(2) >= dwellDays - 1e-12
        switch state(2)
            case 1
                if st2 < highLevel * lower
                    next(2) = uint8(2);
                end
            case 2
                if st2 > highLevel * upper
                    next(2) = uint8(1);
                elseif st4 < lowLevel * lower
                    next(2) = uint8(3);
                end
            case 3
                if st4 > lowLevel * upper
                    next(2) = uint8(2);
                end
        end
    end

    % Figure 5. Return the fraction to apply to the native divider.
    if state(3) == 0
        next(3) = uint8(1);
    elseif timeDays - entered(3) >= dwellDays - 1e-12
        if state(3) == 1 && st6 < highLevel * lower
            next(3) = uint8(2);
        elseif state(3) == 2 && st6 > highLevel * upper
            next(3) = uint8(1);
        end
    end

    for index = 1:4
        if state(index) ~= next(index)
            entered(index) = timeDays;
        end
    end
    state = next;

    pumpCommandByState = [1, 0, 0.63, 1, 0];
    valve2CommandByState = [1, 0.5, 1];
    valve4CommandByState = [1, diversion];
    commands = [pumpCommandByState(state(1)), valve2CommandByState(state(2)), ...
        valve4CommandByState(state(3)), pumpCommandByState(state(4))];
end

function next = pumpState(current, intake, downstream, highLevel, lowLevel, ...
    upperLevel, dwellElapsed, lower, upper)
    next = current;
    switch current
        case 0
            next = uint8(1);
        case 1
            if dwellElapsed && intake < highLevel * lower
                next = uint8(3);
            end
        case 5
            if dwellElapsed && intake > 0.5 * upper
                next = uint8(3);
            end
        otherwise
            % Arrows that leave the central group precede its internal edges.
            % Immediate stop edges have no 30-minute label in the diagrams.
            if intake < 0.5 * lower
                next = uint8(5);
            elseif dwellElapsed && intake > highLevel * upper
                next = uint8(1);
            elseif current == 2 && dwellElapsed && downstream < lowLevel * lower
                next = uint8(3);
            elseif current == 3 && downstream > lowLevel * upper
                next = uint8(2);
            elseif current == 3 && dwellElapsed && downstream < upperLevel * lower
                next = uint8(4);
            elseif current == 4 && dwellElapsed && downstream > upperLevel * upper
                next = uint8(3);
            end
    end
end
