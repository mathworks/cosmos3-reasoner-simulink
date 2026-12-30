classdef tCosmosClient < matlab.unittest.TestCase
    % Smoke tests for the CosmosClient transport layer.

    methods (TestClassSetup)
        function setupPath(testCase)
            import matlab.unittest.fixtures.PathFixture
            testCase.applyFixture(PathFixture( ...
                fullfile(fileparts(mfilename("fullpath")), "..")));
        end
    end

    methods (Test)
        function modelPropertyIsResolvedFromEndpoint(testCase)
            % Served model is resolved from the endpoint at construction; any served id is valid.
            cosmos = CosmosClient();

            % Log the model actually serving this session.
            fprintf("Served model: %s\n", cosmos.Model);

            testCase.verifyClass(cosmos.Model, "string", ...
                "Model must be a string.");
            testCase.verifyTrue(isscalar(cosmos.Model), ...
                "Model must be a scalar string.");
            testCase.verifyGreaterThan(strlength(strtrim(cosmos.Model)), 0, ...
                "Model must be resolved to a non-empty id from the endpoint.");
        end

        function textOnlyReturnsNonEmptyString(testCase)
            % The answer must be a non-empty string.
            userPrompt = "Describe a red ball on a table.";

            cosmos = CosmosClient();
            response = cosmos.call(userPrompt);   % {} images -> text-only

            testCase.verifyClass(response, "string", ...
                "call() must return a string.");
            testCase.verifyTrue(isscalar(response), ...
                "call() must return a scalar string.");
            testCase.verifyGreaterThan(strlength(strtrim(response)), 0, ...
                "Text-only call returned an empty response.");
        end

        function groundingPromptReturnsThreeBoxes(testCase)
            % Exercise role-separated grounding prompts and image transport.
            instructions = "You are an image-grounding assistant. Reply ONLY " + ...
                "with valid JSON. Return an array of objects with ""label"" " + ...
                "and ""bbox_2d"" as [x1, y1, x2, y2], normalized 0-1000.";
            userPrompt = "Find the red, green, and blue boxes in the image.";
            image = 255 * ones(128, 128, 3, "uint8");
            image(32:64, 12:36, 2:3) = 0;   % Red box
            image(32:64, 52:76, [1 3]) = 0; % Green box
            image(32:64, 92:116, 1:2) = 0;  % Blue box

            cosmos = CosmosClient();
            rawResponse = cosmos.call(userPrompt, {image}, ...
                Instructions=instructions);

            testCase.verifyClass(rawResponse, "string", ...
                "call() must return a string.");
            testCase.verifyTrue(isscalar(rawResponse), ...
                "call() must return a scalar string.");
            testCase.verifyGreaterThan(strlength(strtrim(rawResponse)), 0, ...
                "Grounding prompt returned an empty response.");
            detections = jsondecode(rawResponse);
            testCase.verifyEqual(numel(detections), 3, ...
                "Grounding response must contain all three colored boxes.");
            boxes = reshape([detections.bbox_2d], 4, []).';
            testCase.verifySize(boxes, [3, 4], ...
                "Each detection must include one four-coordinate bbox_2d.");
        end
    end
end
