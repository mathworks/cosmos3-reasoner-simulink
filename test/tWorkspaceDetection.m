classdef tWorkspaceDetection < matlab.unittest.TestCase
    % Offline tests for the optional WorkspaceDetection planning reasoner: layout prompt assembly, bin/table parsing, and per-scene caching from canned responses.
    % Run: runtests("test/tWorkspaceDetection.m")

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
        function preprocessBuildsLayoutPrompt(testCase)
            context = tWorkspaceDetection.makeContext(uint8(zeros(100, 200, 3)));
            reasoner = WorkspaceDetection();
            [image, userPrompt, instructions] = reasoner.preprocess(context);

            testCase.verifySize(image, [100, 200, 3]);   % small enough, no resize
            % The request and output contract live in Instructions; the user prompt
            % is empty (the cache-hit sentinel is an empty image list, not "").
            testCase.verifyEqual(userPrompt, "");
            testCase.verifyTrue(contains(instructions, """bin"""));
            testCase.verifyTrue(contains(instructions, """tables"""));
            testCase.verifyTrue(contains(instructions, "bin-picking"));
            testCase.verifyTrue(contains(instructions, "Overhead camera view"));
        end

        function postprocessParsesBinAndTables(testCase)
            % A bin box (normalized 0-1000) becomes a full-frame pixel ROI; two
            % table boxes become left-to-right-sorted normalized regions, mapped
            % through as-is (no margin or inset).
            context = tWorkspaceDetection.makeContext(uint8(zeros(1000, 1000, 3)));
            reasoner = WorkspaceDetection();
            rawResponse = ['{"bin":[300,300,700,700],', ...
                '"tables":[[800,400,950,700],[50,400,200,700]]}'];

            context = reasoner.postprocess(rawResponse, context);
            layout = context.Data.layout;

            % 1000x1000 frame: bin ROI maps 1:1 from normalized.
            testCase.verifyEqual(layout.binRoi, [300, 300, 700, 700]);
            % Tables sorted left-to-right (row 1 = leftmost), boxes as-is.
            testCase.verifySize(layout.tableRegions, [2, 4]);
            testCase.verifyEqual(layout.tableRegions(1, :), [50, 400, 200, 700]);
            testCase.verifyEqual(layout.tableRegions(2, :), [800, 400, 950, 700]);
        end

        function maxItemsCapsBinPlusTables(testCase)
            % MaxItems bounds bin + tables together: with the bin present, MaxItems=2
            % leaves room for only the single leftmost table.
            context = tWorkspaceDetection.makeContext(uint8(zeros(1000, 1000, 3)));
            reasoner = WorkspaceDetection(MaxItems=2);
            rawResponse = ['{"bin":[300,300,700,700],', ...
                '"tables":[[800,400,950,700],[50,400,200,700]]}'];

            context = reasoner.postprocess(rawResponse, context);
            layout = context.Data.layout;

            testCase.verifyEqual(layout.binRoi, [300, 300, 700, 700]);
            testCase.verifySize(layout.tableRegions, [1, 4]);
            testCase.verifyEqual(layout.tableRegions(1, :), [50, 400, 200, 700]);
        end

        function maxItemsBinAloneLeavesNoTableBudget(testCase)
            % MaxItems=1 with a bin present spends the whole budget on the bin, so no tables are kept.
            context = tWorkspaceDetection.makeContext(uint8(zeros(1000, 1000, 3)));
            reasoner = WorkspaceDetection(MaxItems=1);
            rawResponse = ['{"bin":[300,300,700,700],', ...
                '"tables":[[50,400,200,700]]}'];

            context = reasoner.postprocess(rawResponse, context);
            layout = context.Data.layout;

            testCase.verifyEqual(layout.binRoi, [300, 300, 700, 700]);
            testCase.verifyFalse(isfield(layout, 'tableRegions'));
        end

        function postprocessOmitsLayoutOnGarbage(testCase)
            % An unparseable / all-invalid response writes no context.Data.layout so
            % ObjectDetection falls back to no crop.
            context = tWorkspaceDetection.makeContext(uint8(zeros(100, 100, 3)));
            reasoner = WorkspaceDetection();
            context = reasoner.postprocess('not json', context);
            testCase.verifyFalse(isfield(context.Data, 'layout'));
        end

        function outputStructIsLayoutPrototype(testCase)
            reasoner = WorkspaceDetection();
            proto = reasoner.outputStruct();
            testCase.verifyEqual(sort(fieldnames(proto)), {'binRoi'; 'tableRegions'});
        end

        function preprocessReusesCacheOnIdenticalImage(testCase)
            % After a real parse, an identical frame is served from the cache:
            % preprocess returns the sentinel and postprocess("") restores the layout.
            frame   = repmat(uint8(magic(30)), 1, 1, 3);
            context = tWorkspaceDetection.makeContext(frame);
            reasoner = WorkspaceDetection();
            context = reasoner.postprocess('{"bin":[300,300,700,700]}', context);
            firstLayout = context.Data.layout;

            [images, userPrompt, instructions] = reasoner.preprocess(context);
            testCase.verifyEqual(userPrompt, "");
            testCase.verifyEqual(instructions, "");
            testCase.verifyEmpty(images);

            restored = reasoner.postprocess("", context);
            testCase.verifyEqual(restored.Data.layout, firstLayout);
        end

        function cacheReproducesAbsentLayout(testCase)
            % When the first call produced no layout, a cache hit must reproduce
            % that "no layout" outcome (not leak a stale field into context).
            frame   = repmat(uint8(magic(30)), 1, 1, 3);
            context = tWorkspaceDetection.makeContext(frame);
            reasoner = WorkspaceDetection();
            context = reasoner.postprocess('not json', context);   % caches "no layout"

            [images, ~, ~] = reasoner.preprocess(context);
            testCase.verifyEmpty(images);
            restored = reasoner.postprocess("", context);
            testCase.verifyFalse(isfield(restored.Data, 'layout'));
        end

        function preprocessRebuildsOnChangedImage(testCase)
            % A changed frame busts the cache: preprocess sends the image again.
            frame   = repmat(uint8(magic(30)), 1, 1, 3);
            context = tWorkspaceDetection.makeContext(frame);
            reasoner = WorkspaceDetection();
            % Prime the cache from the original frame.
            reasoner.postprocess('{"bin":[300,300,700,700]}', context);

            changed = tWorkspaceDetection.makeContext(frame + uint8(1));
            [images, ~, ~] = reasoner.preprocess(changed);
            % Non-sentinel (non-empty) image: the cache was busted.
            testCase.verifyNotEmpty(images);
        end
    end
end
