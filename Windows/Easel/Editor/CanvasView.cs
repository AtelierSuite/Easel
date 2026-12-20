using System.Numerics;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Foundation;
using Windows.System;
using Windows.UI;

namespace Easel.Editor;

/// A point in the picture's own pixels, with the pen's pressure and when it was there.
public readonly record struct CanvasPoint(double X, double Y, double Pressure, double Time);

/// The picture, drawn with Win2D: zoomed and scrolled, over a checkerboard for
/// transparency, with the stroke being drawn shown over it until the engine has
/// painted it, and the selection's outline.
public sealed class CanvasView : Grid
{
    readonly CanvasControl control = new();
    CanvasBitmap? picture;
    byte[]? pendingPixels;
    int pendingWidth, pendingHeight;
    CanvasImageBrush? checkerboard;
    bool dark;

    public double DocumentWidth { get; private set; }
    public double DocumentHeight { get; private set; }
    public double Zoom { get; private set; } = 1;
    Vector2 origin;
    bool fitted;
    bool fitting;

    readonly List<CanvasPoint> stroke = new();
    Color strokeColor;
    double strokeSize, strokeOpacity;
    bool strokeErases;
    Rect? marquee;
    Action<CanvasDrawingSession, Func<double, double, Vector2>>? overlay;

    public void SetOverlay(Action<CanvasDrawingSession, Func<double, double, Vector2>>? draw)
    {
        overlay = draw;
        control.Invalidate();
    }
    CanvasGeometry? selection;
    string? selectionPath;
    float antsPhase;
    readonly DispatcherTimer ants = new() { Interval = TimeSpan.FromMilliseconds(120) };

    uint? pointer;
    bool panning;
    Point panStart;
    Vector2 originAtPanStart;
    readonly long startTicks = Environment.TickCount64;
    public bool SpaceHeld { get; set; }

    public event Action<CanvasPoint>? DragBegan;
    public event Action<CanvasPoint>? DragMoved;
    public event Action<CanvasPoint>? DragEnded;
    public event Action<Point>? ContextRequestedAt;
    public event Action? ZoomChanged;

    public CanvasView()
    {
        Children.Add(control);
        control.Draw += OnDraw;
        control.CreateResources += (_, _) =>
        {
            checkerboard = null;
            if (pendingPixels == null && picture != null) picture = null;
        };
        SizeChanged += (_, _) =>
        {
            if (!fitted || fitting) ZoomToFit();
            else control.Invalidate();
        };
        PointerPressed += OnPointerPressed;
        PointerMoved += OnPointerMoved;
        PointerReleased += OnPointerReleased;
        PointerCanceled += (_, e) => EndPointer(e, cancel: true);
        PointerWheelChanged += OnWheel;
        RightTapped += (_, e) =>
        {
            e.Handled = true;
            ContextRequestedAt?.Invoke(e.GetPosition(this));
        };
        ants.Tick += (_, _) =>
        {
            antsPhase = (antsPhase + 1) % 8;
            control.Invalidate();
        };
    }

    public void SetDark(bool isDark)
    {
        dark = isDark;
        checkerboard = null;
        control.Invalidate();
    }

    /// The flattened picture as straight-alpha RGBA, which may be smaller than the document.
    public void SetPicture(byte[] rgba, int width, int height, double documentWidth, double documentHeight)
    {
        var resized = documentWidth != DocumentWidth || documentHeight != DocumentHeight;
        DocumentWidth = documentWidth;
        DocumentHeight = documentHeight;
        // Premultiplied, as Win2D draws.
        for (var i = 0; i < rgba.Length; i += 4)
        {
            var a = rgba[i + 3];
            if (a == 255) continue;
            rgba[i] = (byte)((rgba[i] * a + 127) / 255);
            rgba[i + 1] = (byte)((rgba[i + 1] * a + 127) / 255);
            rgba[i + 2] = (byte)((rgba[i + 2] * a + 127) / 255);
        }
        pendingPixels = rgba;
        pendingWidth = width;
        pendingHeight = height;
        if (resized || !fitted) ZoomToFit();
        stroke.Clear();
        control.Invalidate();
    }

    public void Clear()
    {
        picture = null;
        pendingPixels = null;
        DocumentWidth = DocumentHeight = 0;
        selection = null;
        control.Invalidate();
    }

    // MARK: - Zoom

    public void ZoomToFit()
    {
        if (DocumentWidth <= 0 || ActualWidth <= 0) return;
        const double margin = 40;
        var zoom = Math.Min((ActualWidth - margin * 2) / DocumentWidth, (ActualHeight - margin * 2) / DocumentHeight);
        SetZoom(Math.Clamp(zoom, 0.01, 1), null);
        origin = new Vector2((float)((ActualWidth - DocumentWidth * Zoom) / 2), (float)((ActualHeight - DocumentHeight * Zoom) / 2));
        fitted = fitting = true;
        control.Invalidate();
    }

