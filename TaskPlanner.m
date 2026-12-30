classdef TaskPlanner < ReasonerBase
% Planning reasoner (terminal): select objects and ground one drop point each in a single model call (ports plan_tasks.py).

    properties
        % ResizeImageTo - imresize [numrows numcols] target applied before annotating and sending (NaN in one slot preserves aspect); [] keeps the original size.
        ResizeImageTo double = []

        % MaxItems - Maximum objects per plan; bounds the fixed-size output struct (kept in sync with the base-workspace MaxDetections in initPlannerCosmos and pixelPlanToWorldBlock).
        MaxItems (1,1) double = 8
    end

    properties (Constant, Access = private)
        % CoordScale - Range coordinates are normalized to.
        CoordScale = 1000
    end

    methods
        function obj = TaskPlanner(options)
            % Construct a TaskPlanner reasoner.
            arguments
                options.Instructions (1,1) string
                options.InstructionsFile (1,1) string {mustBeFile}
                options.ResizeImageTo double = []
                options.MaxItems (1,1) double = 8
                options.SaveArtifacts (1,1) logical = false
                options.WriteArtifactsDir (1,1) string = ""
            end
            obj@ReasonerBase(ReasonerBase.resolveInstructions(options, "TaskPlanner"));
            obj.ResizeImageTo     = options.ResizeImageTo;
            obj.MaxItems          = options.MaxItems;
            obj.SaveArtifacts     = options.SaveArtifacts;
            obj.WriteArtifactsDir = options.WriteArtifactsDir;
        end

        function [image, userPrompt, instructions] = preprocess(obj, context)
            % Annotate the scene with numbers-only marks at each inventory center; the user prompt is the task followed by the prior reasoners' context as JSON text.
            inventory = context.Data.inventory;

            image = context.Images{end};
            if ~isempty(obj.ResizeImageTo)
                image = imresize(image, obj.ResizeImageTo, 'lanczos3');
            end
            image = ImageAnnotator.drawInventoryMarks(image, inventory);
            userPrompt   = strtrim(context.Task) + newline + newline + ...
                obj.contextJson(inventory, context);
            instructions = obj.composeInstructions();
        end

        function context = postprocess(obj, rawResponse, context)
            % Validate the plan against the inventory, merge identity/pick point, then convert to pixels and pack the fixed-size output.
            inventory = context.Data.inventory;
            rawPlan   = obj.decodePlan(rawResponse);
            plan      = obj.validatePlan(rawPlan, inventory);

            detailedPlan = obj.mergeWithInventory(plan, inventory);
            context.Data.plan = detailedPlan;

            % Finalize: normalized 0-1000 pick/drop points -> pixels against the
            % full-res scene (context.Images{end} stays full resolution; the
            % per-reasoner resize only affects the sent image, not the mapping).
            [imageHeight, imageWidth, ~] = size(context.Images{end});
            context.Output = obj.packPlan(detailedPlan, imageWidth, imageHeight, context.Attempt);

            if obj.SaveArtifacts
                obj.saveArtifacts(obj.artifactStem("stage2_plan", context), ...
                    rawResponse, detailedPlan, inventory, ...
                    context.Images{end}, context.Task);
            end
        end

        function outStruct = outputStruct(obj)
            % Zero-valued prototype of the fixed-size point-based plan struct (terminal reasoner; maps to cosmosTaskPlanBus); attempt 0 = no plan yet.
            outStruct = struct( ...
                'attempt',     0, ...
                'count',       0, ...
                'pick_center', zeros(obj.MaxItems, 2), ...
                'drop_center', zeros(obj.MaxItems, 2), ...
                'pick_order',  zeros(obj.MaxItems, 1, 'int32'), ...
                'destination', zeros(obj.MaxItems, 1, 'int32'));
        end
    end

    methods (Access = private)
        function saveArtifacts(obj, stem, rawResponse, detailedPlan, inventory, fullFrame, task)
            % Write the raw plan + merged plan, and the full frame with inventory marks, pick->drop arrows, and the task banner.
            jsonData = struct( ...
                'rawResponse', string(strtrim(rawResponse)), ...
                'plan',        detailedPlan);
            annotated = ImageAnnotator.drawInventoryMarks(fullFrame, inventory);
            annotated = ImageAnnotator.drawDropPoints(annotated, detailedPlan);
            annotated = ImageAnnotator.drawTaskBanner(annotated, task);
            obj.writeArtifacts(stem, jsonData, annotated);
        end

        function out = packPlan(obj, plan, imageWidth, imageHeight, attempt)
            % Pack the detailed plan into the fixed-size point-based output struct, converting normalized points to pixels and stamping the fire's attempt.
            count       = min(numel(plan), obj.MaxItems);
            pick_center = zeros(obj.MaxItems, 2);
            drop_center = zeros(obj.MaxItems, 2);
            pick_order  = zeros(obj.MaxItems, 1, 'int32');
            destination = zeros(obj.MaxItems, 1, 'int32');

            for k = 1:count
                pick_center(k, :) = obj.toPixel(plan(k).pick_center_2d, imageWidth, imageHeight);
                drop_center(k, :) = obj.toPixel(plan(k).drop_center_2d, imageWidth, imageHeight);
                pick_order(k)     = int32(plan(k).pick_priority);
                destination(k)    = int32(plan(k).destination);
            end

            out = struct( ...
                'attempt',     attempt, ...
                'count',       count, ...
                'pick_center', pick_center, ...
                'drop_center', drop_center, ...
                'pick_order',  pick_order, ...
                'destination', destination);
        end

        function jsonText = contextJson(obj, inventory, context)
            % Serialize the prior reasoners' context as JSON text: "inventory" (numbered {number, object_id, label, center_2d}), "tables" (left/right, or a single "table", each {region, center}) when WorkspaceDetection ran, and on a re-plan "previous_plan" ({label, destination}).
            numbered = cell(1, numel(inventory));
            for k = 1:numel(inventory)
                entry = inventory(k);
                numbered{k} = struct( ...
                    'number',    k, ...
                    'object_id', entry.object_id, ...
                    'label',     entry.label, ...
                    'center_2d', entry.center_2d);
            end
            % A cell keeps "inventory" a JSON array even for 0 or 1 objects.
            data = struct('inventory', {numbered});

            % tableRegions are sorted left-to-right (row 1 = leftmost), normalized
            % 0-1000 like drop_center_2d. Nano copies a given center far more
            % reliably than it derives one from four corners, so each region ships
            % its precomputed center; Cosmos chooses the drop points itself.
            % Soft grounding only: the plan is never snapped/clamped to it.
            previousPlan = obj.previousPlanOf(context);
            regions = obj.layoutTableRegions(context);
            if size(regions, 1) == 1
                data.tables = struct('table', TaskPlanner.regionEntry(regions(1, :)));
            elseif size(regions, 1) > 1
                data.tables = struct( ...
                    'left',  TaskPlanner.regionEntry(regions(1, :)), ...
                    'right', TaskPlanner.regionEntry(regions(end, :)));
            end

            % Re-plan: the previous attempt's selection keeps the task's original
            % resolution (e.g. which part was "leftmost" before anything moved).
            if ~isempty(previousPlan)
                previous = cell(1, numel(previousPlan));
                destinations = ["left", "right"];
                for k = 1:numel(previousPlan)
                    previous{k} = struct( ...
                        'label',       previousPlan(k).label, ...
                        'destination', destinations(previousPlan(k).destination));
                end
                data.previous_plan = previous;
            end
            jsonText = string(jsonencode(data, PrettyPrint=true));
        end

        function plan = validatePlan(obj, rawPlan, inventory)
            % Validate the model's selection + drop points against the inventory (ports validate_plan; raises on violation).
            validIds = string({inventory.object_id});
            plan = struct('object_id', {}, 'destination', {}, ...
                'pick_priority', {}, 'drop_center_2d', {});
            plannedIds = strings(0, 1);
            priorities = [];

            for k = 1:numel(rawPlan)
                item = rawPlan{k};
                if ~isstruct(item)
                    error("TaskPlanner:BadPlanItem", ...
                        "Plan item %d must be a JSON object.", k);
                end
                objectId = obj.fieldStringOrEmpty(item, "object_id");
                if strlength(objectId) == 0 || ~any(validIds == objectId)
                    error("TaskPlanner:UnknownObject", ...
                        "Plan item %d references an unknown object_id: %s", k, objectId);
                end
                if any(plannedIds == objectId)
                    error("TaskPlanner:DuplicateObject", ...
                        "Object %s appears more than once in the plan.", objectId);
                end
                destination = obj.destinationCode(item);
                priority    = obj.priorityOf(item);
                if priority < 1 || any(priorities == priority)
                    error("TaskPlanner:BadPriority", ...
                        "Plan item %d has invalid or duplicate pick_priority.", k);
                end
                drop = obj.dropPointOf(item);
                if isempty(drop)
                    error("TaskPlanner:BadDropPoint", ...
                        "Plan item %d has invalid drop_center_2d.", k);
                end

                plan(end + 1) = struct( ...
                    'object_id',      objectId, ...
                    'destination',    destination, ...
                    'pick_priority',  priority, ...
                    'drop_center_2d', round(drop)); %#ok<AGROW>
                plannedIds(end + 1) = objectId; %#ok<AGROW>
                priorities(end + 1) = priority; %#ok<AGROW>
            end

            if ~isequal(sort(priorities(:).'), 1:numel(plan))
                error("TaskPlanner:NonConsecutivePriority", ...
                    "pick_priority values must be consecutive integers from 1.");
            end
            [~, order] = sort([plan.pick_priority]);
            plan = plan(order);
        end

        function detailed = mergeWithInventory(~, plan, inventory)
            % Merge the plan against the inventory (identity/pick_center from inventory, model contributes destination/drop/order).
            detailed = struct('object_id', {}, 'label', {}, ...
                'pick_center_2d', {}, 'destination', {}, ...
                'drop_center_2d', {}, 'pick_priority', {});
            inventoryIds = string({inventory.object_id});
            for k = 1:numel(plan)
                idx = find(inventoryIds == plan(k).object_id, 1);
                entry = inventory(idx);
                detailed(k) = struct( ...
                    'object_id',      entry.object_id, ...
                    'label',          entry.label, ...
                    'pick_center_2d', round(entry.center_2d), ...
                    'destination',    plan(k).destination, ...
                    'drop_center_2d', plan(k).drop_center_2d, ...
                    'pick_priority',  plan(k).pick_priority);
            end
        end
    end

    methods (Static, Access = private)
        function entry = regionEntry(box)
            % {region, center} for a [x_min y_min x_max y_max] table region, rounded to integers.
            entry = struct( ...
                'region', round(box), ...
                'center', round(TaskPlanner.boxCenter(box)));
        end

        function previousPlan = previousPlanOf(context)
            % The previous fire's plan (context.Previous.plan); empty on the first fire.
            previousPlan = [];
            if isfield(context, 'Previous') && isstruct(context.Previous) && ...
                    isfield(context.Previous, 'plan')
                previousPlan = context.Previous.plan;
            end
        end

        function regions = layoutTableRegions(context)
            % Extract context.Data.layout.tableRegions (model-detected, normalized 0-1000) or [] when no WorkspaceDetection ran / no tables found.
            regions = [];
            if isfield(context, 'Data') && isstruct(context.Data) && ...
                    isfield(context.Data, 'layout') && ...
                    isstruct(context.Data.layout) && ...
                    isfield(context.Data.layout, 'tableRegions')
                candidate = context.Data.layout.tableRegions;
                if isnumeric(candidate) && size(candidate, 2) == 4 && ~isempty(candidate)
                    regions = candidate;
                end
            end
        end

        function center = boxCenter(box)
            % Center [x y] of a [x_min y_min x_max y_max] region.
            center = [(box(1) + box(3)) / 2, (box(2) + box(4)) / 2];
        end

        function pixel = toPixel(point, imageWidth, imageHeight)
            % Normalized [x y] (0-1000) -> rounded integer pixel [x y] against the given size (output bus carries doubles, but pick/drop points must land on whole pixels).
            pixel = [ ...
                round(point(1) / TaskPlanner.CoordScale * imageWidth), ...
                round(point(2) / TaskPlanner.CoordScale * imageHeight)];
        end

        function value = fieldStringOrEmpty(item, name)
            % Case-insensitive lookup of a string field, "" if absent.
            value = "";
            names = string(fieldnames(item));
            matched = names(lower(names) == lower(name));
            if ~isempty(matched)
                value = string(item.(matched(1)));
            end
        end

        function code = destinationCode(item)
            % Map "left"/"right" (case-insensitive) to 1/2; error otherwise.
            raw = TaskPlanner.fieldStringOrEmpty(item, "destination");
            switch lower(raw)
                case "left"
                    code = 1;
                case "right"
                    code = 2;
                otherwise
                    error("TaskPlanner:BadDestination", ...
                        "Invalid destination: %s", raw);
            end
        end

        function priority = priorityOf(item)
            % Read pick_priority as a positive integer, or 0 if absent/invalid.
            priority = 0;
            names = string(fieldnames(item));
            matched = names(lower(names) == "pick_priority");
            if isempty(matched)
                return
            end
            value = item.(matched(1));
            if isnumeric(value) && isscalar(value) && value >= 1 && value == round(value)
                priority = double(value);
            end
        end

        function point = dropPointOf(item)
            % Extract a normalized [x y] drop point (0-1000) or [] if unusable.
            point = [];
            names = string(fieldnames(item));
            matched = names(lower(names) == "drop_center_2d");
            if isempty(matched)
                return
            end
            value = item.(matched(1));
            if ~isnumeric(value)
                return
            end
            value = double(value(:).');
            if numel(value) == 2 && all(value >= 0 & value <= TaskPlanner.CoordScale)
                point = value;
            end
        end

        function plan = decodePlan(rawResponse)
            % Decode a JSON array of plan items into a cell array of structs.
            plan = {};
            if strlength(strtrim(rawResponse)) == 0
                return
            end
            % Repair known Nano malformations (e.g. a dropped `_2d": [` on
            % drop_center_2d) before decoding.
            rawResponse = TaskPlanner.repairCosmosJson(rawResponse);
            try
                decoded = jsondecode(rawResponse);
            catch
                % A malformation the repair did not cover still fails: keep the plan
                % items that DO parse rather than dropping the whole plan.
                plan = TaskPlanner.salvagePlanItems(rawResponse);
                return
            end
            if iscell(decoded)
                plan = decoded(:).';
            elseif isstruct(decoded)
                for k = 1:numel(decoded)
                    plan{end + 1} = decoded(k); %#ok<AGROW>
                end
            end
        end

        function repaired = repairCosmosJson(rawResponse)
            % Repair Nano's dropped `_2d": [` on any *center_2d point key (drop_center_2d here) before jsondecode: `"<key>_<x>, <y>]` collapses the key/colon/bracket but keeps the coordinates, so rewrite it back rather than dropping the point.
            % A valid key has `..center_2d":` where the `2` is followed by `d`, so
            % this pattern (digits then a comma) only matches the corrupted form.
            repaired = regexprep(rawResponse, ...
                '"(\w*center)_(\d+)\s*,\s*(\d+)\]', '"$1_2d": [$2, $3]');
        end

        function items = salvagePlanItems(rawResponse)
            % Recover the individually-parseable {...} plan items from a response whose array as a whole fails jsondecode (a single corrupt item shouldn't drop the plan).
            items = {};
            records = regexp(rawResponse, '\{[^{}]*\}', 'match');
            for k = 1:numel(records)
                try
                    items{end + 1} = jsondecode(records{k}); %#ok<AGROW>
                catch
                    % Skip the corrupt item; keep the good ones.
                end
            end
        end
    end
end
