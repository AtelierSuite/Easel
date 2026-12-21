using System.Numerics;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Text;
using Windows.UI;

namespace Easel.Engine;

/// Sets type for the engine (Web/engine/swift/Sources/Portable/AppKit), which
/// asks synchronously, on its own thread, while it draws a text layer: the
/// counterpart of Web/engine/text.js, with DirectWrite through Win2D.
public static unsafe partial class TextHost
{
    static byte[] result = [];
    static HashSet<string>? installed;

    [UnmanagedCallersOnly]
    public static int Text(byte* request, int length)
    {
        try
        {
            using var document = JsonDocument.Parse(new ReadOnlySpan<byte>(request, length).ToArray());
            result = Answer(document.RootElement);
            return result.Length;
        }
        catch
        {
            return -1;
        }
    }

    [UnmanagedCallersOnly]
    public static void Result(byte* destination) => result.CopyTo(new Span<byte>(destination, result.Length));

    static byte[] Answer(JsonElement request) => request.GetProperty("op").GetString() switch
    {
        "font" => Encoding.UTF8.GetBytes(IsInstalled(request.GetProperty("family").GetString() ?? "") ? "1" : "0"),
        "layout" => Encoding.UTF8.GetBytes(Layout(request).ToJsonString()),
        "draw" => Draw(request),
        _ => [],
    };

    static CanvasDevice Device => CanvasDevice.GetSharedDevice();

    static bool IsInstalled(string family)
    {
        installed ??= new HashSet<string>(CanvasTextFormat.GetSystemFontFamilies(), StringComparer.OrdinalIgnoreCase);
        return installed.Contains(family);
    }

    sealed record Fragment(string Text, string? Family, string Design, float Size, bool Bold, bool Italic, Color Color, float Tracking,
        bool Underline, float Baseline, Color? StrokeColor, float StrokeWidth);

    static Color ColorOf(JsonElement c) => Color.FromArgb(
        (byte)Math.Round(Math.Clamp(c[3].GetDouble(), 0, 1) * 255), (byte)Math.Round(Math.Clamp(c[0].GetDouble(), 0, 1) * 255),
        (byte)Math.Round(Math.Clamp(c[1].GetDouble(), 0, 1) * 255), (byte)Math.Round(Math.Clamp(c[2].GetDouble(), 0, 1) * 255));

    static List<Fragment> Fragments(JsonElement request) => request.GetProperty("fragments").EnumerateArray().Select(f => new Fragment(
        f.GetProperty("text").GetString() ?? "",
        f.TryGetProperty("family", out var family) && family.ValueKind == JsonValueKind.String ? family.GetString() : null,
        f.GetProperty("design").GetString() ?? "default",
        (float)f.GetProperty("size").GetDouble(),
        f.GetProperty("bold").GetBoolean(),
        f.GetProperty("italic").GetBoolean(),
        ColorOf(f.GetProperty("color")),
        (float)f.GetProperty("tracking").GetDouble(),
        f.GetProperty("underline").GetBoolean(),
        (float)f.GetProperty("baseline").GetDouble(),
        f.TryGetProperty("strokeColor", out var stroke) && stroke.ValueKind == JsonValueKind.Array ? ColorOf(stroke) : null,
        f.TryGetProperty("strokeWidth", out var width) && width.ValueKind == JsonValueKind.Number ? (float)width.GetDouble() : 0)).ToList();

    static string FamilyOf(Fragment fragment)
    {
        if (fragment.Family != null && IsInstalled(fragment.Family)) return fragment.Family;
        return fragment.Design switch
        {
            "serif" => "Georgia",
            "monospaced" => IsInstalled("Cascadia Mono") ? "Cascadia Mono" : "Consolas",
            _ => "Segoe UI",
        };
    }

    static CanvasTextLayout TextLayout(Fragment fragment, string text)
    {
        var format = new CanvasTextFormat
        {
            FontFamily = FamilyOf(fragment),
            FontSize = Math.Max(fragment.Size, 0.1f),
            FontWeight = fragment.Bold ? Microsoft.UI.Text.FontWeights.Bold : Microsoft.UI.Text.FontWeights.Normal,
            FontStyle = fragment.Italic ? Windows.UI.Text.FontStyle.Italic : Windows.UI.Text.FontStyle.Normal,
            WordWrapping = CanvasWordWrapping.NoWrap,
        };
        var layout = new CanvasTextLayout(Device, text, format, 0, 0);
        if (fragment.Tracking != 0 && text.Length > 0) layout.SetCharacterSpacing(0, text.Length, 0, fragment.Tracking, 0);
        return layout;
    }

    readonly record struct Metrics(double Width, double Ascent, double Descent);

