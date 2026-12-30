classdef tTaskVerifier < matlab.unittest.TestCase
    % Offline tests for the TaskVerifier reasoner: prompt assembly and response parsing from canned responses.
    % Run: runtests("test/tTaskVerifier.m")

    methods (TestClassSetup)
        function setupPath(testCase)
            import matlab.unittest.fixtures.PathFixture
            testCase.applyFixture(PathFixture( ...
                fullfile(fileparts(mfilename('fullpath')), '..')));
        end
    end

    methods (Static)
        function context = makeContext(task, images)
            % Minimal reasoning-chain context for reasoner tests.
            context = struct( ...
                'Task',           string(task), ...
                'Images',         {images}, ...
                'Attempt',        1, ...
                'Data',           struct());
        end
    end

    methods (Test)
        function preprocessBuildsPrompts(testCase)
            % Instructions carry scene + schema + JSON rule; user
            % prompt is the task clause; returned images are the before/after pair.
            before = uint8(cat(3, ones(3), 2*ones(3), 3*ones(3)));
            after  = uint8(cat(3, 4*ones(3), 5*ones(3), 6*ones(3)));
            context = tTaskVerifier.makeContext( ...
                "Place all elbow fittings on the right table.", {before, after});

            reasoner = TaskVerifier();
            [images, userPrompt, instructions] = reasoner.preprocess(context);

            testCase.verifyEqual(images{end}, after);
            testCase.verifyTrue(startsWith(userPrompt, "Task:"));
            testCase.verifyTrue(contains(userPrompt, "Place all elbow fittings"));
            testCase.verifyTrue(contains(instructions, "Image 1 is the scene before"));
            testCase.verifyTrue(contains(instructions, "Overhead camera view"));
            testCase.verifyTrue(contains(instructions, """pass"""));
            testCase.verifyTrue(contains(instructions, "valid JSON"));
        end

        function preprocessFallsBackWithoutTask(testCase)
            % With no task set the user prompt is a generic look-at instruction.
            context = tTaskVerifier.makeContext("", {uint8(zeros(2,2,3))});
            reasoner = TaskVerifier();
            [~, userPrompt, ~] = reasoner.preprocess(context);
            testCase.verifyEqual(userPrompt, "Look at the current scene image.");
        end

        function postprocessParsesPass(testCase)
            context = tTaskVerifier.makeContext("t", {uint8(zeros(2,2,3))});
            reasoner = TaskVerifier();
            context = reasoner.postprocess('{"pass": true, "diagnostics": "All placed."}', context);
            testCase.verifyTrue(context.Data.verify.pass);
            testCase.verifyEqual(context.Data.verify.diagnostics, "All placed.");
            % Terminal reasoner also writes context.Output (same shape as the bus).
            testCase.verifyTrue(context.Output.pass);
            testCase.verifyEqual(context.Output.diagnostics, "All placed.");
            testCase.verifyClass(context.Output.pass, "logical");
            testCase.verifyClass(context.Output.diagnostics, "string");
        end

        function outputStructIsZeroVerifyPrototype(testCase)
            reasoner = TaskVerifier();
            proto = reasoner.outputStruct();
            % Field order must match cosmosVerifyResultBus; attempt 0 = not verified yet.
            testCase.verifyEqual(fieldnames(proto), {'attempt'; 'pass'; 'diagnostics'});
            testCase.verifyEqual(proto.attempt, 0);
            testCase.verifyFalse(proto.pass);
            testCase.verifyEqual(proto.diagnostics, "Not verified yet");
        end

        function postprocessStampsAttempt(testCase)
            % The verdict carries the fire's context.Attempt (the Task Scheduler's freshness handshake).
            context = tTaskVerifier.makeContext("t", {uint8(zeros(2,2,3))});
            context.Attempt = 2;
            reasoner = TaskVerifier();
            context = reasoner.postprocess('{"pass": false, "diagnostics": "x"}', context);
            testCase.verifyEqual(context.Output.attempt, 2);
            testCase.verifyEqual(fieldnames(context.Output), fieldnames(reasoner.outputStruct()));
        end

        function postprocessParsesFail(testCase)
            context = tTaskVerifier.makeContext("t", {uint8(zeros(2,2,3))});
            reasoner = TaskVerifier();
            context = reasoner.postprocess( ...
                '{"pass": false, "diagnostics": "The red tee fitting was not placed."}', context);
            testCase.verifyFalse(context.Data.verify.pass);
            testCase.verifyEqual(context.Data.verify.diagnostics, ...
                "The red tee fitting was not placed.");
        end

        function postprocessFallsBackOnGarbage(testCase)
            % Unparseable answer -> safe pass=true, raw text as diagnostics, so
            % a downstream Task Scheduler is never blocked by a bad response.
            context = tTaskVerifier.makeContext("t", {uint8(zeros(2,2,3))});
            reasoner = TaskVerifier();
            raw = 'not json at all';
            context = reasoner.postprocess(raw, context);
            testCase.verifyTrue(context.Data.verify.pass);
            testCase.verifyEqual(context.Data.verify.diagnostics, string(raw));
        end

        function postprocessFallsBackOnMissingPassField(testCase)
            % Valid JSON without a pass field -> pass=true fallback.
            context = tTaskVerifier.makeContext("t", {uint8(zeros(2,2,3))});
            reasoner = TaskVerifier();
            context = reasoner.postprocess('{"diagnostics": "no verdict field"}', context);
            testCase.verifyTrue(context.Data.verify.pass);
            testCase.verifyEqual(context.Data.verify.diagnostics, "no verdict field");
        end

        function saveArtifactsWritesRawFramesPerAttempt(testCase)
            % SaveArtifacts writes the verdict pair plus the raw before/after frames, suffixed _attempt<N> on a re-fire.
            import matlab.unittest.fixtures.TemporaryFolderFixture
            folder = testCase.applyFixture(TemporaryFolderFixture).Folder;
            before = uint8(zeros(40, 60, 3));
            after  = uint8(255 * ones(40, 60, 3));
            context = tTaskVerifier.makeContext("t", {before, after});
            context.Attempt = 2;
            reasoner = TaskVerifier(SaveArtifacts=true, WriteArtifactsDir=folder);

            reasoner.postprocess('{"pass": false, "diagnostics": "x"}', context);

            stem = fullfile(folder, "stage_verify_attempt2");
            testCase.verifyTrue(isfile(stem + ".json"));
            testCase.verifyTrue(isfile(stem + ".png"));
            testCase.verifyEqual(imread(stem + "_before.png"), before);
            testCase.verifyEqual(imread(stem + "_after.png"), after);
        end
    end
end
