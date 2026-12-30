% Install standalone Python 3.13 and the Cosmos3 client dependencies (run once after cloning).
% Supported architectures: glnxa64, win64, maca64.

arch = computer('arch');
installLocation = fullfile(fileparts(mfilename('fullpath')), 'dependencies', 'python', arch);

pyVersion = "3.13.1";
releaseTag = "20241206";
switch arch
    case 'glnxa64'
        pySource = "https://github.com/indygreg/python-build-standalone/releases/download/" + ...
                   releaseTag + "/cpython-" + pyVersion + "+" + releaseTag + ...
                   "-x86_64-unknown-linux-gnu-install_only.tar.gz";
    case 'win64'
        pySource = "https://github.com/indygreg/python-build-standalone/releases/download/" + ...
                   releaseTag + "/cpython-" + pyVersion + "+" + releaseTag + ...
                   "-x86_64-pc-windows-msvc-shared-install_only.tar.gz";
    case 'maca64'
        pySource = "https://github.com/indygreg/python-build-standalone/releases/download/" + ...
                   releaseTag + "/cpython-" + pyVersion + "+" + releaseTag + ...
                   "-aarch64-apple-darwin-install_only.tar.gz";
    otherwise
        error('Unsupported architecture: %s', arch);
end

tic
if ~exist(fullfile(installLocation,"python"), 'dir')
    mkdir(installLocation)
    pydlLoc = fullfile(installLocation,"python.tar.gz");
    disp("Downloading Python " + pyVersion)
    try
        websave(pydlLoc, pySource);
    catch ME
        warning("MATLAB's websave failed. Falling back to curl.");
        if ispc
            cmd = sprintf('curl.exe -L "%s" -o "%s"', ...
                pySource, pydlLoc);
        else
            cmd = sprintf('curl -L "%s" -o "%s"', ...
                pySource, pydlLoc);
        end
        status = system(cmd);
        if status ~= 0
            error("Failed to download Python using both websave and curl.");
        end
    end
    disp("Extracting: " + pydlLoc)
    untar(pydlLoc, installLocation);
    delete(pydlLoc)
else
    disp("Python already installed at: " + ...
        fullfile(installLocation,"python"))
end

% Resolve interpreter path
if ispc
    pyInterpreter = fullfile(installLocation, "python", "python.exe");
elseif ismac
    pyInterpreter = fullfile(installLocation, "python", "bin", "python3.13");
else
    pyInterpreter = fullfile(installLocation, "python", "bin", "python3.13");
end

% Persist interpreter path in MATLAB settings
s = settings;
if ~hasGroup(s, 'python')
    addGroup(s, 'python');
end
if hasSetting(s.python, "Python")
    s.python.Python.PersonalValue = pyInterpreter;
else
    addSetting(s.python, "Python", "PersonalValue", pyInterpreter);
end

% Quote pyInterpreter for system() - path may contain spaces (e.g., "00 Project - demo")
pyExe = '"' + pyInterpreter + '"';

disp("Upgrading pip")
[status, cmdout] = system(pyExe + " -m pip install --upgrade pip wheel");
if status ~= 0
    error("pip upgrade failed (exit code %d):\n%s", status, cmdout);
end

disp("----------")
disp("Installing Cosmos3 client Python dependencies")
[status, cmdout] = system(pyExe + " -m pip install " + ...
    """openai==1.109.1"" ""Pillow==12.1.1"" ""numpy==2.4.4""", "-echo");
if status ~= 0
    error("pip install failed (exit code %d):\n%s", status, cmdout);
end
toc

disp("Python installed.")
