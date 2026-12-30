% Remove project paths and terminate pyenv; runs when the project closes or call manually.

projectRoot = fileparts(mfilename('fullpath'));
rmpath(fullfile(projectRoot, 'dependencies', 'IntelligentBinPickingExample'));
rmpath(fullfile(projectRoot, 'images'));
rmpath(projectRoot);
terminate(pyenv)
