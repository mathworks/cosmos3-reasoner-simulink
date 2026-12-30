classdef tPixelPlanToWorldBlock < matlab.unittest.TestCase
    % Offline tests for pixelPlanToWorldBlock: it projects a plan only when the plan's attempt changes, and caches the result otherwise.
    % Run: runtests("test/tPixelPlanToWorldBlock.m")

    methods (TestClassSetup)
        function setupPath(testCase)
            import matlab.unittest.fixtures.PathFixture
            testCase.applyFixture(PathFixture( ...
                fullfile(fileparts(mfilename("fullpath")), "..")));
        end
    end

    methods (Static)
        function plan = makePlan(attempt, pickCenter)
            % One-object cosmosTaskPlanBus-shaped plan (8 rows) stamped with attempt.
            plan = TaskPlanner().outputStruct();
            plan.attempt = attempt;
            if ~isempty(pickCenter)
                plan.count            = 1;
                plan.pick_center(1, :) = pickCenter;
                plan.pick_order(1)     = int32(1);
            end
        end
    end

    methods (Test)
        function idlePlanIsNotProjected(testCase)
            % attempt 0 (the planner's idle output) leaves the zero-valued output in place.
            block = pixelPlanToWorldBlock();
            out = block(tPixelPlanToWorldBlock.makePlan(0, []), ones(720, 1280));
            testCase.verifyEqual(out.attempt, 0);
            testCase.verifyEqual(out.count, 0);
        end

        function projectsOnlyOnFreshPlan(testCase)
            % A new attempt is projected once; the same attempt returns the cached result even if the depth changes.
            block = pixelPlanToWorldBlock();
            plan  = tPixelPlanToWorldBlock.makePlan(1, [640, 360]);

            first = block(plan, ones(720, 1280));
            testCase.verifyEqual(first.attempt, 1);
            testCase.verifyEqual(first.count, 1);
            testCase.verifyEqual(first.depth_m(1), 1);

            cached = block(plan, 0.5 * ones(720, 1280));
            testCase.verifyEqual(cached, first);

            replan = block(tPixelPlanToWorldBlock.makePlan(2, [640, 360]), 0.5 * ones(720, 1280));
            testCase.verifyEqual(replan.attempt, 2);
            testCase.verifyEqual(replan.depth_m(1), 0.5);
        end

        function outputMatchesBusFieldOrder(testCase)
            % The projected struct's field order matches cosmosTaskPlannerBus (attempt first).
            initPlannerCosmos();
            bus = evalin("base", "cosmosTaskPlannerBus");
            block = pixelPlanToWorldBlock();
            out = block(tPixelPlanToWorldBlock.makePlan(1, [640, 360]), ones(720, 1280));
            testCase.verifyEqual(string(fieldnames(out)), string({bus.Elements.Name})');
        end
    end
end
