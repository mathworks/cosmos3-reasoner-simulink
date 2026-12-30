classdef tTaskPlanner < matlab.unittest.TestCase
    % Tests for the TaskPlanner (terminal) reasoner: plan validation against the inventory, identity/pick-point merge, drop points used as-is, and the re-plan on captured model frames (test/images/replan_*.png; the live case is skipped without a reachable endpoint).
    % Run: runtests("test/tTaskPlanner.m")

    methods (TestClassSetup)
        function setupPath(testCase)
            import matlab.unittest.fixtures.PathFixture
            testCase.applyFixture(PathFixture( ...
                fullfile(fileparts(mfilename("fullpath")), "..")));
        end
    end

    methods (Static)
        function data = decodeContextJson(userPrompt, task)
            % Split the planning user prompt into the task text and the trailing context JSON, assert the task leads, and decode the JSON.
            prefix = strtrim(task) + newline + newline;
            assert(startsWith(userPrompt, prefix), "User prompt must start with the task.");
            data = jsondecode(char(extractAfter(userPrompt, strlength(prefix))));
        end

        function context = makeContext(inventory)
            context = struct( ...
                'Task',           "Place all fittings on the tables.", ...
                'Images',         {{uint8(zeros(100, 100, 3))}}, ...
                'Attempt',        1, ...
                'Data',           struct('inventory', inventory));
        end

        function context = makeContextWithLayout(inventory)
            % Context whose Data.layout.tableRegions carries model-detected
            % table boxes (normalized 0-1000, sorted left-to-right).
            context = tTaskPlanner.makeContext(inventory);
            context.Data.layout = struct('tableRegions', [50 400 200 700; 800 400 950 700]);
        end

        function inventory = twoObjectInventory()
            inventory = struct( ...
                'label',     {"blue cross fitting", "green tee fitting"}, ...
                'center_2d', {[200, 100], [800, 700]}, ...
                'object_id', {"object_01", "object_02"});
        end

        function context = makeReplanContext()
            % Re-plan context on frames captured from IntelligentBinPickingCosmos ("Move all objects to the left table", actorSeed 1): attempt 1 planned all 8 parts to the left table, 4 stayed in the bin and the verifier failed. Inventory and table regions are the captured attempt-2 detections.
            imageDir = fullfile(fileparts(mfilename("fullpath")), "images");
            before = imread(fullfile(imageDir, "replan_before.png"));
            after  = imread(fullfile(imageDir, "replan_after.png"));
            inventory = struct( ...
                'label',     {"blue cross", "green straight", "red tee", "red straight"}, ...
                'center_2d', {[510, 448], [418, 572], [355, 575], [620, 711]}, ...
                'object_id', {"object_01", "object_02", "object_03", "object_04"});
            previousPlan = struct( ...
                'label', {"gray elbow", "cyan cross", "pink elbow", "blue cross", ...
                          "green straight", "green tee", "red tee", "red straight"}, ...
                'destination', 1);
            context = struct( ...
                'Task',     "Move all objects to the left table", ...
                'Images',   {{before, after}}, ...
                'Attempt',  2, ...
                'Data',     struct('inventory', inventory, ...
                    'layout', struct('tableRegions', [0 369 250 998; 753 365 1000 998])), ...
                'Previous', struct('plan', previousPlan));
        end

        function tf = hasEndpoint()
            % True when a CosmosClient can be constructed (the endpoint is reachable).
            try
                CosmosClient();
                tf = true;
            catch
                tf = false;
            end
        end
    end

    methods (Test)
        function postprocessValidatesAndMergesPlan(testCase)
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            rawResponse = ['[', ...
                '{"object_id":"object_02","destination":"right","pick_priority":2,"drop_center_2d":[880,600]},', ...
                '{"object_id":"object_01","destination":"left","pick_priority":1,"drop_center_2d":[100,600]}]'];

            context = reasoner.postprocess(rawResponse, context);
            plan = context.Data.plan;

            testCase.verifyEqual(numel(plan), 2);
            % Sorted by pick_priority: object_01 first.
            testCase.verifyEqual(plan(1).object_id, "object_01");
            testCase.verifyEqual(plan(1).pick_priority, 1);
            testCase.verifyEqual(plan(1).destination, 1);       % left -> 1
            % Identity/pick point come from the inventory (source of truth).
            testCase.verifyEqual(plan(1).label, "blue cross fitting");
            testCase.verifyEqual(plan(1).pick_center_2d, [200, 100]);
            testCase.verifyEqual(plan(2).object_id, "object_02");
            testCase.verifyEqual(plan(2).destination, 2);       % right -> 2
            testCase.verifyEqual(plan(2).pick_center_2d, [800, 700]);
        end

        function postprocessRepairsDroppedDropCenterKey(testCase)
            % Nano's dropped `_2d": [` (`"drop_center_100, 600]`) is repaired before
            % decoding, so the drop point is kept and the plan is not lost.
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            rawResponse = ['[', ...
                '{"object_id":"object_01","destination":"left","pick_priority":1,"drop_center_100, 600]},', ...
                '{"object_id":"object_02","destination":"right","pick_priority":2,"drop_center_2d":[880,600]}]'];

            context = reasoner.postprocess(rawResponse, context);
            plan = context.Data.plan;

            testCase.verifyEqual(numel(plan), 2);
            testCase.verifyEqual(plan(1).object_id, "object_01");
            testCase.verifyEqual(plan(1).drop_center_2d, [100, 600]);
        end

        function preprocessInjectsDetectedTableRegions(testCase)
            % When WorkspaceDetection populated layout.tableRegions, the context JSON carries the left/right regions (normalized 0-1000, as-is) with their precomputed centers.
            context = tTaskPlanner.makeContextWithLayout(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            [~, userPrompt, ~] = reasoner.preprocess(context);
            data = tTaskPlanner.decodeContextJson(userPrompt, context.Task);

            testCase.verifyEqual(data.tables.left.region(:).',  [50, 400, 200, 700]);
            testCase.verifyEqual(data.tables.left.center(:).',  [125, 550]);
            testCase.verifyEqual(data.tables.right.region(:).', [800, 400, 950, 700]);
            testCase.verifyEqual(data.tables.right.center(:).', [875, 550]);
        end

        function preprocessOmitsRegionsWithoutLayout(testCase)
            % With no layout (no WorkspaceDetection), the context JSON has the numbered inventory and no "tables" key.
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            [~, userPrompt, ~] = reasoner.preprocess(context);
            data = tTaskPlanner.decodeContextJson(userPrompt, context.Task);

            testCase.verifyFalse(isfield(data, 'tables'));
            testCase.verifyFalse(isfield(data, 'previous_plan'));
            testCase.verifyEqual([data.inventory.number], [1, 2]);
            testCase.verifyEqual(string({data.inventory.object_id}), ["object_01", "object_02"]);
        end

        function preprocessAddsPreviousAttemptOnRetry(testCase)
            % On a re-plan (context.Previous holds the first fire's Data), the context JSON carries the previous selection ({label, destination}) as a JSON array even for one entry.
            reasoner = TaskPlanner();
            first = reasoner.postprocess( ...
                '[{"object_id":"object_02","destination":"right","pick_priority":1,"drop_center_2d":[880,600]}]', ...
                tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory()));

            retry = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            retry.Previous = first.Data;
            [~, userPrompt, ~] = reasoner.preprocess(retry);
            data = tTaskPlanner.decodeContextJson(userPrompt, retry.Task);

            testCase.verifyEqual(numel(data.previous_plan), 1);
            testCase.verifyEqual(string(data.previous_plan(1).label), "green tee fitting");
            testCase.verifyEqual(string(data.previous_plan(1).destination), "right");
            testCase.verifyFalse(isfield(data, 'used_drop_points'));
        end

        function preprocessBuildsReplanRequestOnCapturedFrame(testCase)
            % On the captured after frame the re-plan request marks the remaining bin parts on the resized current frame and lists all 8 previously selected parts with their left destination.
            context = tTaskPlanner.makeReplanContext();
            reasoner = TaskPlanner(ResizeImageTo=[512, NaN]);
            [image, userPrompt, ~] = reasoner.preprocess(context);
            data = tTaskPlanner.decodeContextJson(userPrompt, context.Task);

            testCase.verifySize(image, [512, 911, 3]);   % 1280x720 -> 512 rows, ceil(910.2) cols
            testCase.verifyEqual(string({data.inventory.label}), ...
                ["blue cross", "green straight", "red tee", "red straight"]);
            testCase.verifyEqual(numel(data.previous_plan), 8);
            testCase.verifyEqual(unique(string({data.previous_plan.destination})), "left");
            testCase.verifyEqual(data.tables.left.center(:).', [125, 684]);
        end

        function replanSendsRemainingPartsToPreviousDestination(testCase)
            % Live: on the captured after frame, Cosmos re-plans every part still in the bin to the left table, the destination previous_plan gave it. Asserts invariants only (vLLM is not bit-reproducible).
            testCase.assumeTrue(tTaskPlanner.hasEndpoint(), ...
                "Requires a reachable REASONER_BASE_URL endpoint.");
            context = tTaskPlanner.makeReplanContext();
            reasoner = TaskPlanner(ResizeImageTo=[512, NaN]);
            client = CosmosClient();

            [image, userPrompt, instructions] = reasoner.preprocess(context);
            rawResponse = client.call(userPrompt, image, Instructions=instructions);
            context = reasoner.postprocess(rawResponse, context);
            plan = context.Data.plan;

            testCase.verifyEqual(sort(string({plan.object_id})), ...
                sort(string({context.Data.inventory.object_id})), ...
                "Every part still in the bin must be re-planned: " + rawResponse);
            testCase.verifyEqual(unique([plan.destination]), 1, ...
                "Every re-planned part keeps its previous (left) destination.");
            dropCenters = vertcat(plan.drop_center_2d);
            leftTable = context.Data.layout.tableRegions(1, :);
            testCase.verifyTrue(all(dropCenters(:, 1) >= leftTable(1) & dropCenters(:, 1) <= leftTable(3) & ...
                dropCenters(:, 2) >= leftTable(2) & dropCenters(:, 2) <= leftTable(4)), ...
                "Drop points must land inside the left table region.");
            testCase.verifyEqual(context.Output.attempt, 2);
        end

        function postprocessUsesModelDropPointsAsIs(testCase)
            % In-range model drop points are passed through unchanged, neither snapped onto a region nor spaced apart.
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            rawResponse = ['[', ...
                '{"object_id":"object_01","destination":"left","pick_priority":1,"drop_center_2d":[10,900]},', ...
                '{"object_id":"object_02","destination":"right","pick_priority":2,"drop_center_2d":[990,100]}]'];

            context = reasoner.postprocess(rawResponse, context);
            plan = context.Data.plan;

            testCase.verifyEqual(plan(1).drop_center_2d, [10, 900]);
            testCase.verifyEqual(plan(2).drop_center_2d, [990, 100]);
        end

        function postprocessKeepsCoincidentDropPoints(testCase)
            % Two drops on the same point are left coincident: spacing them apart was removed scene-geometry logic.
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            rawResponse = ['[', ...
                '{"object_id":"object_01","destination":"left","pick_priority":1,"drop_center_2d":[100,500]},', ...
                '{"object_id":"object_02","destination":"left","pick_priority":2,"drop_center_2d":[100,500]}]'];

            context = reasoner.postprocess(rawResponse, context);
            plan = context.Data.plan;

            testCase.verifyEqual(plan(1).drop_center_2d, [100, 500]);
            testCase.verifyEqual(plan(2).drop_center_2d, [100, 500]);
        end

        function postprocessRejectsUnknownObjectId(testCase)
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            rawResponse = ['[{"object_id":"object_99","destination":"left",', ...
                '"pick_priority":1,"drop_center_2d":[100,500]}]'];
            testCase.verifyError(@() reasoner.postprocess(rawResponse, context), ...
                "TaskPlanner:UnknownObject");
        end

        function postprocessRejectsDuplicateObject(testCase)
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            rawResponse = ['[', ...
                '{"object_id":"object_01","destination":"left","pick_priority":1,"drop_center_2d":[100,500]},', ...
                '{"object_id":"object_01","destination":"right","pick_priority":2,"drop_center_2d":[880,500]}]'];
            testCase.verifyError(@() reasoner.postprocess(rawResponse, context), ...
                "TaskPlanner:DuplicateObject");
        end

        function postprocessRejectsNonConsecutivePriority(testCase)
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            rawResponse = ['[', ...
                '{"object_id":"object_01","destination":"left","pick_priority":1,"drop_center_2d":[100,500]},', ...
                '{"object_id":"object_02","destination":"right","pick_priority":3,"drop_center_2d":[880,500]}]'];
            testCase.verifyError(@() reasoner.postprocess(rawResponse, context), ...
                "TaskPlanner:NonConsecutivePriority");
        end

        function postprocessRejectsBadDestination(testCase)
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            rawResponse = ['[{"object_id":"object_01","destination":"middle",', ...
                '"pick_priority":1,"drop_center_2d":[100,500]}]'];
            testCase.verifyError(@() reasoner.postprocess(rawResponse, context), ...
                "TaskPlanner:BadDestination");
        end

        function postprocessEmptyPlanYieldsEmptyResult(testCase)
            % A task selecting nothing yields an empty plan (not an error) and a zero-count terminal output.
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner();
            context = reasoner.postprocess('[]', context);
            testCase.verifyEqual(numel(context.Data.plan), 0);
            testCase.verifyEqual(context.Output.count, 0);
        end

        function outputStructIsZeroPlanPrototype(testCase)
            % outputStruct returns the fixed-size zero-valued plan bus prototype.
            reasoner = TaskPlanner(MaxItems=3);
            proto = reasoner.outputStruct();
            % Field order must match cosmosTaskPlanBus; attempt 0 = no plan yet.
            testCase.verifyEqual(fieldnames(proto), ...
                {'attempt'; 'count'; 'pick_center'; 'drop_center'; 'pick_order'; 'destination'});
            testCase.verifyEqual(proto.attempt, 0);
            testCase.verifyEqual(proto.count, 0);
            testCase.verifySize(proto.pick_center, [3, 2]);
            testCase.verifySize(proto.drop_center, [3, 2]);
            testCase.verifyClass(proto.pick_order, "int32");
            testCase.verifyClass(proto.destination, "int32");
        end

        function postprocessPacksPixelConvertedOutput(testCase)
            % The terminal reasoner converts normalized 0-1000 pick/drop points to pixels and packs the fixed-size context.Output.
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner(MaxItems=4);
            rawResponse = ['[', ...
                '{"object_id":"object_01","destination":"left","pick_priority":1,"drop_center_2d":[100,600]},', ...
                '{"object_id":"object_02","destination":"right","pick_priority":2,"drop_center_2d":[880,600]}]'];

            context = reasoner.postprocess(rawResponse, context);
            out = context.Output;

            testCase.verifyEqual(out.attempt, 1);   % stamped from context.Attempt
            testCase.verifyEqual(fieldnames(out), fieldnames(reasoner.outputStruct()));
            testCase.verifyEqual(out.count, 2);
            % pick_center from inventory: object_01 [200,100] -> [20,10].
            testCase.verifyEqual(out.pick_center(1, :), [20, 10]);
            testCase.verifyEqual(out.pick_center(2, :), [80, 70]);   % [800,700] -> [80,70]
            testCase.verifyEqual(out.pick_order(1:2), int32([1; 2]));
            testCase.verifyEqual(out.destination(1:2), int32([1; 2]));
            % Rows beyond count stay zero-padded.
            testCase.verifyEqual(out.pick_center(3:4, :), zeros(2, 2));
        end

        function postprocessClampsToMaxItems(testCase)
            % More plan entries than MaxItems caps count and populates only the first MaxItems rows.
            context = tTaskPlanner.makeContext(tTaskPlanner.twoObjectInventory());
            reasoner = TaskPlanner(MaxItems=1);
            rawResponse = ['[', ...
                '{"object_id":"object_01","destination":"left","pick_priority":1,"drop_center_2d":[100,600]},', ...
                '{"object_id":"object_02","destination":"right","pick_priority":2,"drop_center_2d":[880,600]}]'];

            context = reasoner.postprocess(rawResponse, context);
            testCase.verifyEqual(context.Output.count, 1);
            testCase.verifySize(context.Output.pick_center, [1, 2]);
        end
    end
end
