using System.Text.Json.Nodes;
using Easel.Editor;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.UI;

namespace Easel;

public sealed partial class MainWindow
{
    int viewVersion, renderVersion;
    async void RefreshTiles()
    {
        int version = ++viewVersion;
        canvas.ClearTiles();
        if (doc == null || shownWidth == 0 || canvas.DocumentWidth <= shownWidth && canvas.DocumentHeight <= shownHeight ||
            canvas.Zoom * Scale <= Math.Min(shownWidth / canvas.DocumentWidth, shownHeight / canvas.DocumentHeight)) return;
        await Task.Delay(120);
        if (viewVersion != version) return;
        var a = canvas.ToDocument(new Point(0, 0));
        var b = canvas.ToDocument(new Point(canvas.ActualWidth, canvas.ActualHeight));
        int right = (int)Math.Min(canvas.DocumentWidth, Math.Ceiling(b.X));
        int bottom = (int)Math.Min(canvas.DocumentHeight, Math.Ceiling(b.Y));
        try
        {
            for (int y = Math.Max(0, (int)a.Y); y < bottom; y += 1024)
                for (int x = Math.Max(0, (int)a.X); x < right; x += 1024)
                {
                    int width = Math.Min(1024, right - x), height = Math.Min(1024, bottom - y);
                    var result = await engine.Call("region", new JsonObject { ["doc"] = doc, ["x"] = x, ["y"] = y, ["width"] = width, ["height"] = height });
                    if (viewVersion != version || result.Payload == null) return;
                    canvas.AddTile(new Rect(x, y, width, height), result.Payload);
                }
        }
        catch (Exception error) { System.Diagnostics.Debug.WriteLine(error); }
    }

    async Task Sample(CanvasPoint at)
    {
        if (doc == null || at.X < 0 || at.Y < 0 || at.X >= canvas.DocumentWidth || at.Y >= canvas.DocumentHeight) return;
        try
        {
            var result = await engine.Call("region", new JsonObject { ["doc"] = doc, ["x"] = (int)at.X, ["y"] = (int)at.Y, ["width"] = 1, ["height"] = 1 });
            if (result.Payload is [var r, var g, var b, var a])
            {
                color = Color.FromArgb(a, r, g, b);
                ShowToolOptions();
            }
        }
        catch (Exception error) { await Alert(error.Message); }
    }

    async Task AddGuide(bool vertical)
    {
        var length = vertical ? canvas.DocumentWidth : canvas.DocumentHeight;
        var position = new NumberBox { Minimum = 0, Maximum = length, Value = length / 2, Header = Loc.T("LayerEffects.Position") + " (px)" };
        if (await Confirm(Loc.T(vertical ? "Web.Guide.Vertical" : "Web.Guide.Horizontal"), position, Loc.T("Common.OK")) && double.IsFinite(position.Value))
            LayerAction("guide", new JsonObject { ["axis"] = vertical ? "vertical" : "horizontal", ["position"] = position.Value });
    }

    async Task Histogram()
    {
        if (shownPixels == null) return;
        var bins = new int[256];
        for (int i = 0; i < shownPixels.Length; i += 4)
            if (shownPixels[i + 3] > 0) bins[(54 * shownPixels[i] + 183 * shownPixels[i + 1] + 19 * shownPixels[i + 2]) >> 8]++;
        var graph = new StackPanel { Orientation = Orientation.Horizontal, Height = 150 };
        var peak = Math.Max(1, bins.Max());
        foreach (var bin in bins)
            graph.Children.Add(new Border { Width = 1.5, VerticalAlignment = VerticalAlignment.Bottom, Height = 150.0 * bin / peak,
                Background = (Brush)Application.Current.Resources["TextFillColorPrimaryBrush"] });
        await new ContentDialog { XamlRoot = Root.XamlRoot, Title = Loc.T("Windows.Histogram"), Content = graph, CloseButtonText = Loc.T("Common.Done") }.ShowAsync();
    }
}
