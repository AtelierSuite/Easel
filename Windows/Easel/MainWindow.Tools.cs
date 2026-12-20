using System.Text.Json.Nodes;
using Easel.Editor;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.UI;

namespace Easel;

public sealed partial class MainWindow
{
    /// The tools, grouped as on the Mac and iPad: arranging, painting, retouching, adding.
    static readonly string[][] ToolGroups =
    [
        ["move", "transform", "select", "crop"],
        ["brush", "eraser", "fill", "gradient", "eyedropper"],
        ["liquify", "censor", "tone", "heal", "clone"],
        ["text", "shape", "pen", "nodes"],
    ];

    static string ToolLabel(string tool) => "Tool." + char.ToUpperInvariant(tool[0]) + tool[1..];

    static char ToolShortcut(string tool) => tool switch
    {
        "move" => 'v', "select" => 'm', "crop" => 'c', "transform" => 'w', "brush" => 'b', "eraser" => 'e', "fill" => 'g',
        "gradient" => 'd', "eyedropper" => 'i', "censor" => 'r', "tone" => 'o', "heal" => 'j', "liquify" => 'l', "clone" => 'k',
        "text" => 't', "shape" => 'u', "pen" => 'p', "nodes" => 'a', _ => ' ',
    };

    /// Tools that change pixels with strokes, and what the engine calls each stroke.
    static readonly Dictionary<string, string> StrokeKinds = new()
    {
        ["brush"] = "paint", ["eraser"] = "erase", ["censor"] = "mosaic", ["tone"] = "tone", ["heal"] = "heal", ["liquify"] = "liquify", ["clone"] = "clone",
    };

    static IconElement ToolIcon(string tool)
    {
        var icon = Icons.Tools[tool];
        if (icon.Length == 1) return new FontIcon { Glyph = icon };
        return new PathIcon { Data = Icons.Geometry(icon) };
    }

    string tool = "brush";
    Color color = Color.FromArgb(255, 0xED, 0x40, 0x6B);
    double brushSize = 24, brushOpacity = 1, brushSoftness = 0;
    readonly Dictionary<string, ToggleButton> toolButtons = new();
    CanvasPoint? dragStart;
    readonly List<CanvasPoint> dragPoints = new();
    CanvasPoint? cloneSource;

