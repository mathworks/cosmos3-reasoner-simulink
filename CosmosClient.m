classdef CosmosClient < handle
% Pure-transport client for NVIDIA Cosmos3 vision-language reasoning; owns MATLAB<->Python interop.

    properties (Constant, Access = private)
        % PyModule - Python module name (cosmosClient.py sits next to this file)
        PyModule = "cosmosClient"
    end

    properties (SetAccess = immutable)
        % BaseURL - endpoint URL, fixed at construction
        BaseURL           (1,1) string
        % Instructions - default system instructions (role + scene + schema)
        Instructions      (1,1) string
        % Temperature - sampling temperature; 0 = deterministic, [] = server default
        Temperature       double
        % MaxTokens - cap on reasoning trace + answer
        MaxTokens         (1,1) double
        % Seed - sampling seed ([] = unset)
        Seed              double
        % ReturnReasoning - true -> call() also returns the <think> trace
        ReturnReasoning   (1,1) logical
        % ImageFormat - image encoding, "png" or "jpeg"
        ImageFormat       (1,1) string
    end

    properties (SetAccess = immutable)
        % Model - served model id resolved at construction from the endpoint (read-only)
        Model (1,1) string
    end

    properties (Access = private)
        % PyClient - py.cosmosClient.CosmosClient instance
        PyClient
    end

    methods
        function obj = CosmosClient(opts)
        % Construct the client and its underlying Python object.
            arguments
                opts.BaseURL (1,1) string = ""
                opts.ApiKey  (1,1) string = ""
                opts.Timeout (1,1) double = 120
                opts.Instructions (1,1) string = ""
                opts.Temperature double = 0
                opts.MaxTokens (1,1) double = 4096
                opts.Seed double = 0
                opts.ReturnReasoning (1,1) logical = false
                opts.ImageFormat (1,1) string = "png"
            end

            pyMod = obj.importPyModule();

            if strlength(opts.BaseURL) == 0
                opts.BaseURL = string(getenv("REASONER_BASE_URL"));
            end
            if strlength(opts.ApiKey) == 0
                opts.ApiKey = string(getenv("REASONER_API_KEY"));
            end

            % Empty settings are forwarded as py.None so the Python client uses
            % its shared defaults.
            if strlength(opts.BaseURL) == 0
                baseURLArg = py.None;
            else
                baseURLArg = opts.BaseURL;
            end
            if strlength(opts.ApiKey) == 0
                apiKeyArg = py.None;
            else
                apiKeyArg = opts.ApiKey;
            end

            % [] -> py.None so Python leaves the seed unset.
            if isempty(opts.Seed)
                seedArg = py.None;
            else
                seedArg = int32(opts.Seed);
            end

            % [] -> py.None so Python leaves the temperature unset (server default).
            if isempty(opts.Temperature)
                temperatureArg = py.None;
            else
                temperatureArg = opts.Temperature;
            end

            obj.PyClient = pyMod.CosmosClient( ...
                base_url = baseURLArg, ...
                api_key  = apiKeyArg, ...
                timeout  = opts.Timeout, ...
                temperature = temperatureArg, ...
                max_tokens = int32(opts.MaxTokens), ...
                seed = seedArg, ...
                return_reasoning = opts.ReturnReasoning);

            obj.BaseURL           = opts.BaseURL;
            % The Python client resolved the served model from the endpoint.
            obj.Model             = string(obj.PyClient.model);
            obj.Instructions      = opts.Instructions;
            obj.Temperature       = opts.Temperature;
            obj.MaxTokens         = opts.MaxTokens;
            obj.Seed              = opts.Seed;
            obj.ReturnReasoning   = opts.ReturnReasoning;
            obj.ImageFormat       = opts.ImageFormat;
        end

        function [content, reasoning] = call(obj, userPrompt, images, options)
        % Send one request to Cosmos and return the cleaned answer.
            arguments
                obj
                userPrompt (1,1) string
                images = {}
                options.Instructions (1,1) string = obj.Instructions
            end

            pyImages = obj.toPyImageList(images);

            result = obj.PyClient(char(userPrompt), pyImages, ...
                pyargs( ...
                    "image_format", obj.ImageFormat, ...
                    "instructions", char(options.Instructions)));

            if obj.ReturnReasoning
                content   = string(result{"content"});
                reasoning = string(result{"reasoning"});
            else
                content   = string(result);
                reasoning = "";
            end
        end
    end

    methods (Static, Access = private)
        function pyMod = importPyModule()
        % Ensure the repo dir is on the Python path and import the module.
            here = fileparts(mfilename("fullpath"));
            if count(py.sys.path, here) == 0
                insert(py.sys.path, int32(0), here);
            end
            pyMod = py.importlib.import_module(CosmosClient.PyModule);
            py.importlib.reload(pyMod);
        end

        function pyList = toPyImageList(images)
        % Convert a MATLAB image or cell of images into a Python list of numpy uint8 arrays.
            if isempty(images)
                pyList = py.list();
                return
            end
            if ~iscell(images)
                images = {images};
            end
            pyImages = cell(1, numel(images));
            for k = 1:numel(images)
                image = uint8(images{k});
                pyImages{k} = py.numpy.array(image);
            end
            pyList = py.list(pyImages);
        end
    end
end
