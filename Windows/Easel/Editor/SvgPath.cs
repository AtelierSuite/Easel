using System.Globalization;
using System.Numerics;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;

namespace Easel.Editor;

/// Path data as the engine writes it (Paintbrush's SVGWriter.pathData): absolute
/// M, L, Q, C and Z, numbers separated by spaces.
public static class SvgPath
{
    public static CanvasGeometry? Geometry(ICanvasResourceCreator creator, string data)
    {
        using var builder = new CanvasPathBuilder(creator);
        builder.SetFilledRegionDetermination(CanvasFilledRegionDetermination.Alternate);
        var open = false;
        var command = ' ';
        var numbers = new List<float>();

        void Flush()
        {
            switch (command)
            {
                case 'M' when numbers.Count >= 2:
                    if (open) builder.EndFigure(CanvasFigureLoop.Open);
                    builder.BeginFigure(numbers[0], numbers[1]);
                    open = true;
                    break;
                case 'L' when numbers.Count >= 2 && open:
                    builder.AddLine(numbers[0], numbers[1]);
                    break;
                case 'Q' when numbers.Count >= 4 && open:
                    builder.AddQuadraticBezier(new Vector2(numbers[0], numbers[1]), new Vector2(numbers[2], numbers[3]));
                    break;
                case 'C' when numbers.Count >= 6 && open:
                    builder.AddCubicBezier(new Vector2(numbers[0], numbers[1]), new Vector2(numbers[2], numbers[3]), new Vector2(numbers[4], numbers[5]));
                    break;
                case 'Z' when open:
                    builder.EndFigure(CanvasFigureLoop.Closed);
                    open = false;
                    break;
            }
            numbers.Clear();
        }

        foreach (var token in Tokens(data))
        {
            if (char.IsLetter(token[0]))
            {
                Flush();
                command = token[0];
                if (token.Length > 1 && float.TryParse(token.AsSpan(1), NumberStyles.Float, CultureInfo.InvariantCulture, out var first)) numbers.Add(first);
                if (command == 'Z') Flush();
            }
            else if (float.TryParse(token, NumberStyles.Float, CultureInfo.InvariantCulture, out var value))
            {
                numbers.Add(value);
            }
        }
        Flush();
        if (open) builder.EndFigure(CanvasFigureLoop.Open);
        return CanvasGeometry.CreatePath(builder);
    }

    static IEnumerable<string> Tokens(string data) => data.Split([' ', ',', '\n'], StringSplitOptions.RemoveEmptyEntries);
}
