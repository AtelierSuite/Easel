using System.Text.Json;
using System.Text.Json.Nodes;
using Easel.Editor;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using Windows.UI;

namespace Easel;

public sealed partial class MainWindow
{
    readonly HashSet<string> movePeers = new();
    JsonArray MovePeers() => new(movePeers.Select(id => (JsonNode?)id).ToArray());

    string selectionKind = "rectangle", selectionMode = "replace", shape = "rectangle", cropMode = "frame", aspect = "free";
    string retouch = "mosaic", tone = "dodge", push = "liquify", gradient = "linear", pattern = "none";
    double tolerance = .1, radius = 4, angle, patternScale = 1, lineWidth = 8, sides = 6, cornerRadius = 24;
    bool contiguous = true, filled = true, appendPath;
    readonly List<(double Position, Color Color)> stops = new();
    string symmetry = "off", tip = "round";
    string? customTip;
    bool pressure = true, follows;
    double taper, speed, scatter, sizeJitter, colorJitter;

    FrameworkElement OptionsButton()
    {
        var flyout = new Flyout();
        var options = new StackPanel { Width = 290, Spacing = 10 };
        flyout.Content = new ScrollViewer { Content = options, MaxHeight = 490 };
        flyout.Opening += (_, _) => Populate(options, flyout);
        var button = new Button { Content = new FontIcon { Glyph = "\uE9E9", FontSize = 16 }, Flyout = flyout };
        ToolTipService.SetToolTip(button, Loc.T("Windows.Tools"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(button, "ToolSettings");
        return button;
    }

    void Populate(StackPanel panel, Flyout flyout)
    {
        panel.Children.Clear();
        void Add(UIElement control) => panel.Children.Add(control);
        void Choice(string title, string prefix, string ids, string value, Action<string> set) =>
            Add(Choices(title, ids, value, set, id => Loc.T(prefix + "." + Capital(id))));
        void Toggle(string label, bool value, Action<bool> set)
        {
            var check = new CheckBox { Content = Loc.T(label), IsChecked = value };
            check.Click += (_, _) => set(check.IsChecked == true);
            Add(check);
        }
        void Number(string label, double min, double max, double value, Action<double> set)
        {
            var box = new NumberBox { Header = Loc.T(label), Minimum = min, Maximum = max, Value = value, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
            box.ValueChanged += (_, e) => { if (double.IsFinite(e.NewValue)) set(e.NewValue); };
            Add(box);
        }
        void Percent(string label, double value, Action<double> set)
        {
            var slider = new Slider { Header = Loc.T(label), Minimum = 0, Maximum = 100, Value = value * 100 };
            slider.ValueChanged += (_, e) => set(e.NewValue / 100);
            Add(slider);
        }
        void Command(string label, Action action) => Add(ActionButton(Loc.T(label), () => { flyout.Hide(); action(); }));
        Add(new TextBlock { Text = Loc.T(ToolLabel(tool)), FontSize = 18 });
        if (tool == "select")
        {
            Choice("Tool.Select", "Select", "rectangle ellipse lasso magnetic magic object colorRange", selectionKind, x => selectionKind = x);
            Choice("Select.Mode", "Select.Mode", "replace add subtract intersect", selectionMode, x => selectionMode = x);
            if (Info is { } sliceInfo && sliceInfo.TryGetProperty("slices", out var slices))
            {
                Add(new TextBlock { Text = Loc.T("Slices.Title") });
                if (HasSelection && slices.GetArrayLength() < 256)
                {
                    var title = new TextBox { PlaceholderText = Loc.T("Slices.DefaultName") };
                    Add(title);
                    Command("Slices.Save", () => _ = Edit("layers", new JsonObject { ["action"] = "saveSlice", ["name"] = title.Text }));
                }
                foreach (var slice in slices.EnumerateArray())
                {
                    var id = slice.GetProperty("id").GetString();
                    Add(ActionButton(slice.GetProperty("name").GetString()!, () => { flyout.Hide(); _ = SelectArea(new JsonObject { ["shape"] = "slice", ["id"] = id }); }));
                    Command("Slices.Delete", () => _ = Edit("layers", new JsonObject { ["action"] = "deleteSlice", ["id"] = id }));
                }
            }
            Add(new TextBlock { Text = Loc.T("Channels.Title") });
            foreach (var id in new[] { "red", "green", "blue", "alpha" })
                Command(id == "alpha" ? "Channels.Alpha" : "Color." + Capital(id), () => _ = SelectArea(new JsonObject { ["shape"] = "channel", ["id"] = id, ["mode"] = selectionMode }));
            if (HasSelection)
            {
                var name = new TextBox { PlaceholderText = "α" };
                Add(name);
                Command("Channels.Save", () => _ = Edit("layers", new JsonObject { ["action"] = "saveChannel", ["name"] = name.Text }));
            }
            if (Info is { } channelInfo && channelInfo.TryGetProperty("channels", out var channels))
                foreach (var channel in channels.EnumerateArray())
                {
                    var id = channel.GetProperty("id").GetString();
                    Add(ActionButton(channel.GetProperty("name").GetString()!, () => { flyout.Hide(); _ = SelectArea(new JsonObject { ["shape"] = "channel", ["id"] = id, ["mode"] = selectionMode }); }));
                    Command("Channels.Delete", () => _ = Edit("layers", new JsonObject { ["action"] = "deleteChannel", ["id"] = id }));
                }
            Toggle("Select.Contiguous", contiguous, x => contiguous = x);
            Number("Select.Radius", 1, 100, radius, x => radius = x);
            if (HasSelection)
            {
                foreach (var action in new[] { "feather", "expand", "contract", "smooth", "border" })
                    Command("Select." + Capital(action), () => _ = SelectArea(new JsonObject { ["shape"] = "modify", ["modification"] = action, ["radius"] = radius }));
                double feather = 0, contrast = 0, shift = 0;
                Number("Select.Feather", 0, 100, 0, x => feather = x);
                Percent("Adjust.Contrast", 0, x => contrast = x);
                Number("LayerFilter.Offset", -100, 100, 0, x => shift = x);
                Command("Select.RefineEdge", () => _ = SelectArea(new JsonObject { ["shape"] = "refine", ["radius"] = radius,
                    ["feather"] = feather, ["contrast"] = contrast, ["shift"] = shift }));
            }
        }
        if (tool == "crop")
        {
            Choice("Crop.Mode", "Crop.Mode", "frame straighten perspective", cropMode, x => { cropMode = x; ResetCrop(); });
            Choice("Options.AspectRatio", "Crop.Aspect", "free original square fourThree threeTwo sixteenNine", aspect, x => { aspect = x; ResetCrop(); });
        }
        if (tool is "move" or "transform")
        {
            if (tool == "move" && SelectedRow is { IsGroup: false })
            {
                Add(new TextBlock { Text = Loc.T("Panel.Layers.Title") });
                foreach (var row in Rows.Where(r => !r.IsGroup && r.Id != Selected && !r.Locked && !r.GroupLocked))
                {
                    var peer = new CheckBox { Content = row.Name, IsChecked = movePeers.Contains(row.Id) };
                    peer.Click += (_, _) => { if (peer.IsChecked == true) movePeers.Add(row.Id); else movePeers.Remove(row.Id); };
                    Add(peer);
                }
                Command("Select.Deselect", movePeers.Clear);
            }
            double degrees = 0;
            Number("Options.Rotation", -360, 360, degrees, x => degrees = x);
            void Place(string action, string? edge = null, bool horizontal = true)
            {
                var data = GroupArgument();
                if (tool == "move") data["peers"] = MovePeers();
                data["action"] = action;
                data["value"] = degrees;
                data["edge"] = edge;
                data["horizontal"] = horizontal;
                _ = Edit("place", data, true);
            }
            Command("Transform.Apply", () => Place("rotation"));
            Command("Options.FitToCanvas", () => Place("fit"));
            foreach (var edge in new[] { "left", "centerX", "right", "top", "centerY", "bottom" })
                Command("Align." + Capital(edge), () => Place("align", edge));
            if (SelectedRow?.IsGroup == true || movePeers.Count > 1)
            {
                Command("Align.DistributeAcross", () => Place("distribute"));
                Command("Align.DistributeDown", () => Place("distribute", horizontal: false));
            }
        }
        if (tool == "censor")
        {
            Choice("Censor.Type", "LayerFilter", "mosaic blur motionBlur", retouch, x => retouch = x);
            Number("LayerFilters.Angle", -180, 180, angle, x => angle = x);
        }
        if (tool == "tone") Choice("Tone.Type", "Tone", "dodge burn saturate desaturate sharpen soften redEye", tone, x => tone = x);
        if (tool == "liquify") Choice("Tool.Liquify", "Tool", "liquify smudge", push, x => push = x);
        if (tool is "brush" or "eraser")
        {
            BrushLibrary(panel, flyout);
            Choice("Brush.Tip", "Brush.Tip", string.Join(" ", presets.Select(p => p.Tip).Distinct()), tip, x => { tip = x; customTip = null; });
            Choice("Symmetry.Title", "Symmetry", "off horizontal vertical both", symmetry, x => symmetry = x);
            Toggle("Options.FollowsStroke", follows, x => follows = x);
            Percent("Options.Taper", taper, x => taper = x);
            Percent("Options.SpeedThinning", speed, x => speed = x);
            Percent("Options.Scatter", scatter, x => scatter = x);
            Percent("Options.SizeJitter", sizeJitter, x => sizeJitter = x);
            Percent("Options.ColorJitter", colorJitter, x => colorJitter = x);
        }
        if (StrokeKinds.ContainsKey(tool))
        {
            Toggle("Options.PencilPressure", pressure, x => pressure = x);
            Percent("Options.Softness", brushSoftness, x => brushSoftness = x);
        }
        if (tool is "select" or "fill") Percent("Options.Tolerance", tolerance, x => tolerance = x);
        if (tool == "fill" && Info is { } info)
        {
            var patterns = info.GetProperty("patterns").EnumerateArray().ToDictionary(x => x.GetProperty("id").GetString()!, x => x.GetProperty("name").GetString()!);
            if (Guid.TryParse(pattern, out _) && !patterns.ContainsKey(pattern)) pattern = "none";
            Add(Choices("Pattern.Fill", string.Join(" ", new[] { "none", "dots", "stripes", "checker", "grid", "diagonal", "waves" }.Concat(patterns.Keys)),
                pattern, x => pattern = x, x => patterns.TryGetValue(x, out var name) ? name : Loc.T(x == "none" ? "Options.NoPattern" : "Pattern." + Capital(x))));
            Number("Pattern.Scale", .1, 10, patternScale, x => patternScale = x);
        }
        if (tool == "gradient")
        {
            Choice("Gradient.Kind", "Gradient", "linear radial angular diamond reflected", gradient, x => gradient = x);
            Percent("Options.Opacity", brushOpacity, x => brushOpacity = x);
            Add(ActionButton(Loc.T("BlendMode.Add") + " · " + Loc.T("Gradient.StopColor"), () =>
            {
                if (stops.Count == 0) { stops.Add((0, color)); stops.Add((1, Microsoft.UI.Colors.White)); }
                else stops.Add((.5, color));
                Populate(panel, flyout);
            }));
            for (int i = 0; i < stops.Count; i++)
            {
                int index = i;
                var position = new NumberBox { Minimum = 0, Maximum = 100, Value = stops[i].Position * 100, Width = 84 };
                position.ValueChanged += (_, e) => { if (double.IsFinite(e.NewValue)) stops[index] = (e.NewValue / 100, stops[index].Color); };
                var picker = new ColorPicker { Color = stops[i].Color, IsAlphaEnabled = true };
                var chip = new Border { Width = 32, Height = 18, Background = new SolidColorBrush(stops[i].Color) };
                picker.ColorChanged += (_, e) => { stops[index] = (stops[index].Position, e.NewColor); chip.Background = new SolidColorBrush(e.NewColor); };
                Add(LineOf(new Button { Content = chip, Flyout = new Flyout { Content = picker } }, position,
                    ActionButton("−", () => { stops.RemoveAt(index); if (stops.Count < 2) stops.Clear(); Populate(panel, flyout); })));
            }
        }
        if (tool == "shape")
        {
            Choice("Shape.Kind", "Shape", "rectangle roundedRectangle ellipse polygon star line arrow", shape, x => shape = x);
            Toggle("Options.ShapeFilled", filled, x => filled = x);
            Number("Shape.Sides", 3, 16, sides, x => sides = x);
            Number("Shape.CornerRadius", 0, 500, cornerRadius, x => cornerRadius = x);
            Number("Options.LineWidth", 1, 500, lineWidth, x => lineWidth = x);
        }
        if (tool == "pen") Toggle("Options.PenAddsToLayer", appendPath, x => appendPath = x);
        if (tool == "nodes")
        {
            foreach (var op in new[] { "unite", "subtract", "intersect", "exclude" })
                Command("Vector." + Capital(op), () => _ = Edit("vector", new JsonObject { ["action"] = "combine", ["operation"] = op }));
            foreach (var (label, paint) in new[] { ("Vector.AddFill", "fill"), ("Vector.AddStroke", "stroke"), ("Vector.RemovePaint", "remove") })
                Command(label, () => _ = Edit("vector", new JsonObject { ["action"] = "style", ["appearance"] = paint, ["color"] = ColorArray(color), ["width"] = lineWidth,
                    ["path"] = pickedNode?.Parent?.Parent is JsonObject selectedPath ? paths.IndexOf(selectedPath) : null }));
            var distance = 6.0;
            Number("Vector.OffsetPath.Distance", -8192, 8192, distance, x => distance = x);
            Command("Vector.OffsetPath", () => _ = Edit("vector", new JsonObject { ["action"] = "offset", ["distance"] = distance }));
            Command("Vector.OutlineStroke", () => _ = Edit("vector", new JsonObject { ["action"] = "outline" }));
            Command("ShapeBuilder.Title", () => _ = ShapeBuilder());
            var style = new JsonObject();
            void Stroke(string key, string name, string ids) => Choice("Stroke." + name, "Stroke." + (name.EndsWith("Arrow") ? "Arrow" : name),
                ids, ids.Split(' ')[0], x => style[key] = x);
            Stroke("dash", "Dash", "solid dashed dotted");
            Stroke("cap", "Cap", "round butt square");
            Stroke("join", "Join", "round miter bevel");
            Stroke("alignment", "Align", "center inside outside");
            Stroke("profile", "Profile", "uniform taper taperStart taperEnd bulge");
            Stroke("startArrow", "StartArrow", "none triangle open circle bar");
            Stroke("endArrow", "EndArrow", "none triangle open circle bar");
            Number("Options.LineWidth", 1, 500, lineWidth, x => lineWidth = x);
            Command("Stroke.Style", () => _ = Edit("vector", new JsonObject { ["action"] = "style", ["strokeStyle"] = style, ["color"] = ColorArray(color), ["strokeWidth"] = lineWidth }));
            var pathIndex = pickedNode?.Parent?.Parent is JsonObject selected ? Math.Max(0, paths.IndexOf(selected)) : 0;
            var existingText = pathIndex < paths.Count ? paths[pathIndex]?["text"] : null;
            var text = new TextBox { Header = Loc.T("Options.PathText"), Text = existingText?["string"]?.GetValue<string>() ?? "" };
            Add(text);
            var pathSize = existingText?["fontSize"]?.GetValue<double>() ?? 24;
            var pathStart = existingText?["start"]?.GetValue<double>() ?? 0;
            var pathBold = existingText?["bold"]?.GetValue<bool>() ?? false;
            Number("Text.Size", 4, 400, pathSize, x => pathSize = x);
            Percent("Options.PathText.Start", pathStart, x => pathStart = x);
            Toggle("Text.Bold", pathBold, x => pathBold = x);
            Command("Options.PathText.Apply", () =>
            {
                if (string.IsNullOrEmpty(text.Text)) return;
                var settings = new JsonObject { ["string"] = text.Text, ["fontSize"] = pathSize, ["start"] = pathStart, ["bold"] = pathBold };
                if (existingText == null) settings["color"] = ColorArray(color);
                _ = Edit("vector", new JsonObject { ["action"] = "style", ["path"] = pathIndex, ["text"] = settings });
            });
            Command("Options.PathText.Remove", () => _ = Edit("vector", new JsonObject { ["action"] = "style", ["path"] = pathIndex, ["text"] = null }));
        }
        if (tool is "brush" or "gradient" or "fill" or "select" or "nodes" or "pen" or "text" or "eyedropper" or "shape")
        {
            Command("Swatches.Add", () => LayerAction("swatch", new JsonObject { ["color"] = ColorArray(color) }));
            if (Info is { } document)
                foreach (var swatch in document.GetProperty("swatches").EnumerateArray())
                {
                    var hex = swatch.GetString()!;
                    var rgb = Convert.FromHexString(hex[1..]);
                    var value = Color.FromArgb(255, rgb[0], rgb[1], rgb[2]);
                    var button = ActionButton(hex, () => { color = value; flyout.Hide(); ShowToolOptions(); });
                    button.Background = new SolidColorBrush(value);
                    button.Foreground = new SolidColorBrush(value.R * .3 + value.G * .59 + value.B * .11 > 140 ? Microsoft.UI.Colors.Black : Microsoft.UI.Colors.White);
                    Add(button);
                }
        }
    }
}
