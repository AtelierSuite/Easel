using System.Numerics;
using System.Text.Json.Nodes;
using Easel.Editor;
using Microsoft.Graphics.Canvas;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace Easel;

public sealed partial class MainWindow
{
    CanvasPoint[] crop = [], previousCrop = [];
    int cropHandle = -1, previewGeneration;
    bool previewBusy;
    JsonArray? beforePath;
    CanvasPoint? beforeSource;

    void CancelDrag()
    {
        previewGeneration++;
        closingPath = false;
        dragStart = null;
        dragPoints.Clear();
        canvas.CancelStroke();
        canvas.SetMarquee(null);
        canvas.Preview();
        cloneSource = beforeSource;
        if (beforePath != null && tool is "pen" or "transform" or "nodes")
        {
            paths = beforePath;
            pickedNode = null;
            canvas.SetOverlay(DrawHandles);
        }
        else if (tool == "crop")
        {
            crop = previousCrop;
            canvas.SetOverlay(DrawCrop);
        }
        else canvas.SetOverlay(null);
    }

    void ResetCrop()
    {
        crop = [];
        canvas.SetOverlay(null);
    }

    void BeginCrop(CanvasPoint point)
    {
        previousCrop = [.. crop];
        cropHandle = Array.FindIndex(crop, p => double.Hypot(p.X - point.X, p.Y - point.Y) * canvas.Zoom <= 14);
        if (cropHandle < 0 && crop.Length == 4 && Box(crop[0], crop[2]).Contains(new Point(point.X, point.Y))) cropHandle = 4;
    }

    void AdjustCrop(CanvasPoint start, CanvasPoint end)
    {
        if (cropHandle == 4)
        {
            var dx = Math.Clamp(end.X - start.X, -previousCrop.Min(p => p.X), canvas.DocumentWidth - previousCrop.Max(p => p.X));
            var dy = Math.Clamp(end.Y - start.Y, -previousCrop.Min(p => p.Y), canvas.DocumentHeight - previousCrop.Max(p => p.Y));
            crop = previousCrop.Select(p => p with { X = p.X + dx, Y = p.Y + dy }).ToArray();
        }
        else if (cropMode == "straighten") crop = [start, end];
        else if (cropMode == "perspective" && cropHandle >= 0) crop[cropHandle] = end;
        else
        {
            if (cropHandle >= 0) start = previousCrop[(cropHandle + 2) % 4];
            var ratio = aspect switch { "original" => canvas.DocumentWidth / canvas.DocumentHeight, "square" => 1,
                "fourThree" => 4.0 / 3, "threeTwo" => 1.5, "sixteenNine" => 16.0 / 9, _ => 0 };
            if (ratio > 0)
            {
                var width = Math.Min(Math.Abs(end.X - start.X), (end.Y < start.Y ? start.Y : canvas.DocumentHeight - start.Y) * ratio);
                end = end with { X = start.X + Math.CopySign(width, end.X - start.X), Y = start.Y + Math.CopySign(width / ratio, end.Y - start.Y) };
            }
            var rect = Box(start, end);
            crop = [start with { X = rect.Left, Y = rect.Top }, start with { X = rect.Right, Y = rect.Top },
                start with { X = rect.Right, Y = rect.Bottom }, start with { X = rect.Left, Y = rect.Bottom }];
        }
        canvas.SetOverlay(DrawCrop);
    }

    void DrawCrop(CanvasDrawingSession session, Func<double, double, Vector2> view)
    {
        for (int i = 0; i < crop.Length; i++)
        {
            var next = crop[(i + 1) % crop.Length];
            var at = view(crop[i].X, crop[i].Y);
            var to = view(next.X, next.Y);
            session.DrawLine(at, to, Colors.Black, 3);
            session.DrawLine(at, to, Colors.White, 1);
            session.FillCircle(at, 5, Colors.White);
            session.DrawCircle(at, 5, Colors.Black, 1);
        }
    }

    void ApplyCrop()
    {
        if (crop.Length < 2) return;
        var points = new JsonArray(crop.SelectMany(p => new JsonNode?[] { p.X, p.Y }).ToArray());
        var rect = Box(crop[0], crop[Math.Min(2, crop.Length - 1)]);
        var request = cropMode switch
        {
            "straighten" => new JsonObject { ["straighten"] = points },
            "perspective" => new JsonObject { ["quad"] = points },
            _ => new JsonObject { ["rect"] = new JsonArray(rect.X, rect.Y, rect.Width, rect.Height) },
        };
        ResetCrop();
        _ = Edit("crop", request, true);
    }

