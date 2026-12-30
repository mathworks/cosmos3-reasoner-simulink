% Configure paths and Python for the Cosmos3 project; run once per MATLAB session.

projectRoot = fileparts(mfilename('fullpath'));
addpath(projectRoot);
addpath(fullfile(projectRoot, 'images'));   % project images; the block icon uses a full path

% Add IBP dependency path (must already exist)
ibpPath = fullfile(projectRoot, 'dependencies', 'IntelligentBinPickingExample');
addpath(ibpPath);

% Per-release Simulink build cache under tmp/, so build artifacts (CHOMP cgxe MEX,
% slxc, slprj) stay out of the repo root and one release never loads another's.
buildDir = fullfile(projectRoot, 'tmp', sprintf('r%sCache', version('-release')));
Simulink.fileGenControl('set', 'CacheFolder', buildDir, 'CodeGenFolder', buildDir, ...
    'createDir', true);



% Configure Python environment
penv = initPythonEnvironment;
disp('Python environment:')
disp(penv)

% Initialize workspace variables (buses, camera params, etc.)
robotSimParams;
