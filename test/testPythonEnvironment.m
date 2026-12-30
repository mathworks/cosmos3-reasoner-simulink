classdef testPythonEnvironment < matlab.unittest.TestCase
    % Smoke tests that the bundled Python 3.13 install and its client packages import; no live endpoint required.
    % Run: runtests("test/testPythonEnvironment.m")

    properties (TestParameter)
        PackageName = {'openai', 'PIL', 'numpy'};
    end

    methods (TestClassSetup)
        function setupPythonEnvironment(testCase)
            % Configure the bundled interpreter via the shared helper (no projectstartup,
            % which also needs the IBP example on the path); the helper lives in the repo root.
            import matlab.unittest.fixtures.PathFixture
            projectRoot = fileparts(fileparts(mfilename('fullpath')));
            testCase.applyFixture(PathFixture(projectRoot));

            penv = initPythonEnvironment;
            testCase.addTeardown(@() terminate(penv))

            pythonVersion = string(penv.Version);
            testCase.assertEqual(pythonVersion, "3.13", ...
                sprintf('Expected Python 3.13, but got %s', pythonVersion));
        end
    end

    methods (Test)
        function verifyPackageImport(testCase, PackageName)
            % Verify each required package imports without errors
            testCase.verifyWarningFree(@() py.importlib.import_module(PackageName), ...
                sprintf('Failed to import package: %s', PackageName));

            module = py.importlib.import_module(PackageName);
            testCase.verifyNotEmpty(module, ...
                sprintf('Package %s is empty or was not imported correctly', PackageName));
        end
    end
end