    /// Zooms keeping the picture's point under `anchor` (the view's centre when null) where it is.
    public void SetZoom(double zoom, Point? anchor)
    {
        zoom = Math.Clamp(zoom, 0.01, 64);
        var at = anchor ?? new Point(ActualWidth / 2, ActualHeight / 2);
        var before = ToDocument(at);
        Zoom = zoom;
        origin = new Vector2((float)(at.X - before.X * zoom), (float)(at.Y - before.Y * zoom));
        fitted = true;
        fitting = false;
        ZoomChanged?.Invoke();
        control.Invalidate();
    }

    public Point ToDocument(Point view) => new((view.X - origin.X) / Zoom, (view.Y - origin.Y) / Zoom);

    Vector2 ToView(double x, double y) => new((float)(x * Zoom + origin.X), (float)(y * Zoom + origin.Y));

    // MARK: - Overlays

    public void BeginStroke(Color color, double size, double opacity, bool erases)
    {
        stroke.Clear();
        strokeColor = color;
        strokeSize = size;
        strokeOpacity = opacity;
        strokeErases = erases;
    }

    public void AddStrokePoint(CanvasPoint point)
    {
        stroke.Add(point);
        control.Invalidate();
    }

    public void CancelStroke()
    {
        stroke.Clear();
        control.Invalidate();
    }

    public void SetMarquee(Rect? rect)
    {
        marquee = rect;
        control.Invalidate();
    }

    /// The selection's outline, as an SVG path in the picture's pixels.
    public void SetSelection(string? path)
    {
        if (path == selectionPath) return;
        selectionPath = path;
        selection?.Dispose();
        selection = null;
        if (!string.IsNullOrEmpty(path)) selection = SvgPath.Geometry(control, path);
        if (selection != null) ants.Start();
        else ants.Stop();
        control.Invalidate();
    }

    // MARK: - Drawing

    void OnDraw(CanvasControl sender, CanvasDrawEventArgs args)
    {
        var session = args.DrawingSession;
        session.Clear(dark ? Color.FromArgb(255, 0x1C, 0x1C, 0x1C) : Color.FromArgb(255, 0xE6, 0xE6, 0xE6));
        if (pendingPixels != null)
        {
            picture?.Dispose();
            picture = CanvasBitmap.CreateFromBytes(sender, pendingPixels, pendingWidth, pendingHeight, Windows.Graphics.DirectX.DirectXPixelFormat.R8G8B8A8UIntNormalized);
            pendingPixels = null;
        }
        if (DocumentWidth <= 0) return;
        var rect = new Rect(origin.X, origin.Y, DocumentWidth * Zoom, DocumentHeight * Zoom);
        checkerboard ??= Checkerboard(sender);
        session.FillRectangle(rect, checkerboard);
        if (picture != null)
        {
            var interpolation = Zoom * DocumentWidth / picture.SizeInPixels.Width >= 2
                ? CanvasImageInterpolation.NearestNeighbor
                : CanvasImageInterpolation.HighQualityCubic;
            session.DrawImage(picture, rect, new Rect(0, 0, picture.SizeInPixels.Width, picture.SizeInPixels.Height), 1, interpolation);
        }
        session.DrawRectangle(rect, dark ? Color.FromArgb(60, 255, 255, 255) : Color.FromArgb(40, 0, 0, 0), 1);

        if (stroke.Count > 0)
        {
            var color = strokeErases ? (dark ? Color.FromArgb(160, 30, 30, 30) : Color.FromArgb(160, 240, 240, 240)) : strokeColor;
            color.A = (byte)(color.A * Math.Clamp(strokeOpacity, 0, 1));
            var width = (float)Math.Max(1, strokeSize * Zoom);
            var style = new CanvasStrokeStyle { StartCap = CanvasCapStyle.Round, EndCap = CanvasCapStyle.Round, LineJoin = CanvasLineJoin.Round };
            using var layer = session.CreateLayer(1, rect);
            if (stroke.Count == 1)
            {
                session.FillCircle(ToView(stroke[0].X, stroke[0].Y), width / 2, color);
            }
            else
            {
                using var builder = new CanvasPathBuilder(sender);
                builder.BeginFigure(ToView(stroke[0].X, stroke[0].Y));
                for (var i = 1; i < stroke.Count; i++) builder.AddLine(ToView(stroke[i].X, stroke[i].Y));
                builder.EndFigure(CanvasFigureLoop.Open);
                using var geometry = CanvasGeometry.CreatePath(builder);
                session.DrawGeometry(geometry, color, width, style);
            }
        }

        if (selection != null)
        {
            var transform = Matrix3x2.CreateScale((float)Zoom) * Matrix3x2.CreateTranslation(origin);
            using var outline = selection.Transform(transform);
            DrawAnts(session, outline);
        }
        if (marquee is { } m)
        {
            var a = ToView(m.X, m.Y);
            var b = ToView(m.X + m.Width, m.Y + m.Height);
            using var box = CanvasGeometry.CreateRectangle(sender, new Rect(a.ToPoint(), b.ToPoint()));
            DrawAnts(session, box);
        }
        overlay?.Invoke(session, ToView);
    }

