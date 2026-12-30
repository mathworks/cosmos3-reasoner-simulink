function initPlannerCosmos()
% Assign IntelligentBinPickingCosmos workspace vars: MaxDetections and the three I/O buses.

    base = 'base';

    if evalin(base, "exist('MaxDetections','var')") == 1
        N = evalin(base, 'MaxDetections');
    else
        % Must match TaskPlanner.MaxDetections (the terminal reasoner produces
        % this many plan rows); the bus and the reasoner output would otherwise
        % disagree in a fresh session.
        N = 8;
        assignin(base, 'MaxDetections', N);
    end

    % --- cosmosTaskPlannerBus (output of Pixel Plan to World) ---
    % attempt is carried through from cosmosTaskPlanBus.
    elems(1)            = Simulink.BusElement;
    elems(1).Name       = 'attempt';
    elems(1).Dimensions = 1;
    elems(1).DataType   = 'double';

    elems(2)            = Simulink.BusElement;
    elems(2).Name       = 'count';
    elems(2).Dimensions = 1;
    elems(2).DataType   = 'double';

    elems(3)            = Simulink.BusElement;
    elems(3).Name       = 'boxes';
    elems(3).Dimensions = [N, 4];
    elems(3).DataType   = 'double';

    elems(4)            = Simulink.BusElement;
    elems(4).Name       = 'world_xyz';
    elems(4).Dimensions = [N, 3];
    elems(4).DataType   = 'double';

    elems(5)            = Simulink.BusElement;
    elems(5).Name       = 'depth_m';
    elems(5).Dimensions = [N, 1];
    elems(5).DataType   = 'double';

    elems(6)            = Simulink.BusElement;
    elems(6).Name       = 'height_m';
    elems(6).Dimensions = [N, 1];
    elems(6).DataType   = 'double';

    elems(7)            = Simulink.BusElement;
    elems(7).Name       = 'pick_order';
    elems(7).Dimensions = [N, 1];
    elems(7).DataType   = 'int32';

    elems(8)            = Simulink.BusElement;
    elems(8).Name       = 'drop_box_2d';
    elems(8).Dimensions = [N, 4];
    elems(8).DataType   = 'double';

    elems(9)            = Simulink.BusElement;
    elems(9).Name       = 'drop_xyz';
    elems(9).Dimensions = [N, 3];
    elems(9).DataType   = 'double';

    bus          = Simulink.Bus;
    bus.Elements = elems;

    assignin(base, 'cosmosTaskPlannerBus', bus);

    % --- cosmosTaskPlanBus (output of RobotReasonerBlock with Reasoner=TaskPlanner) ---
    % Point-based plan. pick_center / drop_center are pixel [x y] points (the
    % mode converts the model's normalized 0-1000 points to pixels). destination
    % is 1 (left table) / 2 (right table). Object identity (object_id, label)
    % stays in the mode's context and is not carried on the fixed-size bus.
    % attempt is the plan fire number (0 = no plan yet); Pixel Plan to World
    % projects only when it changes, and the Task Scheduler waits on it.
    pelems(1)            = Simulink.BusElement;
    pelems(1).Name       = 'attempt';
    pelems(1).Dimensions = 1;
    pelems(1).DataType   = 'double';

    pelems(2)            = Simulink.BusElement;
    pelems(2).Name       = 'count';
    pelems(2).Dimensions = 1;
    pelems(2).DataType   = 'double';

    pelems(3)            = Simulink.BusElement;
    pelems(3).Name       = 'pick_center';
    pelems(3).Dimensions = [N, 2];
    pelems(3).DataType   = 'double';

    pelems(4)            = Simulink.BusElement;
    pelems(4).Name       = 'drop_center';
    pelems(4).Dimensions = [N, 2];
    pelems(4).DataType   = 'double';

    pelems(5)            = Simulink.BusElement;
    pelems(5).Name       = 'pick_order';
    pelems(5).Dimensions = [N, 1];
    pelems(5).DataType   = 'int32';

    pelems(6)            = Simulink.BusElement;
    pelems(6).Name       = 'destination';
    pelems(6).Dimensions = [N, 1];
    pelems(6).DataType   = 'int32';

    pbus          = Simulink.Bus;
    pbus.Elements = pelems;
    assignin(base, 'cosmosTaskPlanBus', pbus);

    % --- cosmosVerifyResultBus (output of RobotReasonerBlock with Reasoner=TaskVerifier) ---
    % attempt:     verify fire number (0 = not verified yet); the Task
    %              Scheduler's freshness handshake
    % pass:        true = task succeeded, false = task failed
    % diagnostics: human-readable description; on failure lists unplaced
    %              objects by name/shape with approximate pixel location
    velems(1)            = Simulink.BusElement;
    velems(1).Name       = 'attempt';
    velems(1).Dimensions = 1;
    velems(1).DataType   = 'double';

    velems(2)            = Simulink.BusElement;
    velems(2).Name       = 'pass';
    velems(2).Dimensions = 1;
    velems(2).DataType   = 'boolean';

    velems(3)            = Simulink.BusElement;
    velems(3).Name       = 'diagnostics';
    velems(3).Dimensions = 1;
    velems(3).DataType   = 'string';

    vbus          = Simulink.Bus;
    vbus.Elements = velems;
    assignin(base, 'cosmosVerifyResultBus', vbus);
end
