using System.Text.Json;

namespace Easel.Editor;

/// A row of the Layers list as the engine describes it: a layer or a group, at its depth.
public sealed record LayerRow(
    string Kind, string Id, string Name, int Depth, bool Visible, double Opacity, string BlendMode, bool Locked,
    bool Clipped, bool Masked, bool MaskEnabled, string Type, double FillOpacity, bool CanClip, bool CanMergeDown,
    bool Expanded, bool GroupLocked, int Effects, int Filters, string GroupId)
{
    public bool IsGroup => Kind == "group";

    public static LayerRow Parse(JsonElement e)
    {
        bool Flag(string key) => e.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.True;
        double Number(string key, double fallback) => e.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : fallback;
        string Text(string key, string fallback) => e.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? fallback : fallback;
        return new LayerRow(
            Text("kind", "layer"), Text("id", ""), Text("name", ""), (int)Number("depth", 0), Flag("visible"), Number("opacity", 1),
            Text("blendMode", "normal"), Flag("locked"), Flag("clipped"), Flag("masked"), Flag("maskEnabled"), Text("type", "pixel"),
            Number("fillOpacity", 1), Flag("canClip"), Flag("canMergeDown"), Flag("expanded"), Flag("groupLocked"),
            (int)Number("effects", 0), (int)Number("filters", 0), Text("groupID", ""));
    }

    public static List<LayerRow> All(JsonElement info) =>
        info.TryGetProperty("rows", out var rows) ? rows.EnumerateArray().Select(Parse).ToList() : new();
}
