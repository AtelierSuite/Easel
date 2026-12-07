using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;

namespace Easel;

/// Icons: a glyph from Segoe Fluent Icons, or for the tools it has none for,
/// a filled path on a 16 by 16 grid.
public static class Icons
{
    public const string Undo = "";
    public const string Redo = "";
    public const string Export = "";
    public const string Share = "";
    public const string Format = "";
    public const string Document = "";
    public const string Add = "";
    public const string Delete = "";
    public const string More = "";
    public const string Visible = "";
    public const string Hidden = "";
    public const string Lock = "";
    public const string Folder = "";
    public const string ChevronDown = "";
    public const string ChevronRight = "";

    public static readonly Dictionary<string, string> Tools = new()
    {
        ["move"] = "",
        ["transform"] = "M4 2h8l3 12H1zM4.9 3.2L2.6 12.8h10.8L11.1 3.2z",
        ["select"] = "",
        ["crop"] = "",
        ["brush"] = "",
        ["eraser"] = "",
        ["fill"] = "M7 1.5L13.5 8 8 13.5 1.5 7zM7 3.6L3.6 7 8 11.4 11.4 8zM13.5 10.5s1.5 2 1.5 3a1.5 1.5 0 0 1-3 0c0-1 1.5-3 1.5-3z",
        ["gradient"] = "M2 2h12v12H2zM3.2 3.2v9.6h9.6V3.2zM3.2 3.2h3v9.6h-3zM7.5 3.2h1.6v9.6H7.5zM10.4 3.2h.8v9.6h-.8z",
        ["eyedropper"] = "",
        ["liquify"] = "M8 1.5a6.5 6.5 0 1 1-6.5 6.5h1.3A5.2 5.2 0 1 0 8 2.8zM8 4.5a3.5 3.5 0 1 1-3.5 3.5h1.3A2.2 2.2 0 1 0 8 5.8z",
        ["censor"] = "M2 2h4v4H2zM10 2h4v4h-4zM6 6h4v4H6zM2 10h4v4H2zM10 10h4v4h-4z",
        ["tone"] = "M8 1.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 1 0 0-13zM8 2.8a5.2 5.2 0 0 0 0 10.4z",
        ["heal"] = "M1.5 10.5l9-9a2.1 2.1 0 0 1 3 0l1 1a2.1 2.1 0 0 1 0 3l-9 9a2.1 2.1 0 0 1-3 0l-1-1a2.1 2.1 0 0 1 0-3zM5.3 8L8 5.3 10.7 8 8 10.7z",
        ["clone"] = "M6 1.5h4v5h3.5v3h-11v-3H6zM2.5 11h11v1.5h-11zM3 14h10v1H3z",
        ["text"] = "",
        ["shape"] = "M1.5 1.5h8v3.6a4.5 4.5 0 0 0-4.4 4.4H1.5zM10.5 6a4.5 4.5 0 1 1 0 9 4.5 4.5 0 1 1 0-9zM10.5 7.3a3.2 3.2 0 1 0 0 6.4 3.2 3.2 0 1 0 0-6.4z",
        ["pen"] = "M8 1l5 6-3 8H6L3 7zM8 3.2L4.5 7.3 7 13.7h2l2.5-6.4zM7.4 6h1.2v4.5H7.4z",
        ["nodes"] = "M2 12.5h3v3H2zM11 .5h3v3h-3zM3.9 12.6C4.5 6 8 4 11.2 2.6l.5 1.1C8.7 5 5.7 7 5.2 12.7z",
    };

    public static Geometry Geometry(string data) => (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), data);

    /// An icon from the system's font, for a single character, or one of the paths above.
    public static UIElement Element(string icon, double size)
    {
        if (icon.Length == 1) return new FontIcon { Glyph = icon, FontSize = size };
        return new Viewbox { Width = size, Height = size, Child = new PathIcon { Data = Geometry(icon) } };
    }
}
