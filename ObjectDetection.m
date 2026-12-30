classdef ObjectDetection < ReasonerBase
% Planning reasoner (detect): perceive every pipe fitting in the central bin and build an object inventory (ports perception_task.py).

    properties
        % RegionOfInterest - Optional bin crop [xMin yMin xMax yMax] in full-frame pixels; [] sends the whole frame.
        RegionOfInterest double = []

        % ResizeImageTo - imresize [numrows numcols] target for the sent frame (NaN in one slot preserves aspect); [] keeps the original size.
        ResizeImageTo double = []
    end

    properties (Constant, Access = private)
        % CenterKeys - Center-point keys tried in order when parsing a detection.
        % bbox_2d is a fallback for Nano's key drift: a 2-value point or a 4-value box (center taken).
        CenterKeys = ["center_2d", "center", "point_2d", "point", "bbox_2d"]

        % CoordScale - Range coordinates are normalized to.
        CoordScale = 1000
    end

    properties (Access = private)
        % CachedImage - Full-res frame the cached inventory was built from ([] means nothing detected yet).
        CachedImage = []

        % CachedInventory - Cached inventory restored on a byte-identical-frame cache hit.
        CachedInventory
    end

    methods
        function obj = ObjectDetection(options)
            % Construct an ObjectDetection reasoner.
            arguments
                options.Instructions (1,1) string
                options.InstructionsFile (1,1) string {mustBeFile}
                options.RegionOfInterest double = []
                options.ResizeImageTo double = []
                options.SaveArtifacts (1,1) logical = false
                options.WriteArtifactsDir (1,1) string = ""
            end
            obj@ReasonerBase(ReasonerBase.resolveInstructions(options, "ObjectDetection"));
            obj.validateRoi(options.RegionOfInterest);
            obj.RegionOfInterest  = options.RegionOfInterest;
            obj.ResizeImageTo     = options.ResizeImageTo;
            obj.SaveArtifacts     = options.SaveArtifacts;
            obj.WriteArtifactsDir = options.WriteArtifactsDir;
        end

        function [image, userPrompt, instructions] = preprocess(obj, context)
            % Crop to the bin (if an ROI is in effect) and resize; the request comes from Instructions alone (empty userPrompt).
            if obj.isCacheHit(context)
                image = {};
                userPrompt = "";
                instructions = "";
                return
            end

            image = context.Images{end};

            roi = obj.effectiveRoi(context);
            if ~isempty(roi)
                image = obj.cropToRoi(image, roi);
            end

            if ~isempty(obj.ResizeImageTo)
                image = imresize(image, obj.ResizeImageTo, 'lanczos3');
            end

            % The request and output contract live in Instructions; no user text.
            userPrompt   = "";
            instructions = obj.composeInstructions();
        end

        function context = postprocess(obj, rawResponse, context)
            % Parse {"objects":[...]}, order the fittings, assign object_NN ids, and store the inventory in context.Data.inventory.
            if strlength(rawResponse) == 0
                context.Data.inventory = obj.CachedInventory;
                return
            end

            detections = obj.decodeObjects(rawResponse);
            inventory  = obj.assignObjectIds(detections);
            roi = obj.effectiveRoi(context);
            if ~isempty(roi)
                fullFrame = context.Images{end};
                inventory = obj.remapInventoryFromRoi(inventory, roi, fullFrame);
            end
            context.Data.inventory = inventory;

            % Remember this frame + inventory so an identical next frame is served
            % from the cache (block skips the model call via the sentinel).
            obj.CachedImage     = context.Images{end};
            obj.CachedInventory = inventory;

            if obj.SaveArtifacts
                obj.saveArtifacts(obj.artifactStem("stage1_detect", context), ...
                    rawResponse, inventory, context.Images{end});
            end
        end

        function outStruct = outputStruct(~)
            % Prototype of context.Data.inventory: a 1x0 inventory struct (never terminal, so shapes no bus).
            outStruct = ObjectDetection.emptyInventory();
        end
    end

    methods (Access = private)
        function saveArtifacts(obj, stem, rawResponse, inventory, fullFrame)
            % Write the raw response + inventory, and the full frame annotated with each detection's center + label.
            jsonData = struct( ...
                'rawResponse', string(strtrim(rawResponse)), ...
                'inventory',   inventory);
            obj.writeArtifacts(stem, jsonData, ...
                ImageAnnotator.drawDetections(fullFrame, inventory));
        end

        function tf = isCacheHit(obj, context)
            % True when a prior inventory was cached and the current full-res scene is byte-identical to it.
            tf = ~isempty(obj.CachedImage) && ...
                isequal(context.Images{end}, obj.CachedImage);
        end

        function roi = effectiveRoi(obj, context)
            % The bin crop ROI in effect: context.Data.layout.binRoi takes precedence over the RegionOfInterest property.
            roi = obj.RegionOfInterest;
            if isfield(context, 'Data') && isstruct(context.Data) && ...
                    isfield(context.Data, 'layout') && ...
                    isfield(context.Data.layout, 'binRoi')
                roi = context.Data.layout.binRoi;
            end
        end

        function inventory = remapInventoryFromRoi(obj, inventory, roi, fullFrame)
            % Remap each center_2d from crop-normalized 0-1000 to full-frame normalized 0-1000.
            if isempty(inventory)
                return
            end
            [fullHeight, fullWidth, ~] = size(fullFrame);
            [xMin, yMin, xMax, yMax] = obj.roiBounds(roi, fullWidth, fullHeight);
            cropWidth  = xMax - xMin;
            cropHeight = yMax - yMin;
            scale = obj.CoordScale;
            for k = 1:numel(inventory)
                center = inventory(k).center_2d;         % [x y] 0-1000 in crop
                xFull = xMin + (center(1) / scale) * cropWidth;
                yFull = yMin + (center(2) / scale) * cropHeight;
                inventory(k).center_2d = [ ...
                    xFull / fullWidth  * scale, ...
                    yFull / fullHeight * scale];         % [x y] 0-1000 full frame
            end
        end

        function inventory = assignObjectIds(obj, detections)
            % Sort detections top-to-bottom then left-to-right and assign reproducible object_NN ids (ports assign_object_ids).
            valid = struct('label', {}, 'center_2d', {});
            for k = 1:numel(detections)
                center = obj.centerOf(detections{k});
                if isempty(center)
                    continue                     % no usable center -> drop
                end
                entry = obj.normalizeEntry(detections{k}, center);
                valid(end + 1) = entry; %#ok<AGROW>
            end

            if isempty(valid)
                inventory = obj.emptyInventory();
                return
            end

            centers = reshape([valid.center_2d], 2, []).';   % rows [x y]
            [~, order] = sortrows(centers, [2, 1]);           % y then x
            valid = valid(order);

            inventory = obj.emptyInventory();
            for k = 1:numel(valid)
                entry = valid(k);
                entry.object_id = sprintf("object_%02d", k);
                inventory(k) = entry;
            end
        end

        function entry = normalizeEntry(~, detection, center)
            % Build a normalized inventory entry (without object_id) from a raw detection struct.
            color = "";
            shape = "";
            label = "";
            if isstruct(detection)
                if isfield(detection, 'color'),  color = string(detection.color); end
                if isfield(detection, 'shape'),  shape = string(detection.shape); end
                if isfield(detection, 'label'),  label = string(detection.label); end
            end
            % The label is "<color> <shape>" (e.g. "pink elbow"); compose it from
            % color/shape when the model omitted it, and strip any trailing "fitting".
            if strlength(label) == 0
                label = strtrim(color + " " + shape);
            end
            label = strtrim(erase(label, " fitting"));
            entry = struct( ...
                'label',     label, ...
                'center_2d', center);          % [x y] normalized 0-1000
        end

        function center = centerOf(obj, detection)
            % Extract a normalized [x y] center from a detection, or [] if none.
            center = [];
            if ~isstruct(detection)
                center = obj.coordsToPoint(detection);
                return
            end
            names      = string(fieldnames(detection));
            lowerNames = lower(names);
            for key = obj.CenterKeys
                matched = names(lowerNames == lower(key));
                if isempty(matched)
                    continue
                end
                if key == "bbox_2d"
                    center = obj.boxToPoint(detection.(matched(1)));
                else
                    center = obj.coordsToPoint(detection.(matched(1)));
                end
                if ~isempty(center)
                    return
                end
            end
        end
    end

    methods (Static, Access = private)
        function cropped = cropToRoi(image, roi)
            % Crop image to roi [xMin yMin xMax yMax] (full-frame px), clamped to image bounds.
            [imageHeight, imageWidth, ~] = size(image);
            [xMin, yMin, xMax, yMax] = ...
                ObjectDetection.roiBounds(roi, imageWidth, imageHeight);
            cropped = image(yMin:yMax, xMin:xMax, :);
        end

        function [xMin, yMin, xMax, yMax] = roiBounds(roi, imageWidth, imageHeight)
            % Clamp an [xMin yMin xMax yMax] ROI to valid 1-based pixel indices.
            xMin = max(1, round(roi(1)));
            yMin = max(1, round(roi(2)));
            xMax = min(imageWidth,  round(roi(3)));
            yMax = min(imageHeight, round(roi(4)));
        end

        function validateRoi(roi)
            % Validate that a RegionOfInterest is [] or a 4-element [xMin yMin xMax yMax] with xMax>xMin and yMax>yMin.
            if isempty(roi)
                return
            end
            if numel(roi) ~= 4
                error("ObjectDetection:BadRoi", ...
                    "RegionOfInterest must be [] or [xMin yMin xMax yMax].");
            end
            if roi(3) <= roi(1) || roi(4) <= roi(2)
                error("ObjectDetection:BadRoi", ...
                    "RegionOfInterest needs xMax > xMin and yMax > yMin.");
            end
        end

        function point = coordsToPoint(coords)
            % Numeric [x y] (first two values) -> row, or [] if unusable.
            point = [];
            if ~isnumeric(coords)
                return
            end
            coords = double(coords(:).');
            if numel(coords) >= 2
                point = coords(1:2);
            end
        end

        function point = boxToPoint(coords)
            % Numeric [x y] -> row, [x1 y1 x2 y2] -> box center, else [].
            point = [];
            if ~isnumeric(coords)
                return
            end
            coords = double(coords(:).');
            if numel(coords) == 2
                point = coords;
            elseif numel(coords) == 4
                point = [(coords(1) + coords(3)) / 2, (coords(2) + coords(4)) / 2];
            end
        end

        function detections = decodeObjects(rawResponse)
            % Decode {"objects":[...]} into a cell array of detection structs (tolerates a bare array or single object).
            detections = {};
            if strlength(strtrim(rawResponse)) == 0
                return
            end
            rawResponse = ObjectDetection.repairCosmosJson(rawResponse);
            try
                decoded = jsondecode(rawResponse);
            catch
                % A malformation the repair did not cover still fails whole-response
                % jsondecode: salvage the records that DO parse rather than dropping
                % the entire inventory.
                detections = ObjectDetection.salvageRecords(rawResponse);
                return
            end

            if isstruct(decoded) && isfield(decoded, 'objects')
                decoded = decoded.objects;
            end

            if iscell(decoded)
                detections = decoded(:).';
            elseif isstruct(decoded)
                for k = 1:numel(decoded)
                    detections{end + 1} = decoded(k); %#ok<AGROW>
                end
            end
        end

        function inventory = emptyInventory()
            % 1x0 struct with the inventory field order (object_id last).
            inventory = struct('label', {}, 'center_2d', {}, 'object_id', {});
        end

        function repaired = repairCosmosJson(rawResponse)
            % Repair Nano's dropped `_2d": [` on any *center_2d point key (center_2d, pick_center_2d, drop_center_2d) before jsondecode: `"<key>_<x>, <y>]` collapses the key/colon/bracket but keeps the coordinates, so rewrite it back rather than dropping the point.
            % A valid key has `..center_2d":` where the `2` is followed by `d`, so
            % this pattern (digits then a comma) only matches the corrupted form.
            repaired = regexprep(rawResponse, ...
                '"(\w*center)_(\d+)\s*,\s*(\d+)\]', '"$1_2d": [$2, $3]');
        end

        function detections = salvageRecords(rawResponse)
            % Recover the individually-parseable {...} records from a response whose array as a whole fails jsondecode (a single corrupt record shouldn't drop the rest).
            detections = {};
            % Match balanced-brace-free top-level records: each fitting is a flat
            % object like {"center_2d": [x, y], "label": "..."} with no nested {}.
            records = regexp(rawResponse, '\{[^{}]*\}', 'match');
            for k = 1:numel(records)
                try
                    detections{end + 1} = jsondecode(records{k}); %#ok<AGROW>
                catch
                    % Skip the corrupt record; keep the good ones.
                end
            end
        end
    end
end