    void BuildTools()
    {
        for (var g = 0; g < ToolGroups.Length; g++)
        {
            if (g > 0)
                ToolStack.Children.Add(new Border { Height = 1, Width = 24, Margin = new Thickness(0, 6, 0, 6), Background = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"] });
            foreach (var name in ToolGroups[g])
            {
                var button = new ToggleButton
                {
                    Width = 32, Height = 32, Padding = new Thickness(0), CornerRadius = new CornerRadius(16),
                    Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
                    Content = Icons.Element(Icons.Tools[name], 16),
                };
                ToolTipService.SetToolTip(button, $"{Loc.T(ToolLabel(name))} ({char.ToUpperInvariant(ToolShortcut(name))})");
                button.Click += (_, _) => PickTool(name);
                toolButtons[name] = button;
                ToolStack.Children.Add(button);
            }
        }
        canvas.DragBegan += OnDragBegan;
        canvas.DragMoved += OnDragMoved;
        canvas.DragEnded += OnDragEnded;
        PickTool(tool);
    }

    void PickTool(string name)
    {
        foreach (var (key, button) in toolButtons) button.IsChecked = key == name;
        if (tool == name && name is "pen" or "transform" or "nodes") return;
        tool = name;
        ShowToolOptions();
        RefreshHandles();
    }

    void ResizeBrush(int direction)
    {
        brushSize = Math.Clamp(direction > 0 ? brushSize * 1.2 : brushSize / 1.2, 1, 1000);
        ShowToolOptions();
    }

    // MARK: - Options

    void ShowToolOptions()
    {
        ToolOptions.Children.Clear();
        var paints = tool is "brush" or "fill" or "gradient" or "text" or "shape" or "eyedropper" or "pen";
        if (paints) ToolOptions.Children.Add(ColorButton());
        PathOptions();
        if (StrokeKinds.ContainsKey(tool))
        {
            ToolOptions.Children.Add(OptionSlider(Loc.T("Options.Size"), 1, 500, brushSize, value => brushSize = value, value => $"{Math.Round(value)} px"));
            if (tool is "brush" or "eraser")
            {
                ToolOptions.Children.Add(OptionSlider(Loc.T("Options.Opacity"), 0, 100, brushOpacity * 100, value => brushOpacity = value / 100, value => $"{Math.Round(value)}%"));
            }
        }
    }

    FrameworkElement ColorButton()
    {
        var swatch = new Border
        {
            Width = 20, Height = 20, CornerRadius = new CornerRadius(10), Background = new SolidColorBrush(color),
            BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"], BorderThickness = new Thickness(1),
        };
        var picker = new ColorPicker { Color = color, IsAlphaEnabled = true, IsMoreButtonVisible = false, IsColorSliderVisible = true };
        picker.ColorChanged += (_, e) =>
        {
            color = e.NewColor;
            swatch.Background = new SolidColorBrush(color);
        };
        var button = new Button
        {
            Content = swatch, Padding = new Thickness(6), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
            Flyout = new Flyout { Content = picker, Placement = FlyoutPlacementMode.Bottom },
        };
        ToolTipService.SetToolTip(button, Loc.T("LayerEffects.Color"));
        return button;
    }

    static FrameworkElement OptionSlider(string label, double minimum, double maximum, double value, Action<double> changed, Func<double, string> text)
    {
        var stack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        stack.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] });
        var slider = new Slider { Minimum = minimum, Maximum = maximum, Value = value, Width = 110, VerticalAlignment = VerticalAlignment.Center };
        var shown = new TextBlock { Text = text(value), Width = 48, VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] };
        slider.ValueChanged += (_, e) =>
        {
            changed(e.NewValue);
            shown.Text = text(e.NewValue);
        };
        stack.Children.Add(slider);
        stack.Children.Add(shown);
        return stack;
    }

    static JsonArray ColorArray(Color c) => new(c.R / 255.0, c.G / 255.0, c.B / 255.0, c.A / 255.0);

    // MARK: - On the canvas

    void OnDragBegan(CanvasPoint point)
    {
        if (tool is "pen" or "nodes" or "transform") BeginPath(point);
        dragStart = point;
        dragPoints.Clear();
        dragPoints.Add(point);
        if (StrokeKinds.ContainsKey(tool))
        {
            if (tool == "clone" && (cloneSource == null || Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Menu).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down)))
            {
                // Alt-click picks where to clone from, as in Photoshop.
                cloneSource = point;
                dragStart = null;
                return;
            }
            canvas.BeginStroke(tool == "brush" ? color : Color.FromArgb(255, 128, 128, 128), brushSize, tool == "brush" ? brushOpacity : 0.35, tool == "eraser");
            canvas.AddStrokePoint(point);
        }
    }

    void OnDragMoved(CanvasPoint point)
    {
        if (dragStart is not { } start) return;
        dragPoints.Add(point);
        if (tool is "pen" or "nodes" or "transform")
        {
            if (Moved(start, point)) DragPath(point);
        }
        else if (StrokeKinds.ContainsKey(tool)) canvas.AddStrokePoint(point);
        else if (tool is "select" or "crop" or "shape") canvas.SetMarquee(Box(start, point));
        else if (tool is "gradient" or "move") canvas.SetMarquee(null);
    }

    static Rect Box(CanvasPoint a, CanvasPoint b) => new(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y), Math.Abs(a.X - b.X), Math.Abs(a.Y - b.Y));

    bool Moved(CanvasPoint start, CanvasPoint end) =>
        Math.Abs(end.X - start.X) * canvas.Zoom > 3 || Math.Abs(end.Y - start.Y) * canvas.Zoom > 3;

    void OnDragEnded(CanvasPoint end)
    {
        if (dragStart is not { } start) return;
        dragStart = null;
        canvas.SetMarquee(null);
        var moved = Moved(start, end);
        switch (tool)
        {
            case var kind when StrokeKinds.TryGetValue(kind, out var strokeKind):
                var stroke = new JsonObject
                {
                    ["kind"] = strokeKind,
                    ["points"] = new JsonArray(dragPoints.SelectMany(p => new JsonNode?[] { p.X, p.Y, p.Pressure }).ToArray()),
                    ["times"] = new JsonArray(dragPoints.Select(p => (JsonNode?)p.Time).ToArray()),
                    ["size"] = brushSize, ["opacity"] = brushOpacity, ["softness"] = brushSoftness,
                    ["color"] = ColorArray(color), ["usesPressure"] = true,
                };
                if (tool == "tone") stroke["tone"] = "dodge";
                if (tool == "clone" && cloneSource is { } source)
                {
                    stroke["dx"] = source.X - start.X;
                    stroke["dy"] = source.Y - start.Y;
                }
                _ = Edit("stroke", stroke);
                break;
            case "fill":
                _ = Edit("fill", new JsonObject { ["x"] = end.X, ["y"] = end.Y, ["color"] = ColorArray(color), ["tolerance"] = 0.1 });
                break;
            case "eyedropper":
                if (ColorAt(end.X, end.Y) is { } picked)
                {
                    color = picked;
                    ShowToolOptions();
                }
                break;
            case "gradient" when moved:
                _ = Edit("gradient", new JsonObject
                {
                    ["line"] = new JsonArray(start.X, start.Y, end.X, end.Y), ["gradient"] = "linear", ["color"] = ColorArray(color), ["opacity"] = 1,
                });
                break;
            case "transform" or "nodes" or "pen":
                EndPath(start, end, moved);
                break;
            case "move":
                _ = Move(start, end, moved);
                break;
            case "select":
                var box = Box(start, end);
                _ = SelectArea(moved
                    ? new JsonObject { ["shape"] = "rectangle", ["rect"] = new JsonArray(box.X, box.Y, box.Width, box.Height), ["mode"] = "replace" }
                    : new JsonObject { ["shape"] = "none" });
                break;
            case "crop" when moved:
                var crop = Box(start, end);
                _ = Edit("crop", new JsonObject { ["rect"] = new JsonArray(crop.X, crop.Y, crop.Width, crop.Height) }, all: true);
                break;
            case "shape" when moved:
                _ = Edit("shape", new JsonObject { ["line"] = new JsonArray(start.X, start.Y, end.X, end.Y), ["shape"] = "rectangle", ["color"] = ColorArray(color) }, all: true);
                break;
            case "text":
                _ = AddText(end);
                break;
        }
        dragPoints.Clear();
    }

    async Task Move(CanvasPoint start, CanvasPoint end, bool moved)
    {
        if (doc == null) return;
        if (!moved)
        {
            var hit = await engine.Call("hit", new JsonObject { ["doc"] = doc, ["x"] = end.X, ["y"] = end.Y });
            if (hit.Response.TryGetProperty("layer", out var layer) && layer.ValueKind == System.Text.Json.JsonValueKind.String) Select(layer.GetString()!);
            return;
        }
        await Edit("move", new JsonObject { ["dx"] = Math.Round(end.X - start.X), ["dy"] = Math.Round(end.Y - start.Y) });
    }

    async Task AddText(CanvasPoint at)
    {
        if (doc == null) return;
        var hit = await engine.Call("hit", new JsonObject { ["doc"] = doc, ["x"] = at.X, ["y"] = at.Y, ["text"] = true });
        var existing = hit.Response.TryGetProperty("string", out var s) && s.ValueKind == System.Text.Json.JsonValueKind.String ? s.GetString() : null;
        var box = new TextBox { Text = existing ?? "", AcceptsReturn = true, MinWidth = 320, MinHeight = 80, TextWrapping = TextWrapping.Wrap };
        var dialog = new ContentDialog
        {
            Title = Loc.T("Tool.Text"), Content = box, PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
            DefaultButton = ContentDialogButton.Primary, XamlRoot = Root.XamlRoot,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        if (existing != null && hit.Response.GetProperty("layer").GetString() is { } layer)
        {
            if (box.Text != existing) await Edit("text", new JsonObject { ["layer"] = layer, ["edit"] = true, ["string"] = box.Text }, all: true);
        }
        else if (box.Text.Trim().Length > 0)
        {
            await Edit("text", new JsonObject { ["x"] = at.X, ["y"] = at.Y, ["string"] = box.Text, ["color"] = ColorArray(color) }, all: true);
        }
    }
}
