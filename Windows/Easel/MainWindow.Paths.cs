using System.Numerics;
using System.Text.Json.Nodes;
using Easel.Editor;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.UI;

namespace Easel;

public sealed partial class MainWindow
{
    JsonArray paths = new();
    JsonObject? placement;
    JsonObject? pickedNode;
    string? pickedControl;
    int handleVersion;
    static readonly string[] modes = ["free", "distort", "warp", "cylinder"];
    int transformMode;
    bool distort => transformMode != 0;
    bool pendingDistortion, closingPath;
    TextBlock? nodeHint;

    async Task ShapeBuilder()
    {
        if (doc is not { } id || Selected is not { } layer) return;
        var view = new CanvasControl { Width = 320, Height = 280 };
        var faces = new List<CanvasGeometry>();
        var chosen = new HashSet<int>();
        try
        {
            var data = await engine.Call("paths", new JsonObject { ["doc"] = id, ["layer"] = layer, ["faces"] = true });
            if (doc != id || Selected != layer) return;
            var device = CanvasDevice.GetSharedDevice();
            foreach (var face in data.Response.GetProperty("faces").EnumerateArray())
            {
                if (SvgPath.Geometry(device, face.GetString()!) is not { } geometry) return;
                faces.Add(geometry);
            }
            if (faces.Count == 0) { await Alert(Loc.T("Options.PickVectorLayer")); return; }
            var bounds = faces.Select(g => g.ComputeBounds()).ToArray();
            var left = bounds.Min(b => b.Left);
            var top = bounds.Min(b => b.Top);
            var width = Math.Max(1, bounds.Max(b => b.Right) - left);
            var height = Math.Max(1, bounds.Max(b => b.Bottom) - top);
            float scale = (float)Math.Min(300 / width, 260 / height);
            var matrix = Matrix3x2.CreateTranslation((float)(-left - width / 2), (float)(-top - height / 2))
                * Matrix3x2.CreateScale(scale) * Matrix3x2.CreateTranslation(160, 140);
            if (!Matrix3x2.Invert(matrix, out var inverse)) return;
            view.Draw += (_, args) =>
            {
                var session = args.DrawingSession;
                session.Transform = matrix;
                for (int i = 0; i < faces.Count; ++i)
                {
                    session.FillGeometry(faces[i], chosen.Contains(i) ? Color.FromArgb(255, 30, 144, 255) : Color.FromArgb(255, 211, 211, 211));
                    session.DrawGeometry(faces[i], Color.FromArgb(255, 105, 105, 105), 1.5f / scale);
                }
            };
            view.PointerPressed += (_, args) =>
            {
                var pos = args.GetCurrentPoint(view).Position;
                var point = Vector2.Transform(new Vector2((float)pos.X, (float)pos.Y), inverse);
                int index = faces.FindIndex(g => g.FillContainsPoint(point));
                if (index >= 0 && !chosen.Add(index)) chosen.Remove(index);
                view.Invalidate();
            };
            var dialog = new ContentDialog { Title = Loc.T("ShapeBuilder.Title"), Content = view, XamlRoot = Root.XamlRoot,
                PrimaryButtonText = Loc.T("ShapeBuilder.Merge"), SecondaryButtonText = Loc.T("ShapeBuilder.Delete"),
                CloseButtonText = Loc.T("Common.Cancel") };
            var result = await dialog.ShowAsync();
            if (doc != id || Selected != layer || result == ContentDialogResult.None || chosen.Count == 0) return;
            await Edit("vector", new JsonObject { ["action"] = "build", ["deleting"] = result == ContentDialogResult.Secondary,
                ["picked"] = new JsonArray(chosen.Select(i => (JsonNode?)i).ToArray()) }, all: true);
        }
        catch (Exception error) { await Alert(error.Message); }
        finally
        {
            view.RemoveFromVisualTree();
            foreach (var face in faces) face.Dispose();
        }
    }

    void PathOptions()
    {
        nodeHint = null;
        void Command(string label, Action action)
        {
            var button = new Button { Content = Loc.T(label) };
            button.Click += (_, _) => action();
            ToolOptions.Children.Add(button);
        }
        if (tool == "pen")
        {
            Command("Options.FinishPath", () => FinishPath(false));
            Command("Options.ClosePath", () => FinishPath(true));
            Command("Common.Cancel", RefreshHandles);
        }
        if (tool == "nodes")
        {
            nodeHint = new TextBlock { Text = Loc.T("Options.PickVectorLayer"), VerticalAlignment = Microsoft.UI.Xaml.VerticalAlignment.Center };
            ToolOptions.Children.Add(nodeHint);
            Command("Options.DeletePoint", () =>
            {
                if (pickedNode?.Parent is not JsonArray nodes || nodes.Count <= 2) return;
                nodes.Remove(pickedNode);
                CommitNodes();
            });
        }
        if (tool == "transform")
        {
            var mode = new ComboBox { ItemsSource = modes.Select(m => Loc.T("Transform." + Capital(m))).ToArray(), SelectedIndex = transformMode };
            mode.SelectionChanged += (_, _) =>
            {
                if (mode.SelectedIndex < 0) return;
                transformMode = mode.SelectedIndex;
                RefreshHandles();
                ShowToolOptions();
            };
            ToolOptions.Children.Add(mode);
            if (distort)
            {
                Command("Transform.Apply", ApplyDistortion);
                Command("Common.Cancel", RefreshHandles);
                return;
            }
            Command("Options.RotateLayer", () => _ = Edit("place", new JsonObject { ["action"] = "rotate" }));
            Command("Transform.Reset", () => _ = Edit("place", new JsonObject { ["action"] = "reset" }));
        }
    }

