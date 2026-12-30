classdef WorkspaceDetection < ReasonerBase
% Optional first planning reasoner: ask Cosmos to detect the workspace layout (central bin and placement tables) so later reasoners avoid hardcoded regions.

    properties
        % ResizeImageTo - imresize [numrows numcols] target for the sent frame (NaN in one slot preserves aspect); [] keeps the original size.
        ResizeImageTo double = []

        % MaxItems - Upper limit on layout regions kept (bin + placement tables); the bin counts as one, leftmost tables fill the rest.
        MaxItems (1,1) double = 3
    end

    properties (Constant, Access = private)
        % CoordScale - Range coordinates are normalized to.
        CoordScale = 1000
    end

    properties (Access = private)
        % CachedImage - Full-res frame the cached layout was built from ([] means nothing detected yet).
        CachedImage = []

        % CachedLayout - Cached layout restored on a byte-identical-frame cache hit.
        CachedLayout

        % CachedHasLayout - Whether the cached call produced a layout at all (reproduced on a cache hit).
        CachedHasLayout (1,1) logical = false
    end

    methods
        function obj = WorkspaceDetection(options)
            % Construct a WorkspaceDetection reasoner.
            arguments
                options.Instructions (1,1) string
                options.InstructionsFile (1,1) string {mustBeFile}
                options.ResizeImageTo double = []
                options.MaxItems   (1,1) double = 3
                options.SaveArtifacts (1,1) logical = false
                options.WriteArtifactsDir (1,1) string = ""
            end
            obj@ReasonerBase(ReasonerBase.resolveInstructions(options, "WorkspaceDetection"));
            obj.ResizeImageTo     = options.ResizeImageTo;
            obj.MaxItems          = options.MaxItems;
            obj.SaveArtifacts     = options.SaveArtifacts;
            obj.WriteArtifactsDir = options.WriteArtifactsDir;
        end

        function [image, userPrompt, instructions] = preprocess(obj, context)
            % Send the whole scene (resized) so the model sees the bin and the tables around it; the request comes from Instructions alone (empty userPrompt).
            if obj.isCacheHit(context)
                image = {};
                userPrompt = "";
                instructions = "";
                return
            end

            image = context.Images{end};

            if ~isempty(obj.ResizeImageTo)
                image = imresize(image, obj.ResizeImageTo, 'lanczos3');
            end

            % The request and output contract live in Instructions; no user text.
            userPrompt   = "";
            instructions = obj.composeInstructions();
        end

        function context = postprocess(obj, rawResponse, context)
            % Parse the bin + table boxes, convert to the forms later reasoners consume, and write context.Data.layout.
            if strlength(rawResponse) == 0
                if obj.CachedHasLayout
                    context.Data.layout = obj.CachedLayout;
                end
                return
            end

            fullFrame = context.Images{end};
            [imageHeight, imageWidth, ~] = size(fullFrame);

            decoded = obj.decodeLayout(rawResponse);
            layout  = struct();

            binBox = obj.validBox(obj.fieldByKeys(decoded, ["bin", "bin_2d", "bin_box"]));
            if ~isempty(binBox)
                layout.binRoi = obj.normalizedBoxToRoi( ...
                    binBox, imageWidth, imageHeight);
            end

            % MaxItems bounds bin + tables together: the bin (when present)
            % takes one slot, so the tables get whatever remains.
            tableBudget  = obj.MaxItems - ~isempty(binBox);
            tableRegions = obj.parseTableRegions(decoded, tableBudget);
            if ~isempty(tableRegions)
                layout.tableRegions = tableRegions;
            end

            hasLayout = ~isempty(fieldnames(layout));
            if hasLayout
                context.Data.layout = layout;
            end

            % Remember this frame + layout (and whether one was produced) so an
            % identical next frame is served from the cache via the sentinel.
            obj.CachedImage     = context.Images{end};
            obj.CachedLayout    = layout;
            obj.CachedHasLayout = hasLayout;

            if obj.SaveArtifacts
                obj.saveArtifacts(obj.artifactStem("stage0_workspace", context), ...
                    rawResponse, layout, fullFrame);
            end
        end

        function outStruct = outputStruct(~)
            % Prototype of context.Data.layout (never terminal, so shapes no bus; both fields optional).
            outStruct = struct( ...
                'binRoi',       zeros(1, 4), ...
                'tableRegions', zeros(0, 4));
        end
    end

    methods (Access = private)

        function tf = isCacheHit(obj, context)
            % True when a prior layout call was cached and the current full-res scene is byte-identical to it.
            tf = ~isempty(obj.CachedImage) && ...
                isequal(context.Images{end}, obj.CachedImage);
        end

        function regions = parseTableRegions(obj, decoded, tableBudget)
            % Extract valid table boxes (normalized 0-1000, as-is), sort left-to-right (row 1 = leftmost), keep the leftmost tableBudget.
            rawTables = obj.fieldByKeys(decoded, ["tables", "table", "tables_2d"]);
            boxes = obj.boxList(rawTables);

            regions = zeros(0, 4);
            if tableBudget < 1
                return                                  % bin alone filled MaxItems
            end
            for k = 1:numel(boxes)
                box = obj.validBox(boxes{k});
                if isempty(box)
                    continue
                end
                regions(end + 1, :) = box; %#ok<AGROW>
            end
            if isempty(regions)
                return
            end
            regions = sortrows(regions, 1);
            if size(regions, 1) > tableBudget
                regions = regions(1:tableBudget, :);   % cap to the leftmost tableBudget
            end
        end

        function saveArtifacts(obj, stem, rawResponse, layout, fullFrame)
            % Write the raw layout response + the frame with the bin ROI and table regions drawn.
            jsonData = struct( ...
                'rawResponse', string(strtrim(rawResponse)), ...
                'binRoi',       [], ...
                'tableRegions', []);
            if isfield(layout, 'binRoi')
                jsonData.binRoi = layout.binRoi;              % [xMin yMin xMax yMax] px
            end
            if isfield(layout, 'tableRegions')
                jsonData.tableRegions = layout.tableRegions;  % N x 4 normalized 0-1000
            end
            obj.writeArtifacts(stem, jsonData, ...
                ImageAnnotator.drawLayout(fullFrame, layout));
        end

        function roi = normalizedBoxToRoi(obj, box, imageWidth, imageHeight)
            % Normalized-0-1000 [xMin yMin xMax yMax] -> full-frame pixel ROI, clamped to the image (no margin).
            scale = obj.CoordScale;
            roi = [ ...
                max(1,           round(box(1) / scale * imageWidth)), ...
                max(1,           round(box(2) / scale * imageHeight)), ...
                min(imageWidth,  round(box(3) / scale * imageWidth)), ...
                min(imageHeight, round(box(4) / scale * imageHeight))];
        end
    end

    methods (Static, Access = private)
        function value = fieldByKeys(decoded, keys)
            % Case-insensitive lookup of the first matching field, [] if absent.
            value = [];
            if ~isstruct(decoded)
                return
            end
            names = string(fieldnames(decoded));
            for key = keys
                matched = names(lower(names) == lower(key));
                if ~isempty(matched)
                    value = decoded.(matched(1));
                    return
                end
            end
        end

        function boxes = boxList(rawTables)
            % Normalize the "tables" value into a cell array of candidate boxes (cell of vectors, N x 4 matrix, or single box).
            boxes = {};
            if iscell(rawTables)
                boxes = rawTables(:).';
            elseif isnumeric(rawTables)
                if isvector(rawTables)
                    boxes = {rawTables};
                else
                    for k = 1:size(rawTables, 1)
                        boxes{end + 1} = rawTables(k, :); %#ok<AGROW>
                    end
                end
            end
        end

        function box = validBox(value)
            % Validate a box: 4 numeric entries in [0, CoordScale] with max > min.
            box = [];
            if ~isnumeric(value)
                return
            end
            value = double(value(:).');
            if numel(value) ~= 4
                return
            end
            scale = WorkspaceDetection.CoordScale;
            if any(value < 0) || any(value > scale)
                return
            end
            if value(3) <= value(1) || value(4) <= value(2)
                return
            end
            box = value;
        end

        function decoded = decodeLayout(rawResponse)
            % Decode the layout JSON object; [] if empty/unparseable.
            decoded = [];
            if strlength(strtrim(rawResponse)) == 0
                return
            end
            try
                decoded = jsondecode(rawResponse);
            catch
                decoded = [];
            end
        end
    end
end
