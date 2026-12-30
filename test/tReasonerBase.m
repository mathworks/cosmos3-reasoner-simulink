classdef tReasonerBase < matlab.unittest.TestCase
    % Offline tests for ReasonerBase Instructions: loading from the shipped or a custom text file, and composing the system prompt (Instructions + JSON rule).
    % Run: runtests("test/tReasonerBase.m")

    properties (Constant)
        % JsonRule - Expected tail of every system prompt (ReasonerBase.JsonRule is protected).
        JsonRule = "Reply ONLY with valid JSON. Do not include markdown code fences or explanatory text."
    end

    methods (TestClassSetup)
        function setupPath(testCase)
            import matlab.unittest.fixtures.PathFixture
            testCase.applyFixture(PathFixture( ...
                fullfile(fileparts(mfilename("fullpath")), "..")));
        end
    end

    methods (Static)
        function context = makeContext(images)
            context = struct( ...
                'Task',    "Sort the fittings.", ...
                'Images',  {images}, ...
                'Attempt', 1, ...
                'Data',    struct());
        end
    end

    methods (Test)
        function defaultInstructionsComeFromShippedFiles(testCase)
            % Each reasoner seeds Instructions from <ClassName>Instructions.txt: same words, wrapped lines unfolded, no trailing newline or CR.
            instructionsDir = fullfile(fileparts(mfilename("fullpath")), "..");
            reasoners = {WorkspaceDetection(), ObjectDetection(), TaskPlanner(), TaskVerifier()};
            for k = 1:numel(reasoners)
                instructions = reasoners{k}.Instructions;
                shipped = strip(string(fileread(fullfile(instructionsDir, class(reasoners{k}) + "Instructions.txt"))));
                testCase.verifyNotEqual(strlength(instructions), 0);
                testCase.verifyEqual(split(instructions), split(shipped));
                testCase.verifyLessThan(count(instructions, newline), count(shipped, newline));
                testCase.verifyFalse(contains(instructions, sprintf("\r")));
                testCase.verifyFalse(endsWith(instructions, newline));
            end
        end

        function instructionsFileOverridesDefault(testCase)
            % InstructionsFile= reads a custom text file; CRLF line endings normalize to LF.
            import matlab.unittest.fixtures.TemporaryFolderFixture
            folder   = testCase.applyFixture(TemporaryFolderFixture).Folder;
            filePath = fullfile(folder, "custom.txt");
            fid = fopen(filePath, "w");
            fwrite(fid, sprintf("Line one.\r\n\r\nLine two.\r\n"));
            fclose(fid);

            reasoner = TaskVerifier(InstructionsFile=filePath);

            testCase.verifyEqual(reasoner.Instructions, "Line one." + newline + newline + "Line two.");
        end

        function instructionsFileUnfoldsWrappedLines(testCase)
            % Wrapped continuation lines join with one space; blank lines and lines starting with -, {, or " keep their break.
            import matlab.unittest.fixtures.TemporaryFolderFixture
            folder   = testCase.applyFixture(TemporaryFolderFixture).Folder;
            filePath = fullfile(folder, "wrapped.txt");
            fid = fopen(filePath, "w");
            fwrite(fid, sprintf(['A wrapped\n    paragraph.\n\n' ...
                'Schema:\n  "key": a long\n      description\n' ...
                '{"pass": true}\n- item one\n  continued\n- item two\n']));
            fclose(fid);

            reasoner = TaskVerifier(InstructionsFile=filePath);

            testCase.verifyEqual(reasoner.Instructions, join([ ...
                "A wrapped paragraph."
                ""
                "Schema:"
                "  ""key"": a long description"
                "{""pass"": true}"
                "- item one continued"
                "- item two"], newline));
        end

        function instructionsAndFileAreExclusive(testCase)
            % Passing both Instructions= and InstructionsFile= is an error, not a silent precedence rule.
            filePath = fullfile(fileparts(mfilename("fullpath")), "..", "TaskVerifierInstructions.txt");
            testCase.verifyError(@() TaskVerifier(Instructions="x", InstructionsFile=filePath), ...
                "ReasonerBase:AmbiguousInstructions");
        end

        function overriddenInstructionsReplaceWholeSystemPrompt(testCase)
            % An Instructions override replaces the shipped text (schema included); only the JSON rule is appended after it.
            context  = tReasonerBase.makeContext({repmat(uint8(magic(30)), 1, 1, 3)});
            reasoner = WorkspaceDetection(Instructions="Custom scene.");

            [~, ~, systemPrompt] = reasoner.preprocess(context);

            testCase.verifyEqual(systemPrompt, "Custom scene." + newline + newline + tReasonerBase.JsonRule);
        end

        function labelVocabularyComesFromInstructions(testCase)
            % ObjectDetection's label vocabulary lives in its Instructions: the shipped text names the fittings, an override swaps them out.
            context = tReasonerBase.makeContext({repmat(uint8(magic(30)), 1, 1, 3)});
            [~, ~, shippedPrompt] = ObjectDetection().preprocess(context);
            [~, ~, customPrompt]  = ObjectDetection(Instructions="Shapes: bolt, nut, washer.").preprocess(context);

            testCase.verifyTrue(contains(shippedPrompt, "elbow"));
            testCase.verifyTrue(contains(customPrompt, "bolt, nut, washer"));
            testCase.verifyFalse(contains(customPrompt, "elbow"));
        end

        function emptyInstructionsAreSkipped(testCase)
            % Empty Instructions drop out of the system prompt, leaving only the JSON rule.
            frame    = repmat(uint8(magic(30)), 1, 1, 3);
            context  = tReasonerBase.makeContext({frame, frame});
            reasoner = TaskVerifier(Instructions="");

            [~, ~, systemPrompt] = reasoner.preprocess(context);

            testCase.verifyEqual(systemPrompt, tReasonerBase.JsonRule);
        end
    end
end
