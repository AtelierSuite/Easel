using System.Text.Json;

namespace Easel;

internal sealed record ExportPreset(string Key, int Width, int Height, int Quality, string? Name = null)
{
    public static readonly ExportPreset[] Defaults =
    [
        new("Web", 1600, 1600, 80), new("Thumbnail", 400, 400, 75), new("Social", 1080, 1350, 90),
        new("AppStore", 1320, 2868, 0), new("FullPNG", CanvasLimits.Side, CanvasLimits.Side, 0)
    ];

    public double Scale(double width, double height) => Math.Min(1, Math.Min(Width / width, Height / height));

    public string Filename(int index)
    {
        var stem = Name == null ? Key : $"{index} - {string.Join("-", Name.Split(Path.GetInvalidFileNameChars()))}";
        return stem + (Quality == 0 ? ".png" : ".jpg");
    }

    public static List<ExportPreset> Read(string file)
    {
        if (!File.Exists(file)) return [];
        var items = JsonSerializer.Deserialize<List<ExportPreset>>(File.ReadAllBytes(file)) ?? throw new InvalidDataException();
        var keys = new HashSet<string>();
        foreach (var p in items)
            if (p == null || !Guid.TryParseExact(p.Key, "N", out _) || !keys.Add(p.Key)
                || string.IsNullOrWhiteSpace(p.Name) || p.Name.Length > 60
                || p.Width is < 1 or > CanvasLimits.Side || p.Height is < 1 or > CanvasLimits.Side
                || p.Quality != 0 && p.Quality is < 10 or > 100) throw new InvalidDataException();
        return items;
    }
}

internal static class CanvasLimits
{
    public const int Side = 30000;
    public const int Pixels = 67108864;

    public static bool Fits(double width, double height) =>
        width is >= 1 and <= Side && height is >= 1 and <= Side && Math.Ceiling(width) * Math.Ceiling(height) <= Pixels;
}