    async void RefreshHandles()
    {
        var version = ++handleVersion;
        canvas.Preview();
        pendingDistortion = false;
        if (nodeHint != null) nodeHint.Visibility = SelectedRow?.Type == "vector" ? Microsoft.UI.Xaml.Visibility.Collapsed : Microsoft.UI.Xaml.Visibility.Visible;
        paths = new();
        placement = pickedNode = null;
        canvas.SetOverlay(null);
        if (doc == null) return;
        if (tool == "crop") { canvas.SetOverlay(DrawCrop); return; }
        if (tool == "pen")
        {
            paths.Add(new JsonObject { ["nodes"] = new JsonArray() });
            canvas.SetOverlay(DrawHandles);
            return;
        }
        if (tool is not ("transform" or "nodes") || SelectedRow is not { IsGroup: false, GroupLocked: false } row ||
            row.Type == "adjustment" || (tool == "nodes" && row.Type != "vector")) return;
        try
        {
            var request = new JsonObject { ["doc"] = doc, ["layer"] = row.Id, ["action"] = "handles", ["mode"] = modes[transformMode] };
            var result = await engine.Call(tool == "nodes" ? "paths" : "transform", request);
            if (version != handleVersion) return;
            var data = JsonNode.Parse(result.Response.GetRawText())!;
            if (tool == "nodes") paths = data["paths"]!.AsArray();
            else
            {
                placement = data["placement"]!.AsObject();
                var points = data["points"]!.AsArray();
                var corners = new JsonArray();
                for (int i = 0; i < points.Count; i += 2) corners.Add(Node((double)points[i]!, (double)points[i + 1]!));
                paths.Add(new JsonObject { ["nodes"] = corners, ["closed"] = true });
            }
            canvas.SetOverlay(DrawHandles);
        }
        catch (Exception error) { if (version == handleVersion) await Alert(error.Message); }
    }

    static JsonObject Node(double x, double y) => new() { ["x"] = x, ["y"] = y };
    static double X(JsonNode n) => (double)n["x"]!;
    static double Y(JsonNode n) => (double)n["y"]!;
    static readonly string[] Controls = ["in", "out"];

    void DrawHandles(CanvasDrawingSession session, Func<double, double, Vector2> view)
    {
        var blue = Color.FromArgb(255, 0, 110, 225);
        Vector2 At(JsonNode n) => view(X(n), Y(n));
        Vector2 Arm(JsonNode n, string key) => n[key] is JsonArray a ? view((double)a[0]!, (double)a[1]!) : At(n);
        foreach (var path in paths.OfType<JsonObject>())
        {
            var nodes = path["nodes"]!.AsArray();
            if (nodes.Count == 0) continue;
            if (tool == "transform" && nodes.Count == 16)
            {
                for (int i = 0; i < nodes.Count; i++)
                {
                    var point = At(nodes[i]!);
                    if (i % 4 > 0) session.DrawLine(At(nodes[i - 1]!), point, blue, 1);
                    if (i >= 4) session.DrawLine(At(nodes[i - 4]!), point, blue, 1);
                    session.FillCircle(point, 5, Colors.White);
                    session.DrawCircle(point, 5, blue, 1);
                }
                continue;
            }
            using var builder = new Microsoft.Graphics.Canvas.Geometry.CanvasPathBuilder(session);
            builder.BeginFigure(At(nodes[0]!));
            for (int i = 1; i < nodes.Count + (path["closed"]?.GetValue<bool>() == true ? 1 : 0); i++)
            {
                var prev = nodes[i - 1]!;
                var next = nodes[i % nodes.Count]!;
                builder.AddCubicBezier(Arm(prev, "out"), Arm(next, "in"), At(next));
            }
            builder.EndFigure(Microsoft.Graphics.Canvas.Geometry.CanvasFigureLoop.Open);
            using var outline = Microsoft.Graphics.Canvas.Geometry.CanvasGeometry.CreatePath(builder);
            session.DrawGeometry(outline, Colors.White, 3);
            session.DrawGeometry(outline, blue, 1);
            foreach (var n in nodes.OfType<JsonObject>())
            {
                foreach (var key in Controls)
                {
                    if (n[key] == null) continue;
                    session.DrawLine(At(n), Arm(n, key), blue, 1);
                    session.FillCircle(Arm(n, key), 3, blue);
                }
                session.FillCircle(At(n), 5, n == pickedNode ? blue : Colors.White);
                session.DrawCircle(At(n), 5, blue, 1);
            }
        }
    }

