classdef ImageAnnotator
% Static drawing helpers shared by the reasoners: the Set-of-Mark image sent to the planner and the annotated artifact frames.

    properties (Constant, Access = private)
        % CoordScale - Range model coordinates are normalized to.
        CoordScale = 1000
    end

    methods (Static)
        function annotated = drawDetections(image, inventory)
            % Draw a red dot + the inventory label at each center_2d (normalized 0-1000 -> pixels).
            annotated = image;
            if isempty(inventory)
                return
            end
            [imageHeight, imageWidth, ~] = size(image);
            radius = ImageAnnotator.markerRadius(imageWidth, imageHeight);
            for k = 1:numel(inventory)
                pixel = ImageAnnotator.normalizedToPixel(inventory(k).center_2d, imageWidth, imageHeight);
                label = strtrim(inventory(k).label);
                annotated = insertShape(annotated, "filled-circle", ...
                    [pixel, radius], Color="red", Opacity=1);
                annotated = insertText(annotated, pixel + [radius + 2, -(radius + 2)], ...
                    label, FontSize=14, BoxColor="white", TextColor="black", BoxOpacity=0.6);
            end
        end

        function annotated = drawInventoryMarks(image, inventory)
            % Draw a numbers-only Set-of-Mark (dot + number) at each inventory center (ports grounding_common.annotate_inventory).
            annotated = image;
            if isempty(inventory)
                return
            end
            [imageHeight, imageWidth, ~] = size(image);
            radius   = ImageAnnotator.markerRadius(imageWidth, imageHeight);
            fontSize = max(12, round(min(imageWidth, imageHeight) * 0.028)) + 2;

            positions = zeros(numel(inventory), 2);   % [x y] pixels
            labels    = strings(numel(inventory), 1);
            for k = 1:numel(inventory)
                positions(k, :) = ImageAnnotator.normalizedToPixel( ...
                    inventory(k).center_2d, imageWidth, imageHeight);
                labels(k) = string(k);
            end

            annotated = insertShape(annotated, "filled-circle", ...
                [positions, repmat(radius, numel(inventory), 1)], ...
                Color="red", Opacity=1);
            % Offset the number off the dot so it does not cover the center.
            textPos = positions + [radius + 2, -(radius + 2)];
            annotated = insertText(annotated, textPos, labels, ...
                FontSize=fontSize, BoxColor="white", TextColor="black", ...
                BoxOpacity=0.6);
        end

        function annotated = drawDropPoints(image, plan)
            % Draw a pick->drop arrow plus a green drop dot + "#<order> -> <dest>" per plan item (normalized 0-1000 -> pixels).
            annotated = image;
            if isempty(plan)
                return
            end
            [imageHeight, imageWidth, ~] = size(image);
            radius = ImageAnnotator.markerRadius(imageWidth, imageHeight);
            for k = 1:numel(plan)
                pickPixel = ImageAnnotator.normalizedToPixel(plan(k).pick_center_2d, imageWidth, imageHeight);
                dropPixel = ImageAnnotator.normalizedToPixel(plan(k).drop_center_2d, imageWidth, imageHeight);
                destination = "left";
                if plan(k).destination == 2
                    destination = "right";
                end
                label = "#" + plan(k).pick_priority + " -> " + destination;
                annotated = insertShape(annotated, "line", ...
                    [pickPixel, dropPixel], Color="yellow", LineWidth=2);
                annotated = ImageAnnotator.drawArrowHead(annotated, pickPixel, dropPixel);
                annotated = insertShape(annotated, "filled-circle", ...
                    [dropPixel, radius], Color="green", Opacity=1);
                annotated = insertText(annotated, dropPixel + [radius + 2, radius + 2], label, ...
                    FontSize=14, BoxColor="green", TextColor="white", BoxOpacity=0.6);
            end
        end

        function annotated = drawTaskBanner(image, task)
            % Overlay the task prompt as a wrapped banner across the top of the image.
            annotated = image;
            task = strtrim(task);
            if strlength(task) == 0
                return
            end
            imageWidth = size(image, 2);
            fontSize   = max(12, round(imageWidth * 0.018)) + 2;
            % Wrap to roughly the image width (~1.8 chars per font pixel of width).
            charsPerLine = max(20, floor(imageWidth / (fontSize * 0.6)));
            wrapped = string(textwrap({char(task)}, charsPerLine));
            banner  = strjoin(wrapped, newline);
            % Anchor the banner box at the top-center of the image.
            annotated = insertText(annotated, [round(imageWidth / 2), 0], banner, ...
                FontSize=fontSize, BoxColor="black", TextColor="white", ...
                BoxOpacity=0.6, AnchorPoint="CenterTop");
        end

        function annotated = drawLayout(image, layout)
            % Draw the bin ROI (yellow, pixels) and each table region (cyan, normalized 0-1000) on the full-frame image.
            annotated = image;
            [imageHeight, imageWidth, ~] = size(image);
            if isfield(layout, 'binRoi')
                roi = layout.binRoi;                          % [xMin yMin xMax yMax] px
                annotated = insertShape(annotated, "rectangle", ...
                    [roi(1), roi(2), roi(3) - roi(1), roi(4) - roi(2)], ...
                    Color="yellow", LineWidth=3);
                annotated = insertText(annotated, [roi(1), roi(2)], "bin", ...
                    FontSize=14, BoxColor="yellow", TextColor="black");
            end
            if isfield(layout, 'tableRegions')
                regions = layout.tableRegions;                % N x 4 normalized 0-1000
                for k = 1:size(regions, 1)
                    topLeft     = ImageAnnotator.normalizedToPixel(regions(k, 1:2), imageWidth, imageHeight);
                    bottomRight = ImageAnnotator.normalizedToPixel(regions(k, 3:4), imageWidth, imageHeight);
                    annotated = insertShape(annotated, "rectangle", ...
                        [topLeft, bottomRight - topLeft], Color="cyan", LineWidth=3);
                    annotated = insertText(annotated, topLeft, "table " + k, ...
                        FontSize=14, BoxColor="cyan", TextColor="black");
                end
            end
        end

        function annotated = drawVerdict(image, verify)
            % Draw a pass/fail banner (green PASS / red FAIL) plus the diagnostics text.
            if verify.pass
                banner = "PASS";
                color  = "green";
            else
                banner = "FAIL";
                color  = "red";
            end
            annotated = insertText(image, [10, 10], banner + ": " + verify.diagnostics, ...
                FontSize=14, BoxColor=color, TextColor="white", BoxOpacity=0.7);
        end
    end

    methods (Static, Access = private)
        function annotated = drawArrowHead(image, fromPixel, toPixel)
            % Draw a small V arrow head at toPixel pointing away from fromPixel.
            annotated = image;
            direction = toPixel - fromPixel;
            norm = hypot(direction(1), direction(2));
            if norm < 1
                return
            end
            unit = direction / norm;
            perp = [-unit(2), unit(1)];
            headLength = 12;                        % fixed small arrow head (px)
            base  = toPixel - unit * headLength;
            left  = base + perp * headLength * 0.5;
            right = base - perp * headLength * 0.5;
            annotated = insertShape(annotated, "line", ...
                [left, toPixel, right, toPixel], Color="yellow", LineWidth=2);
        end

        function radius = markerRadius(imageWidth, imageHeight)
            % Dot radius in pixels, scaled to the image (min 4 px).
            radius = max(4, round(min(imageWidth, imageHeight) * 0.008));
        end

        function pixel = normalizedToPixel(point, imageWidth, imageHeight)
            % Normalized [x y] (0-1000) -> rounded pixel [x y] in the target image.
            pixel = [ ...
                round(point(1) * imageWidth  / ImageAnnotator.CoordScale), ...
                round(point(2) * imageHeight / ImageAnnotator.CoordScale)];
        end
    end
end
