using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Easel.Editor;

/// The panels beside the canvas, as on the Mac: a page for the picked layer
/// (Layers, Adjust, Filters, Effects, and Text while there is text to set) and
/// one for the whole document (History, Comps, Artboards), picked in the
/// toolbar, each with a row of tabs along its top.
public sealed class Inspector : Grid
{
    public enum Page { Format, Document }

    static readonly (string Id, string Key)[] FormatPanels =
        [("layers", "Panel.Layers.Title"), ("adjustments", "Panel.Adjustments.Title"), ("filters", "Panel.Filters.Title"),
         ("effects", "Panel.Effects.Title"), ("text", "Panel.Text.Title")];
    static readonly (string Id, string Key)[] DocumentPanels =
        [("history", "Panel.History.Title"), ("comps", "Panel.Comps.Title"), ("artboards", "Panel.Artboards.Title")];

    readonly MainWindow owner;
    readonly SelectorBar tabs = new();
    readonly Border content = new();
    readonly LayersPanel layers;
    readonly StylesPanel styles, text;
    readonly AdjustmentsPanel adjustments;
    readonly Dictionary<Page, string> shown = new() { [Page.Format] = "layers", [Page.Document] = "history" };
    bool building;

    public Page Current { get; private set; } = Page.Format;

    public Inspector(MainWindow owner)
    {
        this.owner = owner;
        layers = new LayersPanel(owner);
        styles = new StylesPanel(owner);
        text = new StylesPanel(owner);
        adjustments = new AdjustmentsPanel(owner);
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        tabs.Margin = new Thickness(6, 4, 6, 0);
        tabs.SelectionChanged += (_, _) =>
        {
            if (building || tabs.SelectedItem?.Tag is not string id) return;
            shown[Current] = id;
            ShowPanel();
        };
        Children.Add(tabs);
        SetRow(content, 1);
        Children.Add(content);
        ShowPage(Page.Format);
    }

    public void ShowPage(Page page)
    {
        Current = page;
        BuildTabs();
        ShowPanel();
    }

    public void ShowPanel(string id)
    {
        var page = DocumentPanels.Any(p => p.Id == id) ? Page.Document : Page.Format;
        shown[page] = id;
        ShowPage(page);
    }

    void BuildTabs()
    {
        building = true;
        tabs.Items.Clear();
        var panels = Current == Page.Format ? FormatPanels : DocumentPanels;
        var hasText = owner.SelectedRow?.Type == "text";
        foreach (var (id, key) in panels)
        {
            if (id == "text" && !hasText) continue;
            var item = new SelectorBarItem { Tag = id };
            var icon = hasText && Current == Page.Format ? id switch
            {
                "adjustments" => "\uE9E9", "filters" => "\uE71C", "effects" => "\uE8B1", _ => null,
            } : null;
            if (icon == null) item.Text = Loc.T(key);
            else item.Icon = new FontIcon { Glyph = icon, FontSize = 16 };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(item, Loc.T(key));
            ToolTipService.SetToolTip(item, Loc.T(key));
            tabs.Items.Add(item);
        }
        if (!tabs.Items.Any(i => (string)i.Tag == shown[Current])) shown[Current] = (string)tabs.Items[0].Tag;
        tabs.SelectedItem = tabs.Items.First(i => (string)i.Tag == shown[Current]);
        building = false;
    }

    void ShowPanel()
    {
        content.Child = shown[Current] switch
        {
            "layers" => (UIElement)layers,
            "adjustments" => adjustments,
            "filters" or "effects" => styles,
            "text" => text,
            _ => new TextBlock
            {
                Text = Loc.T("Windows.Inspector.NotYet"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(16),
                Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
            },
        };
        Refresh();
    }

    /// Shows the document as the engine last described it.
    public void Refresh()
    {
        var wantsText = owner.SelectedRow?.Type == "text";
        var hasText = tabs.Items.Any(i => (string)i.Tag == "text");
        if (Current == Page.Format && wantsText != hasText)
        {
            BuildTabs();
            if (content.Child != layers && content.Child != adjustments && content.Child != styles) { ShowPanel(); return; }
        }
        if (content.Child == text) text.RefreshText();
        if (content.Child == styles) styles.Refresh(shown[Current] == "effects");
        if (content.Child == layers) layers.Refresh();
        if (content.Child == adjustments) adjustments.Refresh();
    }

    public void ThumbnailsChanged() => layers.RefreshThumbnails();
}
