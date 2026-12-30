classdef tRobotReasonerBlock < matlab.unittest.TestCase
    % Tests for the RobotReasonerBlock Reasoner property (a single reasoner or a cell array of them is accepted, anything else is rejected) and its rising-edge firing (needs a reachable endpoint, since setup resolves the Client).
    % Run: runtests("test/tRobotReasonerBlock.m")

    methods (TestClassSetup)
        function setupPath(testCase)
            import matlab.unittest.fixtures.PathFixture
            testDir = fileparts(mfilename("fullpath"));
            testCase.applyFixture(PathFixture(fullfile(testDir, "..")));
            testCase.applyFixture(PathFixture(fullfile(testDir, "helpers")));
        end
    end

    methods (Test)
        function acceptsSingleReasoner(testCase)
            block = RobotReasonerBlock(Reasoner=TaskVerifier());
            testCase.verifyClass(block.Reasoner, "TaskVerifier");
        end

        function acceptsReasoningChain(testCase)
            block = RobotReasonerBlock(Reasoner={ObjectDetection(), TaskPlanner()});
            testCase.verifyNumElements(block.Reasoner, 2);
        end

        function rejectsNonReasoner(testCase)
            testCase.verifyError(@() RobotReasonerBlock(Reasoner=42), ...
                "RobotReasonerBlock:InvalidReasoner");
        end

        function rejectsChainWithNonReasoner(testCase)
            testCase.verifyError(@() RobotReasonerBlock(Reasoner={ObjectDetection(), "TaskPlanner"}), ...
                "RobotReasonerBlock:InvalidReasoner");
        end

        function rejectsMissingReasonerAtSetup(testCase)
            % An unset Reasoner fails setup before any Client is resolved.
            block = RobotReasonerBlock();
            testCase.verifyError(@() setup(block, "task", zeros(1, 1, 3, "uint8"), uint8(0)), ...
                "RobotReasonerBlock:MissingReasoner");
        end

        function firesOnlyOnRisingEdge(testCase)
            % The chain fires on each 0 -> 1 edge only: not on a low first step, a held-high trigger, or a falling edge.
            testCase.assumeTrue(tRobotReasonerBlock.hasEndpoint(), ...
                "Requires a reachable REASONER_BASE_URL endpoint (setup resolves the Client).");
            block = RobotReasonerBlock(Reasoner=AttemptEchoReasoner());
            image = zeros(1, 1, 3, "uint8");

            trigger  = uint8([0 1 1 0 0 1 0]);
            expected =       [0 1 1 1 1 2 2];
            attempts = zeros(size(trigger));
            for k = 1:numel(trigger)
                out = block("task", image, trigger(k));
                attempts(k) = out.attempt;
            end
            testCase.verifyEqual(attempts, expected);
        end

        function firesOnHighFirstStep(testCase)
            % A trigger already high on the first step counts as a rising edge (LastTrigger starts at 0).
            testCase.assumeTrue(tRobotReasonerBlock.hasEndpoint(), ...
                "Requires a reachable REASONER_BASE_URL endpoint (setup resolves the Client).");
            block = RobotReasonerBlock(Reasoner=AttemptEchoReasoner());
            out = block("task", zeros(1, 1, 3, "uint8"), uint8(1));
            testCase.verifyEqual(out.attempt, 1);
        end
    end

    methods (Static, Access = private)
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
end
