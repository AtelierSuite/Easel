using System.Text.Json;
using System.Text.Json.Nodes;
using Easel.Editor;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;

namespace Easel;

public sealed partial class MainWindow
{
    sealed record Preset(string Name, string Tip, double Size, double Opacity = 1, double Softness = 0, bool Pressure = true,
        string? Custom = null, double Taper = 0, double Speed = 0, double Scatter = 0, double SizeJitter = 0,
        double ColorJitter = 0, bool Follows = false, string Symmetry = "off");

    static readonly Preset[] presets =
    [
        new("Ink", "round", 8),
        new("DipPen", "round", 10, 1, 0, true, Taper: .5, Speed: .6),
        new("Sketch", "pencil", 6, 0.9),
        new("BrushPen", "calligraphy", 28),
        new("SoftAirbrush", "airbrush", 160, 0.6, 0, false),
        new("Pastel", "chalk", 48),
        new("Marker", "marker", 30, 0.75, 0.1),
        new("Charcoal", "charcoal", 26),
        new("Crayon", "crayon", 22),
        new("Stipple", "stipple", 24),
        new("Pixel", "pixel", 1, 1, 0, false),
        new("Bristle", "bristle", 40),
        new("DryBrush", "dryBrush", 50),
        new("Flat", "flat", 44, 1, 0, false),
        new("Spatter", "spatter", 60, 1, 0, false),
        new("Sponge", "sponge", 70, 1, 0, false),
        new("Foliage", "foliage", 50, 1, 0, false),
        new("Stars", "stars", 36, 1, 0, false),
        new("Confetti", "confetti", 40, 1, 0, false),
        new("Neon", "neon", 20, 1, 0, false),
        new("Watercolor", "watercolor", 60, 0.8, 0.3),
        new("Oil", "oil", 40),
    ];

    async void BrushLibrary(StackPanel panel, Flyout flyout)
    {
        var file = Path.Combine(storage, "Brushes.json");
        var list = new ComboBox { PlaceholderText = Loc.T("Brush.Library"), HorizontalAlignment = HorizontalAlignment.Stretch };
        panel.Children.Add(list);
        foreach (var preset in presets)
            list.Items.Add(new ComboBoxItem { Content = Loc.T("Brush.Preset." + preset.Name), Tag = preset });
        list.SelectionChanged += (_, _) =>
        {
            if (list.SelectedItem is not ComboBoxItem { Tag: Preset p }) return;
            (brushSize, brushOpacity, brushSoftness, tip, customTip, pressure) = (p.Size, p.Opacity, p.Softness, p.Tip, p.Custom, p.Pressure);
            (taper, speed, scatter, sizeJitter, colorJitter, follows, symmetry) = (p.Taper, p.Speed, p.Scatter, p.SizeJitter, p.ColorJitter, p.Follows, p.Symmetry);
            flyout.Hide();
            ShowToolOptions();
        };
        var saved = new List<Preset>();
        try
        {
            if (File.Exists(file)) saved = JsonSerializer.Deserialize<List<Preset>>(File.ReadAllText(file)) ?? [];
            foreach (var p in saved) list.Items.Add(new ComboBoxItem { Content = p.Name, Tag = p });
        }
        catch (Exception error) { await Alert(error.Message); }
        panel.Children.Add(ActionButton(Loc.T("Brush.SaveCurrent"), async () =>
        {
            flyout.Hide();
            var name = new TextBox { Header = Loc.T("Brush.Name") };
            if (!await Confirm(Loc.T("Brush.SaveCurrent"), name, Loc.T("Brush.Save")) || name.Text.Trim().Length == 0) return;
            saved.RemoveAll(p => p.Name == name.Text.Trim());
            saved.Add(new Preset(name.Text.Trim(), tip, brushSize, brushOpacity, brushSoftness, pressure, customTip, taper, speed,
                scatter, sizeJitter, colorJitter, follows, symmetry));
            try { await File.WriteAllTextAsync(file, JsonSerializer.Serialize(saved)); }
            catch (Exception error) { await Alert(error.Message); }
        }));
        panel.Children.Add(ActionButton(Loc.T("Brush.CustomTips") + "…", async () =>
        {
            flyout.Hide();
            try
            {
                var picker = Initialize(new FileOpenPicker());
                foreach (var type in PictureTypes) picker.FileTypeFilter.Add(type);
                if (await picker.PickSingleFileAsync() is not { } source) return;
                var result = await engine.Call("tips", new JsonObject(), await PictureBytes(source.Path));
                customTip = result.Response.GetProperty("id").GetString();
                tip = "custom";
            }
            catch (Exception error) { await Alert(error.Message); }
        }));
        try
        {
            var tips = await engine.Call("tips");
            int index = 0;
            foreach (var entry in tips.Response.GetProperty("tips").EnumerateArray())
            {
                var label = Loc.T("Brush.Tip.Custom") + " " + ++index;
                list.Items.Add(new ComboBoxItem { Content = label, Tag = new Preset(label, "custom", brushSize, Custom: entry.GetString()) });
            }
        }
        catch (Exception error) { await Alert(error.Message); }
    }

    JsonObject StrokeRequest(CanvasPoint start)
    {
        var data = new JsonObject
        {
            ["kind"] = tool switch { "censor" => retouch, "liquify" => push, _ => StrokeKinds[tool] },
            ["points"] = new JsonArray(dragPoints.SelectMany(p => new JsonNode?[] { p.X, p.Y, p.Pressure }).ToArray()),
            ["times"] = new JsonArray(dragPoints.Select(p => (JsonNode?)p.Time).ToArray()),
            ["size"] = brushSize, ["opacity"] = brushOpacity, ["softness"] = brushSoftness,
            ["color"] = ColorArray(color), ["usesPressure"] = pressure, ["tone"] = tone, ["angle"] = angle,
        };
        if (tool is "brush" or "eraser")
        {
            data["tip"] = tip;
            data["customTip"] = customTip;
            data["symmetry"] = symmetry;
            data["dynamics"] = new JsonObject { ["taper"] = taper, ["speed"] = speed, ["scatter"] = scatter,
                ["sizeJitter"] = sizeJitter, ["colorJitter"] = colorJitter, ["followsStroke"] = follows };
        }
        if (tool == "clone" && cloneSource is { } source)
        {
            data["dx"] = source.X - start.X;
            data["dy"] = source.Y - start.Y;
        }
        return data;
    }
}
