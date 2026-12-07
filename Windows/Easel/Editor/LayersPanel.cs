using System.Text.Json.Nodes;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace Easel.Editor;

/// The Layers panel, as in the Apple apps: the layers and groups, top first,
/// with their thumbnails; buttons to add, duplicate, merge and delete; and the
/// picked one's appearance and mask below.
public sealed class LayersPanel : Grid
{
    readonly MainWindow owner;
    readonly ListView list = new() { SelectionMode = ListViewSelectionMode.Single, Padding = new Thickness(0, 4, 0, 4) };
    readonly StackPanel actions = new() { Orientation = Orientation.Horizontal, Spacing = 2, Margin = new Thickness(8, 2, 8, 2) };
    readonly StackPanel settings = new() { Spacing = 10, Padding = new Thickness(16, 8, 16, 16) };
    readonly Dictionary<string, Image> thumbnails = new();
    List<LayerRow> rows = new();
    bool showing;
    readonly Button duplicateButton, mergeButton, deleteButton;

    public LayersPanel(MainWindow owner)
    {
        this.owner = owner;
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(3, GridUnitType.Star), MinHeight = 160 });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(2, GridUnitType.Star) });

        list.SelectionChanged += (_, _) =>
        {
            if (showing || list.SelectedIndex < 0 || list.SelectedIndex >= rows.Count) return;
            owner.Select(rows[list.SelectedIndex].Id);
        };
        Children.Add(list);

        var add = ActionButton(Icons.Add, "Layers.NewLayer", () => owner.LayerAction("add"));
        duplicateButton = ActionButton("", "Layers.Duplicate", () => owner.LayerAction("duplicate"));
        mergeButton = ActionButton("\uE74B", "Layers.MergeDown", () => owner.LayerAction("mergeDown"));
        deleteButton = ActionButton(Icons.Delete, "Layers.Delete", () => owner.LayerAction("delete"));
        var more = ActionButton(Icons.More, "Layers.More", () => { });
        more.Flyout = MoreMenu();
        foreach (var button in new[] { add, duplicateButton, mergeButton, deleteButton, more }) actions.Children.Add(button);
        var bar = new Border
        {
            Child = actions,
            BorderBrush = Brush("CardStrokeColorDefaultBrush"),
            BorderThickness = new Thickness(0, 1, 0, 1),
        };
        SetRow(bar, 1);
        Children.Add(bar);

        var scroll = new ScrollViewer { Content = settings };
        SetRow(scroll, 2);
        Children.Add(scroll);
    }

    static Brush Brush(string key) => (Brush)Application.Current.Resources[key];

    static Button ActionButton(string glyph, string key, Action action)
    {
        var button = new Button
        {
            Content = new FontIcon { Glyph = glyph, FontSize = 14 },
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            Width = 34, Height = 30, Padding = new Thickness(0),
        };
        ToolTipService.SetToolTip(button, Loc.T(key));
        button.Click += (_, _) => action();
        return button;
    }

    MenuFlyout MoreMenu()
    {
        var menu = new MenuFlyout { Placement = FlyoutPlacementMode.Top };
        menu.Opening += (_, _) =>
        {
            menu.Items.Clear();
            foreach (var item in RowMenuItems(owner.SelectedRow)) menu.Items.Add(item);
        };
        return menu;
    }

    /// What a row's menu offers, as the Mac's Layer menu and the row's own menu do.
    public IEnumerable<MenuFlyoutItemBase> RowMenuItems(LayerRow? row)
    {
        MenuFlyoutItem Item(string key, Action action, bool enabled = true)
        {
            var item = new MenuFlyoutItem { Text = Loc.T(key), IsEnabled = enabled };
            item.Click += (_, _) => action();
            return item;
        }
        var layer = row is { IsGroup: false } ? row : null;
        yield return Item("Layers.NewLayer", () => owner.LayerAction("add"));
        var adjustments = new MenuFlyoutSubItem { Text = Loc.T("Layers.NewAdjustment") };
        foreach (var item in owner.AdjustmentMenuItems()) adjustments.Items.Add(item);
        yield return adjustments;
        yield return Item("Layers.ImportFiles", () => _ = owner.ImportImage());
        yield return new MenuFlyoutSeparator();
        if (row == null) yield break;
        yield return Item("Layers.Rename", () => _ = Rename(row));
        yield return Item("Layers.Duplicate", () => owner.LayerAction("duplicate"), layer != null);
        yield return Item("Layers.MergeDown", () => owner.LayerAction("mergeDown"), layer?.CanMergeDown == true);
        yield return Item("Layers.Delete", () => owner.LayerAction(row.IsGroup ? "deleteGroup" : "delete"));
        yield return new MenuFlyoutSeparator();
        yield return Item(row.Locked ? "Layers.Unlock" : "Layers.Lock", () => owner.Update(new JsonObject { ["locked"] = !row.Locked }, row.Id));
        if (layer != null)
        {
            yield return Item(layer.Clipped ? "Layers.ReleaseClipping" : "Layers.ClipToBelow",
                () => owner.LayerAction("clip", new JsonObject { ["clipped"] = !layer.Clipped }), layer.Clipped || layer.CanClip);
            yield return Item("Layers.Rasterize", () => owner.LayerAction("rasterize"), layer.Type is "text" or "vector" or "smart");
            yield return Item("Groups.Group", () => owner.LayerAction("group"));
        }
        else
        {
            yield return Item("Groups.Ungroup", () => owner.LayerAction("ungroup", new JsonObject { ["group"] = row.Id }));
            yield return Item("Groups.Merge", () => owner.LayerAction("mergeGroup", new JsonObject { ["group"] = row.Id }));
        }
        yield return new MenuFlyoutSeparator();
        yield return Item("Layers.Flatten", () => owner.LayerAction("flatten"), rows.Count(r => !r.IsGroup) > 1);
    }

    async Task Rename(LayerRow row)
    {
        var box = new TextBox { Text = row.Name, PlaceholderText = Loc.T("Layers.Rename.Placeholder") };
        box.SelectAll();
        var dialog = new ContentDialog
        {
            Title = Loc.T("Layers.Rename.Title"), Content = box, PrimaryButtonText = Loc.T("Layers.Rename.Confirm"),
            CloseButtonText = Loc.T("Common.Cancel"), DefaultButton = ContentDialogButton.Primary, XamlRoot = XamlRoot,
        };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary && box.Text.Trim().Length > 0)
            owner.Update(new JsonObject { ["name"] = box.Text.Trim() }, row.Id);
    }

    public void Refresh()
    {
        rows = owner.Info is { } info ? LayerRow.All(info) : new();
        showing = true;
        list.Items.Clear();
        thumbnails.Clear();
        foreach (var row in rows) list.Items.Add(RowElement(row));
        list.SelectedIndex = rows.FindIndex(r => r.Id == owner.Selected);
        showing = false;
        var selected = owner.SelectedRow;
        var layerCount = rows.Count(r => !r.IsGroup);
        duplicateButton.IsEnabled = selected is { IsGroup: false };
        mergeButton.IsEnabled = selected?.CanMergeDown == true;
        deleteButton.IsEnabled = selected != null && (selected.IsGroup || layerCount > 1);
        ShowSettings(selected);
        RefreshThumbnails();
    }

    public void RefreshThumbnails()
    {
        foreach (var (id, image) in thumbnails) _ = Load(id, image);
    }

    async Task Load(string id, Image image)
    {
        var source = await owner.Thumbnail(id);
        if (source != null) image.Source = source;
    }

    FrameworkElement RowElement(LayerRow row)
    {
        var grid = new Grid { ColumnSpacing = 6, Padding = new Thickness(row.Depth * 16, 3, 4, 3), Opacity = row.Visible ? 1 : 0.5 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var eye = new Button
        {
            Content = new FontIcon { Glyph = row.Visible ? Icons.Visible : Icons.Hidden, FontSize = 13 },
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
            Width = 28, Height = 28, Padding = new Thickness(0), VerticalAlignment = VerticalAlignment.Center,
        };
        ToolTipService.SetToolTip(eye, Loc.T(row.Visible ? "Layers.Hide" : "Layers.Show"));
        eye.Click += (_, _) => owner.Update(new JsonObject { ["visible"] = !row.Visible }, row.Id);
        grid.Children.Add(eye);

        FrameworkElement picture;
        if (row.IsGroup)
        {
            var disclosure = new Button
            {
                Content = new FontIcon { Glyph = row.Expanded ? Icons.ChevronDown : Icons.ChevronRight, FontSize = 10 },
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
                Width = 20, Height = 28, Padding = new Thickness(0),
            };
            disclosure.Click += (_, _) => owner.Update(new JsonObject { ["expanded"] = !row.Expanded }, row.Id, render: false);
            var folder = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            folder.Children.Add(disclosure);
            folder.Children.Add(new FontIcon { Glyph = Icons.Folder, FontSize = 18 });
            picture = folder;
        }
        else
        {
            var image = new Image { Width = 36, Height = 36, Stretch = Stretch.Uniform };
            thumbnails[row.Id] = image;
            picture = new Border
            {
                Width = 40, Height = 40, CornerRadius = new CornerRadius(4), Child = image,
                Background = Brush("ControlFillColorSecondaryBrush"),
                BorderBrush = Brush("CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
            };
        }
        SetColumn(picture, 1);
        grid.Children.Add(picture);

        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(new TextBlock { Text = row.Name, TextTrimming = TextTrimming.CharacterEllipsis, FontWeight = row.IsGroup ? FontWeights.SemiBold : FontWeights.Normal });
        var details = new List<string>();
        if (row.BlendMode is not ("normal" or "passThrough")) details.Add(owner.BlendModeLabel(row.BlendMode));
        if (row.Opacity < 0.995) details.Add($"{Math.Round(row.Opacity * 100)}%");
        if (details.Count > 0)
            text.Children.Add(new TextBlock { Text = string.Join(" · ", details), Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"], Foreground = Brush("TextFillColorSecondaryBrush") });
        SetColumn(text, 2);
        grid.Children.Add(text);

        var states = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        if (row.Clipped) states.Children.Add(new FontIcon { Glyph = "", FontSize = 11 });
        if (row.Masked) states.Children.Add(new FontIcon { Glyph = "", FontSize = 11 });
        if (row.Locked) states.Children.Add(new FontIcon { Glyph = Icons.Lock, FontSize = 11 });
        SetColumn(states, 3);
        grid.Children.Add(states);

        grid.ContextRequested += (_, e) =>
        {
            owner.Select(row.Id);
            var menu = new MenuFlyout();
            foreach (var item in RowMenuItems(row)) menu.Items.Add(item);
            if (e.TryGetPosition(grid, out var at)) menu.ShowAt(grid, at);
            else menu.ShowAt(grid);
            e.Handled = true;
        };
        grid.DoubleTapped += (_, _) => _ = Rename(row);
        return grid;
    }

    // MARK: - Settings

    void ShowSettings(LayerRow? row)
    {
        settings.Children.Clear();
        if (row == null) return;
        settings.Children.Add(Heading("Layers.Section.Appearance"));
        settings.Children.Add(Slider("Layers.Opacity", row.Opacity, value => owner.Update(new JsonObject { ["opacity"] = value }, row.Id)));
        if (!row.IsGroup && row.Type != "adjustment")
            settings.Children.Add(Slider("Layers.Fill", row.FillOpacity, value => owner.Update(new JsonObject { ["fillOpacity"] = value }, row.Id)));
        settings.Children.Add(BlendModes(row));
        settings.Children.Add(Toggle("Layers.Lock", row.Locked, on => owner.Update(new JsonObject { ["locked"] = on }, row.Id)));
        if (row.IsGroup) return;
        settings.Children.Add(Toggle("Layers.ClipToBelow", row.Clipped, on => owner.LayerAction("clip", new JsonObject { ["clipped"] = on }),
            !row.GroupLocked && (row.Clipped || row.CanClip)));

        settings.Children.Add(Heading("Mask.Title"));
        if (row.Masked)
        {
            settings.Children.Add(Toggle("Mask.Enabled", row.MaskEnabled, on => owner.LayerAction("enableMask", new JsonObject { ["enabled"] = on })));
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            foreach (var (key, action) in new[] { ("Mask.Invert", "invertMask"), ("Mask.Apply", "applyMask"), ("Mask.Delete", "deleteMask") })
            {
                var button = new Button { Content = Loc.T(key) };
                button.Click += (_, _) => owner.LayerAction(action);
                buttons.Children.Add(button);
            }
            settings.Children.Add(buttons);
        }
        else
        {
            var add = new Button { Content = Loc.T(owner.HasSelection ? "Mask.AddFromSelection" : "Mask.Add"), IsEnabled = !row.GroupLocked };
            add.Click += (_, _) => owner.LayerAction("addMask");
            settings.Children.Add(add);
        }
    }

    static TextBlock Heading(string key) => new()
    {
        Text = Loc.T(key), Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], Margin = new Thickness(0, 6, 0, 0),
    };

    FrameworkElement Slider(string key, double value, Action<double> changed)
    {
        var grid = new Grid { ColumnSpacing = 8 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(96) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(40) });
        grid.Children.Add(new TextBlock { Text = Loc.T(key), VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis });
        var slider = new Slider { Minimum = 0, Maximum = 100, Value = Math.Round(value * 100), StepFrequency = 1, VerticalAlignment = VerticalAlignment.Center };
        var label = new TextBlock { Text = $"{Math.Round(value * 100)}%", VerticalAlignment = VerticalAlignment.Center, HorizontalTextAlignment = TextAlignment.Right };
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(200) };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            changed(slider.Value / 100);
        };
        slider.ValueChanged += (_, e) =>
        {
            label.Text = $"{Math.Round(e.NewValue)}%";
            timer.Stop();
            timer.Start();
        };
        Grid.SetColumn(slider, 1);
        Grid.SetColumn(label, 2);
        grid.Children.Add(slider);
        grid.Children.Add(label);
        return grid;
    }

    FrameworkElement BlendModes(LayerRow row)
    {
        var grid = new Grid { ColumnSpacing = 8 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(96) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.Children.Add(new TextBlock { Text = Loc.T("Layers.BlendMode"), VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis });
        var modes = owner.BlendModes().ToList();
        if (row.IsGroup) modes.Insert(0, ("passThrough", Loc.T("Web.Layers.PassThrough")));
        var box = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
        foreach (var (_, label) in modes) box.Items.Add(label);
        box.SelectedIndex = modes.FindIndex(m => m.Id == row.BlendMode);
        box.SelectionChanged += (_, _) =>
        {
            if (box.SelectedIndex >= 0 && modes[box.SelectedIndex].Id != row.BlendMode)
                owner.Update(new JsonObject { ["blendMode"] = modes[box.SelectedIndex].Id }, row.Id);
        };
        Grid.SetColumn(box, 1);
        grid.Children.Add(box);
        return grid;
    }

    static FrameworkElement Toggle(string key, bool on, Action<bool> changed, bool enabled = true)
    {
        var toggle = new ToggleSwitch { Header = null, IsOn = on, IsEnabled = enabled, OnContent = "", OffContent = "", MinWidth = 0, HorizontalAlignment = HorizontalAlignment.Right };
        toggle.Toggled += (_, _) => changed(toggle.IsOn);
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.Children.Add(new TextBlock { Text = Loc.T(key), VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(toggle, 1);
        grid.Children.Add(toggle);
        return grid;
    }
}

/// The Adjust panel: an adjustment layer of any kind, added above the picked layer.
public sealed class AdjustmentsPanel : Grid
{
    readonly MainWindow owner;
    readonly StackPanel stack = new() { Spacing = 2, Padding = new Thickness(8) };

    public AdjustmentsPanel(MainWindow owner)
    {
        this.owner = owner;
        Children.Add(new ScrollViewer { Content = stack });
    }

    public void Refresh()
    {
        stack.Children.Clear();
        if (owner.Info is not { } info || !info.TryGetProperty("adjustmentKinds", out var groups)) return;
        var first = true;
        foreach (var group in groups.EnumerateArray())
        {
            if (!first) stack.Children.Add(new Border { Height = 1, Margin = new Thickness(8, 4, 8, 4), Background = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"] });
            first = false;
            foreach (var kind in group.EnumerateArray())
            {
                var id = kind.GetProperty("id").GetString()!;
                var button = new Button
                {
                    Content = kind.GetProperty("label").GetString(), HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Left, Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                    BorderThickness = new Thickness(0),
                };
                button.Click += (_, _) => owner.LayerAction("addAdjustment", new JsonObject { ["kind"] = id });
                stack.Children.Add(button);
            }
        }
    }
}