    void BeginPath(CanvasPoint point)
    {
        pickedNode = null;
        pickedControl = null;
        double best = Math.Pow(12 / canvas.Zoom, 2);
        void Consider(JsonObject node, string? key, double x, double y)
        {
            var distance = Math.Pow(x - point.X, 2) + Math.Pow(y - point.Y, 2);
            if (distance > best) return;
            best = distance;
            pickedNode = node;
            pickedControl = key;
        }
        foreach (var path in paths.OfType<JsonObject>())
        foreach (var node in path["nodes"]!.AsArray().OfType<JsonObject>())
        {
            foreach (var key in Controls)
                if (node[key] is JsonArray a) Consider(node, key, (double)a[0]!, (double)a[1]!);
            Consider(node, null, X(node), Y(node));
        }
        if (tool == "pen" && paths.Count > 0)
        {
            var nodes = paths[0]!["nodes"]!.AsArray();
            closingPath = nodes.Count >= 3 && pickedNode == nodes[0];
            if (closingPath) return;
            pickedNode = Node(point.X, point.Y);
            nodes.Add(pickedNode);
        }
        canvas.SetOverlay(DrawHandles);
    }

    void DragPath(CanvasPoint point)
    {
        if (pickedNode is not { } node) return;
        double x = point.X, y = point.Y;
        if (tool == "pen")
        {
            node["out"] = new JsonArray(x, y);
            node["in"] = new JsonArray(2 * X(node) - x, 2 * Y(node) - y);
            node["smooth"] = true;
        }
        else if (pickedControl != null)
        {
            node[pickedControl] = new JsonArray(x, y);
            node["smooth"] = false;
        }
        else
        {
            foreach (var key in Controls)
                if (node[key] is JsonArray a) node[key] = new JsonArray((double)a[0]! + x - X(node), (double)a[1]! + y - Y(node));
            node["x"] = x;
            node["y"] = y;
            if (tool == "transform" && !distort) FreePlacement();
        }
        canvas.SetOverlay(DrawHandles);
    }

    JsonObject FreePlacement()
    {
        var corners = paths[0]!["nodes"]!.AsArray();
        int i = corners.IndexOf(pickedNode);
        var anchor = corners[(i + 2) % 4]!;
        var dx = X(pickedNode!) - X(anchor);
        var dy = Y(pickedNode!) - Y(anchor);
        double angle = (double)placement!["rotation"]!, c = Math.Cos(angle), s = Math.Sin(angle);
        double w = (dx * c + dy * s) * (i is 0 or 3 ? -1 : 1);
        double h = (dy * c - dx * s) * (i < 2 ? -1 : 1);
        double x = X(anchor) + dx / 2, y = Y(anchor) + dy / 2;
        for (int j = 0; j < 4; j++)
        {
            if (j == i || j == (i + 2) % 4) continue;
            double a = j is 0 or 3 ? -w / 2 : w / 2, b = j < 2 ? -h / 2 : h / 2;
            corners[j] = Node(x + a * c - b * s, y + a * s + b * c);
        }
        return new JsonObject { ["action"] = "set", ["x"] = x, ["y"] = y, ["rotation"] = angle,
            ["scaleX"] = w / (double)placement["width"]!, ["scaleY"] = h / (double)placement["height"]! };
    }

    void EndPath(CanvasPoint start, CanvasPoint end, bool moved)
    {
        if (tool == "pen" && closingPath) { closingPath = false; FinishPath(true); return; }
        if (!moved && tool == "nodes" && pickedNode == null) _ = Move(start, end, false);
        if (!moved || paths.Count == 0) return;
        if (pickedNode == null)
        {
            if (tool == "transform" && !distort) _ = Move(start, end, true);
            return;
        }
        DragPath(end);
        if (tool == "nodes") CommitNodes();
        if (tool != "transform") return;
        if (distort) pendingDistortion = true;
        else _ = Edit("place", FreePlacement());
    }

    void ApplyDistortion()
    {
        if (!pendingDistortion || paths.Count == 0) return;
        pendingDistortion = false;
        _ = Edit("transform", Distortion());
    }

    JsonObject Distortion()
    {
        var points = new JsonArray();
        foreach (var n in paths[0]!["nodes"]!.AsArray().OfType<JsonObject>()) { points.Add(X(n)); points.Add(Y(n)); }
        return new JsonObject { ["action"] = "apply", ["mode"] = modes[transformMode], ["points"] = points };
    }

    void FinishPath(bool closed)
    {
        if (paths.Count == 0 || paths[0]!["nodes"]!.AsArray().Count < (closed ? 3 : 2)) return;
        var path = paths[0]!.AsObject();
        path["closed"] = closed;
        path["fill"] = closed ? ColorArray(color) : null;
        path["stroke"] = closed ? null : ColorArray(color);
        path["strokeWidth"] = 4;
        pickedNode = null;
        _ = Edit("vector", new JsonObject { ["action"] = "add", ["append"] = appendPath && SelectedRow?.Type == "vector", ["paths"] = paths.DeepClone() }, all: true);
    }

    void CommitNodes() => _ = Edit("vector", new JsonObject { ["action"] = "set", ["paths"] = paths.DeepClone() }, all: true);
}
