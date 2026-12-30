classdef AttemptEchoReasoner < ReasonerBase
% Test stub reasoner: skips the model call (cache-hit sentinel) and outputs the fire's context.Attempt, so a test can count RobotReasonerBlock fires.

    methods
        function [images, userPrompt, instructions] = preprocess(~, ~)
            % Return no images so the block skips the client call.
            images       = {};
            userPrompt   = "";
            instructions = "";
        end

        function context = postprocess(~, ~, context)
            % Echo the fire number into the terminal output.
            context.Output = struct('attempt', context.Attempt);
        end

        function outStruct = outputStruct(~)
            % Idle prototype: attempt 0 = never fired.
            outStruct = struct('attempt', 0);
        end
    end
end