    void DrawAnts(CanvasDrawingSession session, CanvasGeometry outline)
    {
        session.DrawGeometry(outline, Colors.White, 1);
        var dashes = new CanvasStrokeStyle { CustomDashStyle = [4, 4], DashOffset = antsPhase };
        session.DrawGeometry(outline, Colors.Black, 1, dashes);
    }

    CanvasImageBrush Checkerboard(ICanvasResourceCreator creator)
    {
        const int cell = 8;
        var light = dark ? Color.FromArgb(255, 0x3A, 0x3A, 0x3A) : Colors.White;
        var shade = dark ? Color.FromArgb(255, 0x2C, 0x2C, 0x2C) : Color.FromArgb(255, 0xE0, 0xE0, 0xE0);
        var tile = new CanvasRenderTarget(creator, cell * 2, cell * 2, 96);
        using (var s = tile.CreateDrawingSession())
        {
            s.Clear(light);
            s.FillRectangle(0, 0, cell, cell, shade);
            s.FillRectangle(cell, cell, cell, cell, shade);
        }
        return new CanvasImageBrush(creator, tile) { ExtendX = CanvasEdgeBehavior.Wrap, ExtendY = CanvasEdgeBehavior.Wrap };
    }

    // MARK: - Input

    CanvasPoint PointOf(PointerRoutedEventArgs e)
    {
        var current = e.GetCurrentPoint(this);
        var at = ToDocument(current.Position);
        var pressure = current.PointerDeviceType == PointerDeviceType.Pen ? current.Properties.Pressure : 1;
        return new CanvasPoint(at.X, at.Y, pressure, (Environment.TickCount64 - startTicks) / 1000.0);
    }

    void OnPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (pointer != null || DocumentWidth <= 0) return;
        var current = e.GetCurrentPoint(this);
        if (current.Properties.IsRightButtonPressed) return;
        Focus(FocusState.Pointer);
        CapturePointer(e.Pointer);
        pointer = e.Pointer.PointerId;
        panning = current.Properties.IsMiddleButtonPressed || SpaceHeld;
        if (panning)
        {
            panStart = current.Position;
            originAtPanStart = origin;
        }
        else
        {
            DragBegan?.Invoke(PointOf(e));
        }
        e.Handled = true;
    }

    void OnPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (pointer != e.Pointer.PointerId) return;
        if (panning)
        {
            var at = e.GetCurrentPoint(this).Position;
            fitting = false;
            origin = originAtPanStart + new Vector2((float)(at.X - panStart.X), (float)(at.Y - panStart.Y));
            control.Invalidate();
        }
        else
        {
            foreach (var point in e.GetIntermediatePoints(this).Reverse())
            {
                var at = ToDocument(point.Position);
                var pressure = point.PointerDeviceType == PointerDeviceType.Pen ? point.Properties.Pressure : 1;
                DragMoved?.Invoke(new CanvasPoint(at.X, at.Y, pressure, (Environment.TickCount64 - startTicks) / 1000.0));
            }
        }
        e.Handled = true;
    }

    void OnPointerReleased(object sender, PointerRoutedEventArgs e) => EndPointer(e, cancel: false);

    void EndPointer(PointerRoutedEventArgs e, bool cancel)
    {
        if (pointer != e.Pointer.PointerId) return;
        pointer = null;
        ReleasePointerCapture(e.Pointer);
        if (!panning)
        {
            if (cancel) CancelStroke();
            DragEnded?.Invoke(PointOf(e));
        }
        panning = false;
        e.Handled = true;
    }

    void OnWheel(object sender, PointerRoutedEventArgs e)
    {
        var current = e.GetCurrentPoint(this);
        var delta = current.Properties.MouseWheelDelta;
        var modifiers = e.KeyModifiers;
        if (modifiers.HasFlag(VirtualKeyModifiers.Control))
        {
            SetZoom(Zoom * Math.Pow(1.0015, delta), current.Position);
        }
        else
        {
            var horizontal = current.Properties.IsHorizontalMouseWheel || modifiers.HasFlag(VirtualKeyModifiers.Shift);
            fitting = false;
            origin += horizontal ? new Vector2(-delta, 0) : new Vector2(0, delta);
            control.Invalidate();
        }
        e.Handled = true;
    }
}

static class Colors
{
    public static readonly Color White = Color.FromArgb(255, 255, 255, 255);
    public static readonly Color Black = Color.FromArgb(255, 0, 0, 0);
}
