using System.Text.Json.Nodes;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation;
using Windows.ApplicationModel.DataTransfer;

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
    readonly Dictionary<(string Id, bool Mask), Image> thumbnails = new();
    string? dragged;
    string? active;
    bool editingMask;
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
        list.CanDragItems = true;
        list.DragItemsStarting += (_, e) =>
        {
            if (e.Items.FirstOrDefault() is not Grid { Tag: LayerRow { IsGroup: false, GroupLocked: false } row })
            {
                e.Cancel = true;
                return;
            }
            dragged = row.Id;
            e.Data.RequestedOperation = DataPackageOperation.Move;
            e.Data.SetText(row.Name);
        };
        list.DragItemsCompleted += (_, _) => dragged = null;
        Children.Add(list);

        var add = ActionButton(Icons.Add, "Layers.NewLayer", () => owner.LayerAction("add"));
        duplicateButton = ActionButton("", "Layers.Duplicate", () => owner.LayerAction("duplicate"));
        mergeButton = ActionButton("\uE74B", "Layers.MergeDown", () => owner.LayerAction("mergeDown"));
        deleteButton = ActionButton(Icons.Delete, "Layers.Delete", owner.DeleteSelected);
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
        AutomationProperties.SetName(button, Loc.T(key));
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
        yield return Item(row.IsGroup ? "Groups.Delete" : "Layers.Delete", owner.DeleteSelected, owner.CanDelete(row));
        yield return new MenuFlyoutSeparator();
        yield return Item(row.Locked ? "Layers.Unlock" : "Layers.Lock", () => owner.Update(new JsonObject { ["locked"] = !row.Locked }, row.Id));
        if (layer != null)
        {
            yield return Item(layer.Clipped ? "Layers.ReleaseClipping" : "Layers.ClipToBelow",
                () => owner.LayerAction("clip", new JsonObject { ["clipped"] = !layer.Clipped }), layer.Clipped || layer.CanClip);
            yield return Item("Layers.Rasterize", () => owner.LayerAction("rasterize"), layer is { Type: "text" or "vector" or "smart", GroupLocked: false });
            yield return Item("Groups.Group", () => owner.LayerAction("group"), !layer.GroupLocked);
            if (owner.Info is { } info && info.GetProperty("groups").GetArrayLength() > 0)
            {
                var move = new MenuFlyoutSubItem { Text = Loc.T("Groups.MoveTo"), IsEnabled = !layer.GroupLocked };
                void Move(string? id) => owner.LayerAction("moveToGroup", new JsonObject { ["layer"] = row.Id, ["group"] = id });
                move.Items.Add(Item("Groups.NoGroup", () => Move(null), layer.GroupId.Length > 0));
                foreach (var group in info.GetProperty("groups").EnumerateArray())
                {
                    var id = group.GetProperty("id").GetString()!;
                    var entry = new MenuFlyoutItem { Text = group.GetProperty("name").GetString(), IsEnabled = id != layer.GroupId };
                    entry.Click += (_, _) => Move(id);
                    move.Items.Add(entry);
                }
                yield return move;
            }
        }
        else
        {
            yield return Item("Groups.Ungroup", () => owner.LayerAction("ungroup", new JsonObject { ["group"] = row.Id }));
            yield return Item("Groups.Merge", () => owner.LayerAction("mergeGroup", new JsonObject { ["group"] = row.Id }));
        }
        yield return new MenuFlyoutSeparator();
        if (row.Type == "smart")
            yield return Item("SmartObject.Edit", () => _ = owner.OpenContents(), !row.GroupLocked);
        else if (row.Type != "adjustment")
            yield return Item("SmartObject.Convert", () => owner.LayerAction("convertSmartObject",
                row.IsGroup ? new JsonObject { ["group"] = row.Id } : null), !row.GroupLocked && !row.Locked);
        yield return Item("Layers.Flatten", () => owner.LayerAction("flatten"), owner.LayerCount > 1);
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
        var next = owner.Rows;
        var previous = active;
        var targetChanged = editingMask != owner.EditingMask;
        active = owner.Selected;
        editingMask = owner.EditingMask;
        showing = true;
        var current = next.ToDictionary(r => r.Id);
        foreach (var key in thumbnails.Keys.Where(k => !current.TryGetValue(k.Id, out var row) || (k.Mask && !row.Masked)).ToArray())
            thumbnails.Remove(key);
        while (list.Items.Count > next.Count) list.Items.RemoveAt(list.Items.Count - 1);
        for (int i = 0; i < next.Count; i++)
        {
            var row = next[i];
            if (i >= list.Items.Count) list.Items.Add(RowElement(row));
            else if (rows[i] != row || ((previous != active || targetChanged) && (row.Id == active || row.Id == previous)))
                list.Items[i] = RowElement(row);
        }
        rows = next;
        list.SelectedIndex = rows.FindIndex(r => r.Id == active);
        showing = false;
        var selected = owner.SelectedRow;
        duplicateButton.IsEnabled = selected is { IsGroup: false };
        mergeButton.IsEnabled = selected?.CanMergeDown == true;
        deleteButton.IsEnabled = owner.CanDelete(selected);
        ShowSettings(selected);
        RefreshThumbnails();
    }

    public void RefreshThumbnails()
    {
        foreach (var (key, image) in thumbnails) _ = Load(key.Id, image, key.Mask);
    }

    async Task Load(string id, Image image, bool mask)
    {
        var source = await owner.Thumbnail(id, mask);
        if (source != null) image.Source = source;
    }

    FrameworkElement RowElement(LayerRow row)
    {
        var grid = new Grid { ColumnSpacing = 6, Padding = new Thickness(row.Depth * 16, 3, 4, 3), Opacity = row.Visible ? 1 : 0.5 };
        grid.Tag = row;
        AutomationProperties.SetName(grid, row.Name);
        grid.AllowDrop = true;
        grid.DragOver += (_, e) =>
        {
            if (dragged != null && dragged != row.Id) e.AcceptedOperation = DataPackageOperation.Move;
        };
        grid.Drop += (_, e) =>
        {
            var from = rows.FindIndex(r => r.Id == dragged);
            var to = rows.IndexOf(row);
            if (from < 0 || to < 0 || from == to) return;
            if (e.GetPosition(grid).Y >= grid.ActualHeight / 2) to++;
            if (to == from || to == from + 1) return;
            e.Handled = true;
            owner.LayerAction("moveRow", new JsonObject { ["from"] = from, ["to"] = to });
        };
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
        AutomationProperties.SetName(eye, Loc.T(row.Visible ? "Layers.Hide" : "Layers.Show") + " " + row.Name);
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
            AutomationProperties.SetName(disclosure, Loc.T(row.Expanded ? "Groups.Collapse" : "Groups.Expand") + " " + row.Name);
            disclosure.Click += (_, _) => owner.Update(new JsonObject { ["expanded"] = !row.Expanded }, row.Id, render: false);
            var folder = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            folder.Children.Add(disclosure);
            folder.Children.Add(new FontIcon { Glyph = Icons.Folder, FontSize = 18 });
            picture = folder;
        }
        else
        {
            var previews = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3 };
            foreach (bool mask in row.Masked ? new[] { false, true } : new[] { false })
            {
                var image = new Image { Width = 32, Height = 32, Stretch = Stretch.Uniform };
                thumbnails[(row.Id, mask)] = image;
                bool target = row.Id == active && mask == editingMask;
                var preview = new Border
                {
                    Width = 38, Height = 38, CornerRadius = new CornerRadius(4), Child = image,
                    Opacity = mask && !row.MaskEnabled ? .45 : 1,
                    Background = Brush("ControlFillColorSecondaryBrush"),
                    BorderBrush = Brush(target ? "AccentFillColorDefaultBrush" : "CardStrokeColorDefaultBrush"),
                    BorderThickness = new Thickness(target ? 2 : 1),
                };
                var label = mask ? Loc.T("Mask.Edit") : row.Name;
                AutomationProperties.SetName(preview, label);
                ToolTipService.SetToolTip(preview, label);
                preview.Tapped += (_, e) =>
                {
                    e.Handled = true;
                    owner.TargetMask(row.Id, mask && !row.GroupLocked);
                };
                previews.Children.Add(preview);
            }
            picture = previews;
        }
        SetColumn(picture, 1);
        grid.Children.Add(picture);

        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var name = row.Type == "adjustment" && row.Name.StartsWith("LayerFilter.", StringComparison.Ordinal) ? Loc.T(row.Name) : row.Name;
        text.Children.Add(new TextBlock { Text = name, TextTrimming = TextTrimming.CharacterEllipsis, FontWeight = row.IsGroup ? FontWeights.SemiBold : FontWeights.Normal });
        var details = new List<string>();
        var kind = row.Type switch
        {
            "text" => "Panel.Text.Title", "smart" => "SmartObject.Badge",
            "vector" => "Layers.Vector", "adjustment" => "Layers.Section.Adjustment", _ => null,
        };
        if (kind != null) details.Add(Loc.T(kind));
        if (row.Filters > 0) details.Add($"{Loc.T("Panel.Filters.Title")} {row.Filters}");
        if (row.Effects > 0) details.Add($"{Loc.T("Panel.Effects.Title")} {row.Effects}");
        if (row.BlendMode is not ("normal" or "passThrough")) details.Add(owner.BlendModeLabel(row.BlendMode));
        if (row.Opacity < 0.995) details.Add($"{Math.Round(row.Opacity * 100)}%");
        if (details.Count > 0)
        {
            ToolTipService.SetToolTip(text, string.Join(" · ", details));
            text.Children.Add(new TextBlock { TextTrimming = TextTrimming.CharacterEllipsis, Text = string.Join(" · ", details), Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"], Foreground = Brush("TextFillColorSecondaryBrush") });
        }
        SetColumn(text, 2);
        grid.Children.Add(text);

        var states = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        if (row.Clipped) states.Children.Add(new FontIcon { Glyph = "", FontSize = 11 });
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
        if (row.Type is "smart" or "text")
        {
            var edit = new Button { Content = Loc.T(row.Type == "smart" ? "SmartObject.Edit" : "Options.EditText"),
                HorizontalAlignment = HorizontalAlignment.Stretch, IsEnabled = !row.GroupLocked };
            edit.Click += async (_, _) =>
            {
                if (row.Type == "smart") await owner.OpenContents();
                else owner.ShowPanel("text");
            };
            settings.Children.Add(edit);
        }
        if (row.Type == "adjustment")
        {
            settings.Children.Add(Heading("Layers.Section.Adjustment"));
            var adjustment = new StylesPanel(owner).Adjustment(row);
            adjustment.IsHitTestVisible = !row.GroupLocked;
            settings.Children.Add(new ContentControl { Content = adjustment, IsEnabled = !row.GroupLocked, HorizontalContentAlignment = HorizontalAlignment.Stretch });
        }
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
            if (row.Type != "adjustment")
                settings.Children.Add(Toggle("Mask.Edit", owner.EditingMask, on => owner.TargetMask(row.Id, on), !row.GroupLocked));
            settings.Children.Add(Toggle("Mask.Enabled", row.MaskEnabled, on => owner.LayerAction("enableMask", new JsonObject { ["enabled"] = on }), !row.GroupLocked));
            void Action(string label, System.Action click, bool enabled = true)
            {
                var button = new Button { Content = Loc.T(label), IsEnabled = enabled && !row.GroupLocked, HorizontalAlignment = HorizontalAlignment.Stretch };
                button.Click += (_, _) => click();
                settings.Children.Add(button);
            }
            Action("Mask.HideSelection", () => owner.LayerAction("maskSelection", new JsonObject { ["reveal"] = false }), owner.HasSelection);
            Action("Mask.RevealSelection", () => owner.LayerAction("maskSelection", new JsonObject { ["reveal"] = true }), owner.HasSelection);
            Action("Mask.Invert", () => owner.LayerAction("invertMask"));
            if (row.Type != "adjustment")
            {
                Action("Mask.Apply", () => owner.LayerAction("applyMask"));
                Action("Mask.Delete", () => owner.LayerAction("deleteMask"));
            }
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
        // A change makes the panel again, which would take the slider away mid-drag.
        bool dragging = false;
        slider.AddHandler(UIElement.PointerPressedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => dragging = true), true);
        slider.AddHandler(UIElement.PointerCaptureLostEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => dragging = false), true);
        slider.AddHandler(UIElement.PointerReleasedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => dragging = false), true);
        timer.Tick += (_, _) =>
        {
            if (dragging && slider.IsLoaded) return;
            timer.Stop();
            if (slider.IsLoaded) changed(slider.Value / 100);
        };
        slider.ValueChanged += (_, e) =>
        {
            label.Text = $"{Math.Round(e.NewValue)}%";
            timer.Stop();
            timer.Start();
        };
        AutomationProperties.SetName(slider, Loc.T(key));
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
        AutomationProperties.SetName(box, Loc.T("Layers.BlendMode"));
        Grid.SetColumn(box, 1);
        grid.Children.Add(box);
        return grid;
    }

    static FrameworkElement Toggle(string key, bool on, Action<bool> changed, bool enabled = true)
    {
        var toggle = new ToggleSwitch { Header = null, IsOn = on, IsEnabled = enabled, OnContent = "", OffContent = "", MinWidth = 0, HorizontalAlignment = HorizontalAlignment.Right };
        AutomationProperties.SetName(toggle, Loc.T(key));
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
