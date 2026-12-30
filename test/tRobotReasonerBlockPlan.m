classdef tRobotReasonerBlockPlan < matlab.unittest.TestCase
    % Live, model-based test that the plan RobotReasonerBlock in Simulink and the same three reasoners run as plain MATLAB produce structurally equal plans; skipped without a reachable endpoint.
    % Run: setenv("REASONER_BASE_URL",...) then runtests("test/tRobotReasonerBlockPlan.m")

    properties (Constant)
        % The reported task: two leftmost -> left table, two rightmost -> right.
        % Task = "Move two leftmost fittings to the left table." + ...
        %        "Move two rightmost fittings to the right table";

        Task = "Move the leftmost fitting to the left table." +...
            "Move the centermost fitting to the right table";

        % The plan reasoning chain, wired exactly as the .slx plan block and the probe.
        ReasonerText = ...
            "{WorkspaceDetection(MaxItems=3), " + ...
            "ObjectDetection(), TaskPlanner()}"

        HarnessModel = "tRobotReasonerBlockPlanHarness"

        % Two independent live runs of the same deterministic reasoning chain agree on
        % pick/drop pixels to well under a pixel in practice; allow a few pixels
        % of slack for any non-determinism the server introduces.
        PointTolPx = 5

        % When true, write plan overlays for BOTH the Simulink block and the
        % MATLAB-chain run to results/ (picks yellow + #order, drops green,
        % pick->drop arrows). Flip on to eyeball the two plans side by side.
        Visualize = true
    end

    properties
        RepoRoot
        Image
        HasEndpoint (1,1) logical = false
    end

    methods (TestClassSetup)
        function setupPath(testCase)
            import matlab.unittest.fixtures.PathFixture
            testCase.RepoRoot = fullfile(fileparts(mfilename("fullpath")), "..");
            testCase.applyFixture(PathFixture(testCase.RepoRoot));
        end

        function loadScene(testCase)
            testCase.Image = imread(fullfile(testCase.RepoRoot, "images", "frame_rgb.png"));
        end

        function registerBus(~)
            % Register cosmosTaskPlanBus and MaxDetections in the base workspace so the harness output datatype resolves.
            initPlannerCosmos;
        end

        function probeEndpoint(testCase)
            % Set HasEndpoint by trying to construct a CosmosClient, so the live test can skip cleanly when the endpoint is down.
            try
                CosmosClient();
                testCase.HasEndpoint = true;
            catch err
                testCase.HasEndpoint = false;
                testCase.log(1, "No reachable Cosmos endpoint (" + err.identifier + ...
                    "); the live block-vs-MATLAB comparison will be skipped.");
            end
        end
    end

    methods (Test)
        function blockPlanMatchesMatlabChain(testCase)
            % The Simulink block and the individually-run 3-reasoner MATLAB chain produce the same plan for the reported task.
            testCase.assumeTrue(testCase.HasEndpoint, ...
                "Requires a reachable REASONER_BASE_URL endpoint.");

            blockPlan  = testCase.runBlockHarness();
            chainPlan = testCase.runMatlabChain();

            % The block and the MATLAB chain are two INDEPENDENT live inference
            % runs; vLLM is not bit-reproducible, even at temperature 0, so the
            % intra-table pick order and the exact drop pixel vary run to run (the
            % drop pixel also rides on WorkspaceDetection's per-run table box).
            % The stable, meaningful invariants are compared instead: same object
            % SET (matched by pick point, order-independent), same per-object
            % destination, and each drop landing on the destination's table side.

            n = blockPlan.count;
            testCase.verifyEqual(blockPlan.count, chainPlan.count, ...
                "Block and the MATLAB chain must pick the same number of objects.");
            testCase.assertGreaterThan(n, 0, ...
                "Live plan is empty; cannot compare (endpoint returned no picks).");

            % Zero-padding beyond count on the fixed-size bus.
            testCase.verifyEqual(blockPlan.pick_order(n+1:end), ...
                zeros(numel(blockPlan.pick_order)-n, 1, "int32"), ...
                "Rows beyond count must stay zero-padded.");
            testCase.verifyEqual(sort(double(blockPlan.pick_order(1:n))), (1:n)', ...
                "pick_order must be a 1..count permutation.");

            % Match each block pick to the nearest MATLAB-chain pick. pick_center is
            % pick_location_2d in pixels -- the inventory pick point -- so a
            % close match means the SAME object was selected (object_id/label are
            % off the bus; object_id is carried on the MATLAB-chain side for the report).
            matchChain = zeros(n, 1);
            for k = 1:n
                dists = vecnorm(chainPlan.pick_center(1:n, :) - blockPlan.pick_center(k, :), 2, 2);
                [best, matchChain(k)] = min(dists);
                testCase.verifyLessThanOrEqual(best, testCase.PointTolPx, ...
                    sprintf("Block pick #%d (%.0f,%.0f px) has no MATLAB-chain counterpart " + ...
                    "within %g px -- the two runs chose different objects.", ...
                    k, blockPlan.pick_center(k, 1), blockPlan.pick_center(k, 2), testCase.PointTolPx));
            end
            testCase.verifyNumElements(unique(matchChain), n, ...
                "Block and MATLAB-chain picks must be the SAME set of objects (1:1 match).");

            % Per matched object: same destination, and the drop lands on that
            % table's side (left drops left-of-centre, right drops right-of-centre).
            imageWidth = size(testCase.Image, 2);
            for k = 1:n
                s = matchChain(k);
                testCase.verifyEqual(blockPlan.destination(k), chainPlan.destination(s), ...
                    sprintf("Object %s: block routed it to table %d, MATLAB chain to %d.", ...
                    chainPlan.object_id(s), blockPlan.destination(k), chainPlan.destination(s)));

                dropX = blockPlan.drop_center(k, 1);
                if blockPlan.destination(k) == 1   % left table
                    testCase.verifyLessThan(dropX, imageWidth/2, ...
                        sprintf("Object %s routed left but drop x=%.0f is not on the left side.", ...
                        chainPlan.object_id(s), dropX));
                else                                % right table
                    testCase.verifyGreaterThan(dropX, imageWidth/2, ...
                        sprintf("Object %s routed right but drop x=%.0f is not on the right side.", ...
                        chainPlan.object_id(s), dropX));
                end
            end

            if testCase.Visualize
                testCase.savePlanOverlay(blockPlan,  "block");
                testCase.savePlanOverlay(chainPlan, "matlab");
            end
        end
    end

    methods(Access=private)
        function plan = runBlockHarness(testCase)
            % Build a separate single-block model, sim it, and unpack the emitted cosmosTaskPlanBus.
            mdl = char(testCase.HarnessModel);
            if bdIsLoaded(mdl), close_system(mdl, 0); end
            testCase.addTeardown(@() tRobotReasonerBlockPlan.closeIfNeeded(mdl, false));

            new_system(mdl);
            load_system(mdl);

            % The block reads the frame from a Constant fed by a base-workspace
            % var; the task string feeds a String Constant block (which wants a
            % quoted literal).
            assignin("base", "tHarnessImage", testCase.Image);
            planner = [mdl '/Planner'];
            add_block("simulink/User-Defined Functions/MATLAB System", planner, ...
                System="RobotReasonerBlock");
            set_param(planner, Reasoner=char(testCase.ReasonerText));
            set_param(planner, BusName="cosmosTaskPlanBus");

            add_block("simulink/String/String Constant", [mdl '/Task'], ...
                String=['"' char(testCase.Task) '"']);
            add_block("simulink/Sources/Constant", [mdl '/Image'], Value="tHarnessImage");
            add_block("simulink/Sources/Constant", [mdl '/Trig'], ...
                Value="uint8(1)", OutDataTypeStr="uint8");
            add_block("simulink/Sinks/Out1", [mdl '/PlanOut']);

            add_line(mdl, "Task/1",    "Planner/1");
            add_line(mdl, "Image/1",   "Planner/2");
            add_line(mdl, "Trig/1",    "Planner/3");
            add_line(mdl, "Planner/1", "PlanOut/1");

            % Single step: the constant-high Trig is a rising edge at sim start, so the block fires once; log the bus.
            set_param(mdl, StopTime="0", SaveOutput="on", ...
                OutputSaveName="yout", SaveFormat="Dataset");

            simOut = sim(mdl);
            busValues = simOut.yout{1}.Values;

            % StopTime 0 -> one sample; squeeze any singleton time dim.
            plan = struct( ...
                "count",       squeeze(busValues.count.Data), ...
                "pick_center", squeeze(busValues.pick_center.Data), ...
                "drop_center", squeeze(busValues.drop_center.Data), ...
                "pick_order",  squeeze(busValues.pick_order.Data), ...
                "destination", squeeze(busValues.destination.Data));
        end

        function plan = runMatlabChain(testCase)
            % Run the three reasoners as plain MATLAB with a live client, repacked into the block's fixed-size shape.
            image = testCase.Image;
            [imageHeight, imageWidth, ~] = size(image);

            workspaceReasoner = WorkspaceDetection(MaxItems=3);
            detectReasoner    = ObjectDetection();
            planReasoner      = TaskPlanner();
            client            = CosmosClient();

            context = struct( ...
                "Task",           testCase.Task, ...
                "Images",         {{image}}, ...
                "Attempt",        1, ...
                "Data",           struct());

            context = tRobotReasonerBlockPlan.runReasoner(workspaceReasoner, client, context);
            context = tRobotReasonerBlockPlan.runReasoner(detectReasoner,    client, context);
            context = tRobotReasonerBlockPlan.runReasoner(planReasoner,      client, context);

            chainPlan = context.Data.plan;
            [~, order] = sort([chainPlan.pick_priority]);
            chainPlan = chainPlan(order);

            maxDetections = evalin("base", "MaxDetections");
            count       = numel(chainPlan);
            pickCenter  = zeros(maxDetections, 2);
            dropCenter  = zeros(maxDetections, 2);
            pickOrder   = zeros(maxDetections, 1, "int32");
            destination = zeros(maxDetections, 1, "int32");
            objectId    = strings(maxDetections, 1);
            for k = 1:count
                p = chainPlan(k);
                % Normalized 0-1000 [x y] -> pixels, matching TaskPlanner.postprocess.
                pickCenter(k, :)  = [p.pick_center_2d(1), p.pick_center_2d(2)] ./ 1000 .* [imageWidth, imageHeight];
                dropCenter(k, :)  = [p.drop_center_2d(1), p.drop_center_2d(2)] ./ 1000 .* [imageWidth, imageHeight];
                pickOrder(k)      = int32(p.pick_priority);
                destination(k)    = int32(p.destination);
                objectId(k)       = string(p.object_id);
            end

            plan = struct( ...
                "count",       count, ...
                "pick_center", pickCenter, ...
                "drop_center", dropCenter, ...
                "pick_order",  pickOrder, ...
                "destination", destination, ...
                "object_id",   objectId);
        end

        function savePlanOverlay(testCase, plan, tag)
            % Draw a plan overlay on the scene frame and write results/planOverlay_<tag>.png.
            resultsDir = fullfile(testCase.RepoRoot, "results");
            if ~isfolder(resultsDir)
                mkdir(resultsDir);
            end

            overlay = testCase.Image;
            n       = plan.count;
            if n > 0
                [imageHeight, imageWidth, ~] = size(overlay);
                radius   = max(6, round(min(imageHeight, imageWidth) * 0.010));
                fontSize = max(12, round(min(imageHeight, imageWidth) * 0.024));

                picks  = plan.pick_center(1:n, :);
                drops  = plan.drop_center(1:n, :);
                labels = strings(n, 1);
                for k = 1:n
                    side = "L";
                    if plan.destination(k) == 2, side = "R"; end
                    labels(k) = sprintf("#%d->%s", plan.pick_order(k), side);
                end

                overlay = insertShape(overlay, "line", [picks, drops], ...
                    Color="white", LineWidth=2);
                overlay = insertShape(overlay, "filled-circle", ...
                    [picks, repmat(radius, n, 1)], Color="yellow", Opacity=0.9);
                overlay = insertShape(overlay, "filled-circle", ...
                    [drops, repmat(radius, n, 1)], Color="green", Opacity=0.9);
                overlay = insertText(overlay, picks + [radius + 2, -(radius + 2)], ...
                    labels, FontSize=fontSize, BoxColor="black", ...
                    TextColor="yellow", BoxOpacity=0.6);
            end

            outFile = fullfile(resultsDir, "planOverlay_" + tag + ".png");
            imwrite(overlay, outFile);
            testCase.log(1, "Plan overlay (" + tag + ") written to " + outFile);
        end
    end

    methods (Static)
        function context = runReasoner(reasoner, client, context)
            [prepped, userPrompt, instructions] = reasoner.preprocess(context);
            if isempty(prepped)
                context = reasoner.postprocess("", context);   % cache-hit sentinel
            else
                rawResponse = client.call(userPrompt, prepped, Instructions=instructions);
                context = reasoner.postprocess(rawResponse, context);
            end
        end

        function closeIfNeeded(modelName, wasLoaded)
            if ~wasLoaded && bdIsLoaded(modelName)
                close_system(modelName, 0);
            end
        end
    end
end