    static Metrics Measure(Fragment fragment, string text)
    {
        using var layout = TextLayout(fragment, text.Length == 0 ? " " : text);
        var line = layout.LineMetrics[0];
        var width = text.Length == 0 ? 0 : layout.LayoutBoundsIncludingTrailingWhitespace.Width;
        return new Metrics(width, line.Baseline, line.Height - line.Baseline);
    }

    sealed class Piece
    {
        public int Fragment, Start, Length;
        public double X, Width;
        public bool Space;
    }

    sealed class Line
    {
        public List<Piece> Pieces = new();
        public double Width, Ascent, Descent;
        public int? LastFragment;
        public bool Wrapped;
    }

    [GeneratedRegex(@"(\r?\n|[^\S\n]+)")]
    private static partial Regex Separators();

    [GeneratedRegex(@"^\r?\n$")]
    private static partial Regex Newline();

    /// Lines broken to fit the width, with each piece's place, as text.js lays them out.
    static JsonObject Layout(JsonElement request)
    {
        var fragments = Fragments(request);
        double? width = request.TryGetProperty("width", out var w) && w.ValueKind == JsonValueKind.Number ? w.GetDouble() : null;
        if (width <= 0) width = null;
        var align = request.TryGetProperty("align", out var a) ? a.GetString() ?? "left" : "left";
        var lineHeight = request.TryGetProperty("lineHeight", out var lh) ? lh.GetDouble() : 1;
        if (lineHeight == 0) lineHeight = 1;

        var tokens = new List<(int Fragment, int Start, int Length, string Text, bool Newline, bool Space)>();
        var offset = 0;
        for (var index = 0; index < fragments.Count; index++)
        {
            foreach (var part in Separators().Split(fragments[index].Text))
            {
                if (part.Length == 0) continue;
                var newline = Newline().IsMatch(part);
                tokens.Add((index, offset, part.Length, part, newline, !newline && part.All(char.IsWhiteSpace)));
                offset += part.Length;
            }
        }

        var lines = new List<Line>();
        var line = new Line();
        void Finish(bool wrapped = false)
        {
            line.Wrapped = wrapped;
            // Spaces at the end of a broken line don't count towards its width.
            while (line.Pieces.Count > 0 && line.Pieces[^1].Space)
            {
                line.Width -= line.Pieces[^1].Width;
                line.Pieces.RemoveAt(line.Pieces.Count - 1);
            }
            if (line.Ascent == 0)
            {
                var m = fragments.Count > 0 ? Measure(fragments[Math.Min(line.LastFragment ?? 0, fragments.Count - 1)], " ") : new Metrics(0, 10, 2);
                line.Ascent = m.Ascent;
                line.Descent = m.Descent;
            }
            lines.Add(line);
            line = new Line { LastFragment = line.LastFragment };
        }
        foreach (var token in tokens)
        {
            if (token.Newline)
            {
                line.LastFragment = token.Fragment;
                Finish();
                continue;
            }
            var m = Measure(fragments[token.Fragment], token.Text);
            if (width is { } limit && line.Width + m.Width > limit && line.Pieces.Any(p => !p.Space) && !token.Space) Finish(true);
            if (token.Space && line.Pieces.Count == 0 && lines.Count > 0 && width != null) continue;
            line.Pieces.Add(new Piece { Fragment = token.Fragment, Start = token.Start, Length = token.Length, X = line.Width, Width = m.Width, Space = token.Space });
            line.Width += m.Width;
            line.Ascent = Math.Max(line.Ascent, m.Ascent + Math.Max(0, fragments[token.Fragment].Baseline));
            line.Descent = Math.Max(line.Descent, m.Descent - Math.Min(0, fragments[token.Fragment].Baseline));
            line.LastFragment = token.Fragment;
        }
        Finish();

        var boxWidth = width ?? lines.Select(l => l.Width).DefaultIfEmpty(0).Max();
        double y = 0;
        var resultLines = new JsonArray();
        foreach (var l in lines)
        {
            var height = (l.Ascent + l.Descent) * lineHeight;
            var baseline = y + height - l.Descent;
            y += height;
            var free = Math.Max(0, boxWidth - l.Width);
            var x = align == "center" ? free / 2 : align == "right" ? free : 0;
            // A justified line spreads its free width between the spaces after its first word; the last line of a paragraph doesn't.
            var firstWord = l.Pieces.FindIndex(p => !p.Space);
            var gaps = align == "justify" && l.Wrapped && firstWord >= 0 ? l.Pieces.Where((p, i) => p.Space && i > firstWord).Count() : 0;
            var extra = gaps > 0 ? free / gaps : 0;
            // Neighbouring pieces of one fragment become one.
            var pieces = new List<Piece>();
            double shift = 0;
            var split = false;
            for (var i = 0; i < l.Pieces.Count; i++)
            {
                var piece = l.Pieces[i];
                var left = piece.X + shift + x;
                var widen = extra > 0 && piece.Space && i > firstWord ? extra : 0;
                var last = pieces.Count > 0 ? pieces[^1] : null;
                if (last != null && !split && last.Fragment == piece.Fragment && last.Start + last.Length == piece.Start)
                {
                    last.Length += piece.Length;
                    last.Width = left + piece.Width + widen - last.X;
                }
                else
                {
                    pieces.Add(new Piece { Fragment = piece.Fragment, Start = piece.Start, Length = piece.Length, X = left, Width = piece.Width + widen });
                }
                shift += widen;
                split = widen > 0;
            }
            var pieceArray = new JsonArray();
            foreach (var p in pieces)
                pieceArray.Add(new JsonObject { ["fragment"] = p.Fragment, ["start"] = p.Start, ["length"] = p.Length, ["x"] = p.X, ["width"] = p.Width });
            resultLines.Add(new JsonObject
            {
                ["x"] = x, ["baseline"] = baseline, ["ascent"] = l.Ascent, ["descent"] = l.Descent, ["width"] = l.Width + shift, ["pieces"] = pieceArray,
            });
        }
        return new JsonObject { ["width"] = lines.Select(l => l.Width).DefaultIfEmpty(0).Max(), ["height"] = y, ["lines"] = resultLines };
    }