    CanvasPoint Constrain(CanvasPoint point)
    {
        if (tool is "crop" or "shape" or "pen" or "nodes" or "move" or "transform" or "select") point = canvas.Snapped(point);
        return tool == "crop" ? point with { X = Math.Clamp(point.X, 0, canvas.DocumentWidth), Y = Math.Clamp(point.Y, 0, canvas.DocumentHeight) } : point;
    }

    void SelectionPreview(CanvasPoint start, CanvasPoint end)
    {
        if (selectionKind == "rectangle") { canvas.SetMarquee(Box(start, end)); return; }
        canvas.SetOverlay((session, view) =>
        {
            if (selectionKind == "ellipse")
            {
                var a = view(start.X, start.Y);
                var b = view(end.X, end.Y);
                var r = Vector2.Abs(b - a) / 2;
                session.DrawEllipse((a + b) / 2, r.X, r.Y, Colors.Black, 3);
                session.DrawEllipse((a + b) / 2, r.X, r.Y, Colors.White, 1);
            }
            if (selectionKind is not ("lasso" or "magnetic")) return;
            for (int i = 1; i < dragPoints.Count; i++)
            {
                var a = dragPoints[i - 1];
                var b = dragPoints[i];
                session.DrawLine(view(a.X, a.Y), view(b.X, b.Y), Colors.White, 2);
            }
        });
    }

    JsonObject DrawingRequest(CanvasPoint start, CanvasPoint end)
    {
        var data = new JsonObject { ["line"] = new JsonArray(start.X, start.Y, end.X, end.Y), ["color"] = ColorArray(color) };
        if (tool == "shape")
        {
            data["shape"] = shape;
            data["filled"] = filled;
            data["lineWidth"] = lineWidth;
            data["sides"] = (int)sides;
            data["cornerRadius"] = cornerRadius;
        }
        if (tool == "move")
        {
            data["action"] = "translate";
            data["peers"] = MovePeers();
            if (SelectedRow?.IsGroup == true) data["group"] = Selected;
            data["dx"] = Math.Round(end.X - start.X);
            data["dy"] = Math.Round(end.Y - start.Y);
        }
        if (tool == "gradient")
        {
            data["gradient"] = gradient;
            data["opacity"] = brushOpacity;
            var values = new JsonArray();
            foreach (var stop in stops.OrderBy(s => s.Position))
            {
                values.Add(stop.Position);
                foreach (var channel in ColorArray(stop.Color)) values.Add(channel!.DeepClone());
            }
            data["stops"] = values;
        }
        return data;
    }

    async void PreviewDrag()
    {
        if (previewBusy || doc == null || EditingMask || tool is "select" or "crop" or "pen" or "nodes" or "text" or "fill" or "eyedropper") return;
        int version = previewGeneration;
        previewBusy = true;
        try
        {
            int seen = 0;
            while (version == previewGeneration && seen != dragPoints.Count)
            {
                await Task.Delay(55);
                if (version != previewGeneration || dragStart is not { } start || dragPoints.Count == 0) return;
                seen = dragPoints.Count;
                JsonObject request;
                if (tool == "transform")
                {
                    if (pickedNode == null || paths.Count == 0) return;
                    request = distort ? Distortion() : FreePlacement();
                }
                else request = StrokeKinds.ContainsKey(tool) ? StrokeRequest(start) : DrawingRequest(start, dragPoints[^1]);
                request["doc"] = doc;
                request["layer"] = Selected;
                request["operation"] = StrokeKinds.ContainsKey(tool) ? "stroke" : tool == "move" || tool == "transform" && !distort ? "place" : tool;
                var result = await engine.Call("previewEdit", request);
                if (version == previewGeneration)
                    canvas.Preview(result.Payload, result.Response.GetProperty("width").GetInt32(), result.Response.GetProperty("height").GetInt32());
            }
        }
        catch (Exception error) { System.Diagnostics.Debug.WriteLine(error); }
        finally { previewBusy = false; }
    }
}
