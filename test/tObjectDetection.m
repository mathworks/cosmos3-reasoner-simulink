classdef tObjectDetection < matlab.unittest.TestCase
    % Offline tests for the ObjectDetection planning reasoner: perception prompt assembly and inventory parsing from canned responses.
    % Run: runtests("test/tObjectDetection.m")

    methods (TestClassSetup)
        function setupPath(testCase)
            import matlab.unittest.fixtures.PathFixture
            testCase.applyFixture(PathFixture( ...
                fullfile(fileparts(mfilename("fullpath")), "..")));
        end
    end

    methods (Static)
        function context = makeContext(image)
            context = struct( ...
                'Task',           "Sort the fittings.", ...
                'Images',         {{image}}, ...
                'Attempt',        1, ...
                'Data',           struct());
        end
    end

    methods (Test)
        function preprocessBuildsPerceptionPrompt(testCase)
            context = tObjectDetection.makeContext(uint8(zeros(100, 200, 3)));
            reasoner = ObjectDetection();
            [image, userPrompt, instructions] = reasoner.preprocess(context);

            testCase.verifySize(image, [100, 200, 3]);   % small enough, no resize
            % The request and output contract live in Instructions; the user prompt
            % is empty (the cache-hit sentinel is an empty image list, not "").
            testCase.verifyEqual(userPrompt, "");
            testCase.verifyTrue(contains(instructions, """objects"""));
            testCase.verifyTrue(contains(instructions, "center_2d"));
            testCase.verifyTrue(contains(instructions, "bin-picking"));
            testCase.verifyTrue(contains(instructions, "Overhead camera view"));
        end

        function preprocessResizesToTarget(testCase)
            context = tObjectDetection.makeContext(uint8(zeros(1000, 2000, 3)));
            reasoner = ObjectDetection(ResizeImageTo=[320, 640]);
            image = reasoner.preprocess(context);
            % Frame resized to the requested [numrows numcols] target.
            testCase.verifyEqual(size(image, 1), 320);
            testCase.verifyEqual(size(image, 2), 640);
        end

        function preprocessResizeToNaNPreservesAspect(testCase)
            % A NaN in one slot lets imresize compute that dimension from the aspect ratio.
            context = tObjectDetection.makeContext(uint8(zeros(1000, 2000, 3)));
            reasoner = ObjectDetection(ResizeImageTo=[320, NaN]);
            image = reasoner.preprocess(context);
            testCase.verifyEqual(size(image, 1), 320);
            testCase.verifyEqual(size(image, 2), 640);   % width follows aspect
        end

        function postprocessBuildsSortedInventory(testCase)
            % Unordered objects get sorted top-to-bottom then left-to-right with object_NN ids in that order.
            context = tObjectDetection.makeContext(uint8(zeros(100, 100, 3)));
            reasoner = ObjectDetection();
            rawResponse = ['{"objects":[', ...
                '{"color":"green","shape":"tee","center_2d":[800,700],"label":"green tee fitting"},', ...
                '{"color":"blue","shape":"cross","center_2d":[200,100],"label":"blue cross fitting"},', ...
                '{"color":"red","shape":"elbow","center_2d":[600,100],"label":"red elbow fitting"}]}'];

            context = reasoner.postprocess(rawResponse, context);
            inventory = context.Data.inventory;

            testCase.verifyEqual(numel(inventory), 3);
            % Sorted by y then x: (200,100), (600,100), (800,700).
            testCase.verifyEqual(inventory(1).object_id, "object_01");
            testCase.verifyEqual(inventory(1).center_2d, [200, 100]);
            testCase.verifyEqual(inventory(1).label, "blue cross");
            testCase.verifyEqual(inventory(2).center_2d, [600, 100]);
            testCase.verifyEqual(inventory(3).center_2d, [800, 700]);
            testCase.verifyEqual(inventory(3).object_id, "object_03");
        end

        function postprocessSynthesizesLabelWhenMissing(testCase)
            context = tObjectDetection.makeContext(uint8(zeros(50, 50, 3)));
            reasoner = ObjectDetection();
            context = reasoner.postprocess( ...
                '{"objects":[{"color":"blue","shape":"cross","center_2d":[100,100]}]}', context);
            testCase.verifyEqual(context.Data.inventory(1).label, "blue cross");
        end

        function postprocessTriesAlternateCenterKeys(testCase)
            % point_2d is an accepted center key alongside center_2d.
            context = tObjectDetection.makeContext(uint8(zeros(50, 50, 3)));
            reasoner = ObjectDetection();
            context = reasoner.postprocess( ...
                '{"objects":[{"color":"red","shape":"elbow","point_2d":[400,500]}]}', context);
            testCase.verifyEqual(context.Data.inventory(1).center_2d, [400, 500]);
        end

        function postprocessAcceptsBboxPointAsCenter(testCase)
            % Nano sometimes emits a 2-value point under bbox_2d; keep it as the center.
            context = tObjectDetection.makeContext(uint8(zeros(50, 50, 3)));
            reasoner = ObjectDetection();
            context = reasoner.postprocess( ...
                '[{"center_2d":[205,694],"label":"gray elbow"},{"bbox_2d":[248,500],"label":"red straight"}]', context);
            testCase.verifyEqual(numel(context.Data.inventory), 2);
            labels = [context.Data.inventory.label];
            testCase.verifyEqual(context.Data.inventory(labels == "red straight").center_2d, [248, 500]);
        end

        function postprocessTakesBboxBoxCenter(testCase)
            % A 4-value bbox_2d [x1 y1 x2 y2] yields its center; other lengths are dropped.
            context = tObjectDetection.makeContext(uint8(zeros(50, 50, 3)));
            reasoner = ObjectDetection();
            context = reasoner.postprocess( ...
                '[{"bbox_2d":[100,200,300,400],"label":"red tee"},{"bbox_2d":[1,2,3],"label":"green tee"}]', context);
            testCase.verifyEqual(numel(context.Data.inventory), 1);
            testCase.verifyEqual(context.Data.inventory(1).center_2d, [200, 300]);
        end

        function postprocessDropsObjectsWithoutCenter(testCase)
            context = tObjectDetection.makeContext(uint8(zeros(50, 50, 3)));
            reasoner = ObjectDetection();
            context = reasoner.postprocess( ...
                '{"objects":[{"color":"red","shape":"elbow"},{"color":"blue","shape":"tee","center_2d":[100,200]}]}', context);
            testCase.verifyEqual(numel(context.Data.inventory), 1);
            testCase.verifyEqual(context.Data.inventory(1).center_2d, [100, 200]);
        end

        function postprocessRepairsDroppedCenterKey(testCase)
            % Nano's dropped `_2d": [` (`"center_100, 694]`) is repaired back to a
            % valid center_2d, so the coordinates are kept, not dropped.
            context = tObjectDetection.makeContext(uint8(zeros(1000, 1000, 3)));
            reasoner = ObjectDetection();
            rawResponse = ['[', ...
                '{"center_2d": [200, 100], "label": "blue cross"},', ...
                '{"center_100, 694], "label": "gray elbow"},', ...
                '{"center_2d": [800, 700], "label": "green tee"}]'];

            context = reasoner.postprocess(rawResponse, context);
            inventory = context.Data.inventory;

            % All three survive; the repaired "gray elbow" keeps its [100, 694].
            testCase.verifyEqual(numel(inventory), 3);
            elbow = inventory([inventory.label] == "gray elbow");
            testCase.verifyEqual(numel(elbow), 1);
            testCase.verifyEqual(elbow.center_2d, [100, 694]);
        end

        function postprocessSalvagesRecordsAroundUnrepairableOne(testCase)
            % An unrepairable corrupt record fails whole-response jsondecode; the
            % parseable records are still recovered, not all dropped.
            context = tObjectDetection.makeContext(uint8(zeros(1000, 1000, 3)));
            reasoner = ObjectDetection();
            rawResponse = ['[', ...
                '{"center_2d": [200, 100], "label": "blue cross"},', ...
                '{"center_2d": [garbage], "label": "gray elbow"},', ...
                '{"center_2d": [800, 700], "label": "green tee"}]'];

            context = reasoner.postprocess(rawResponse, context);
            inventory = context.Data.inventory;

            % The unrepairable record is dropped; the other two survive.
            testCase.verifyEqual(numel(inventory), 2);
            testCase.verifyEqual(inventory(1).center_2d, [200, 100]);
            testCase.verifyEqual(inventory(2).center_2d, [800, 700]);
            testCase.verifyFalse(any([inventory.label] == "gray elbow"));
        end

        function postprocessHandlesEmptyOrGarbage(testCase)
            context = tObjectDetection.makeContext(uint8(zeros(50, 50, 3)));
            reasoner = ObjectDetection();

            emptyContext = reasoner.postprocess('{"objects":[]}', context);
            testCase.verifyEqual(numel(emptyContext.Data.inventory), 0);

            garbageContext = reasoner.postprocess('not json', context);
            testCase.verifyEqual(numel(garbageContext.Data.inventory), 0);
        end

        function outputStructIsEmptyInventoryPrototype(testCase)
            reasoner = ObjectDetection();
            proto = reasoner.outputStruct();
            testCase.verifyEqual(numel(proto), 0);
            testCase.verifyEqual(sort(fieldnames(proto)), ...
                {'center_2d'; 'label'; 'object_id'});
        end

        function preprocessReusesCacheOnIdenticalImage(testCase)
            % An identical frame is served from the cache: preprocess returns the sentinel and postprocess("") restores the inventory.
            frame   = repmat(uint8(magic(20)), 1, 1, 3);
            context = tObjectDetection.makeContext(frame);
            reasoner = ObjectDetection();

            context = reasoner.postprocess( ...
                '{"objects":[{"color":"blue","shape":"cross","center_2d":[100,200]}]}', context);
            firstInventory = context.Data.inventory;

            % Same frame -> cache-hit sentinel.
            [images, userPrompt, instructions] = reasoner.preprocess(context);
            testCase.verifyEqual(userPrompt, "");
            testCase.verifyEqual(instructions, "");
            testCase.verifyEmpty(images);

            % postprocess("") restores the cached inventory unchanged.
            restored = reasoner.postprocess("", context);
            testCase.verifyEqual(restored.Data.inventory, firstInventory);
        end

        function preprocessRebuildsOnChangedImage(testCase)
            % A changed frame busts the cache: preprocess sends the image again.
            frame   = repmat(uint8(magic(20)), 1, 1, 3);
            context = tObjectDetection.makeContext(frame);
            reasoner = ObjectDetection();
            % Prime the cache from the original frame.
            reasoner.postprocess( ...
                '{"objects":[{"color":"blue","shape":"cross","center_2d":[100,200]}]}', context);

            changed = tObjectDetection.makeContext(frame + uint8(1));
            [images, ~, ~] = reasoner.preprocess(changed);
            % Non-sentinel (non-empty) image: the cache was busted.
            testCase.verifyNotEmpty(images);
        end
    end
end