    /// The text drawn into a transparent picture, as straight-alpha RGBA.
    static byte[] Draw(JsonElement request)
    {
        var fragments = Fragments(request);
        var pixelWidth = request.GetProperty("pixelWidth").GetInt32();
        var pixelHeight = request.GetProperty("pixelHeight").GetInt32();
        var scale = (float)request.GetProperty("scale").GetDouble();
        var layout = Layout(request);
        var whole = string.Concat(fragments.Select(f => f.Text));
        using var target = new CanvasRenderTarget(Device, pixelWidth, pixelHeight, 96);
        using (var session = target.CreateDrawingSession())
        {
            session.Clear(Color.FromArgb(0, 0, 0, 0));
            session.Transform = Matrix3x2.CreateScale(scale);
            session.TextAntialiasing = CanvasTextAntialiasing.Grayscale;
            foreach (var line in layout["lines"]!.AsArray())
            {
                var baselineY = line!["baseline"]!.GetValue<double>();
                foreach (var node in line["pieces"]!.AsArray())
                {
                    var fragment = fragments[node!["fragment"]!.GetValue<int>()];
                    var start = node["start"]!.GetValue<int>();
                    var length = node["length"]!.GetValue<int>();
                    var x = (float)node["x"]!.GetValue<double>();
                    var pieceWidth = (float)node["width"]!.GetValue<double>();
                    var text = whole.Substring(start, Math.Min(length, whole.Length - start));
                    var y = (float)(baselineY - fragment.Baseline);
                    using var textLayout = TextLayout(fragment, text);
                    var top = y - textLayout.LineMetrics[0].Baseline;
                    if (fragment.StrokeWidth <= 0) session.DrawTextLayout(textLayout, x, top, fragment.Color);
                    if (fragment.StrokeWidth != 0 && fragment.StrokeColor is { } strokeColor)
                    {
                        using var outline = CanvasGeometry.CreateText(textLayout);
                        var style = new CanvasStrokeStyle { LineJoin = CanvasLineJoin.Round };
                        session.DrawGeometry(outline, x, top, strokeColor, Math.Abs(fragment.StrokeWidth) / 100 * fragment.Size, style);
                    }
                    if (fragment.Underline)
                        session.FillRectangle(x, y + fragment.Size * 0.1f, pieceWidth, Math.Max(1, fragment.Size * 0.06f), fragment.Color);
                }
            }
        }
        // Win2D gives premultiplied BGRA; the engine takes straight RGBA, as a browser's canvas gives.
        var pixels = target.GetPixelBytes();
        for (var i = 0; i < pixels.Length; i += 4)
        {
            var alpha = pixels[i + 3];
            var b = pixels[i];
            var r = pixels[i + 2];
            if (alpha is > 0 and < 255)
            {
                pixels[i] = (byte)Math.Min(255, (r * 255 + alpha / 2) / alpha);
                pixels[i + 1] = (byte)Math.Min(255, (pixels[i + 1] * 255 + alpha / 2) / alpha);
                pixels[i + 2] = (byte)Math.Min(255, (b * 255 + alpha / 2) / alpha);
            }
            else
            {
                pixels[i] = r;
                pixels[i + 2] = b;
            }
        }
        return pixels;
    }
}
