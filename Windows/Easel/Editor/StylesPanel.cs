using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace Easel.Editor;

public sealed class StylesPanel : Grid
{
    readonly MainWindow owner;
    readonly StackPanel items = new() { Spacing = 10, Margin = new Thickness(14) };
    readonly ScrollViewer scroll = new();
    int generation;
    string? layer;
    bool effects;

    public StylesPanel(MainWindow owner)
    {
        this.owner = owner;
        scroll.Content = items;
        Children.Add(scroll);
    }

    public async void Refresh(bool showEffects)
    {
        var version = ++generation;
        if (effects != showEffects || layer != owner.Selected) scroll.ChangeView(null, 0, null);
        layer = owner.Selected;
        effects = showEffects;
        if (owner.SelectedRow is not { IsGroup: false, GroupLocked: false } row || row.Type == "adjustment")
        {
            items.Children.Clear();
            items.Children.Add(new TextBlock { Text = Loc.T(owner.SelectedRow?.GroupLocked == true ? "Layers.Locked" : "Error.NoLayer"), TextWrapping = TextWrapping.Wrap });
            return;
        }
        try
        {
            var data = await owner.ReadStyles(row.Id);
            if (version != generation || layer != owner.Selected) return;
            items.Children.Clear();
            void Change(JsonObject change)
            {
                if (version != generation || owner.Selected != row.Id || !IsLoaded) return;
                change["layer"] = row.Id;
                owner.LayerAction("style", change);
            }
            var add = new ComboBox { PlaceholderText = Loc.T(effects ? "LayerEffects.Add" : "LayerFilters.Add"),
                HorizontalAlignment = HorizontalAlignment.Stretch };
            foreach (var kind in data[effects ? "effectKinds" : "filterKinds"]!.AsArray().OfType<JsonObject>())
                add.Items.Add(new ComboBoxItem { Content = kind["label"]!.ToString(), Tag = kind["id"]!.ToString() });
            add.SelectionChanged += (_, _) =>
            {
                if (add.SelectedItem is ComboBoxItem choice)
                    Change(new JsonObject { ["kind"] = (string)choice.Tag, ["effect"] = showEffects });
            };
            items.Children.Add(add);
            if (!effects) owner.FilterControls(items, data);
            int index = 0;
            foreach (var item in data[effects ? "effects" : "filters"]!.AsArray().OfType<JsonObject>())
            {
                int position = index++;
                void Apply(JsonObject change)
                {
                    change[showEffects ? "effectIndex" : "filterIndex"] = position;
                    Change(change);
                }
                Settings(item, Apply);
                var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
                if (!showEffects && row.Filters > 1)
                {
                    void Move(int offset, string label)
                    {
                        var target = position + offset;
                        var button = new Button { Content = offset < 0 ? "↑" : "↓", IsEnabled = target >= 0 && target < row.Filters };
                        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, Loc.T(label));
                        ToolTipService.SetToolTip(button, Loc.T(label));
                        button.Click += (_, _) => owner.LayerAction("moveFilter", new JsonObject { ["layer"] = row.Id, ["from"] = position, ["to"] = target });
                        buttons.Children.Add(button);
                    }
                    Move(-1, "Layers.MoveUp");
                    Move(1, "Layers.MoveDown");
                }
                var remove = new Button { Content = Loc.T(showEffects ? "LayerEffects.Remove" : "LayerFilters.Remove") };
                remove.Click += (_, _) => Apply(new JsonObject { ["remove"] = true });
                buttons.Children.Add(remove);
                items.Children.Add(buttons);
            }
            if (!showEffects && row.Filters > 0)
            {
                var apply = new Button { Content = Loc.T("LayerFilters.ApplyAll"), HorizontalAlignment = HorizontalAlignment.Stretch };
                apply.Click += (_, _) => owner.LayerAction("rasterize", new JsonObject { ["layer"] = row.Id });
                items.Children.Add(apply);
            }
        }
        catch (Exception error)
        {
            if (version != generation) return;
            items.Children.Clear();
            items.Children.Add(new TextBlock { Text = error.Message, TextWrapping = TextWrapping.Wrap });
        }
    }

    void Settings(JsonObject item, Action<JsonObject> Apply, bool adjustment = false)
    {
        var enabled = new CheckBox { Content = item["label"]!.ToString(), IsChecked = (bool)item["enabled"]! };
        enabled.Click += (_, _) => Apply(new JsonObject { [adjustment ? "adjustmentEnabled" : "enabled"] = enabled.IsChecked == true });
        items.Children.Add(enabled);
        if (item["opacity"] != null)
            Range(Loc.T("Layers.Opacity"), 0, 1, (double)item["opacity"]!, .01, value => Apply(new JsonObject { ["value"] = value }));
        if (item["amount"] is JsonObject amount)
            Range(Loc.T("LayerFilters.Amount"), (double)amount["min"]!, (double)amount["max"]!, (double)amount["value"]!, .01,
                value => Apply(new JsonObject { [adjustment ? "amount" : "value"] = value }));
        if (item["parameters"] is JsonArray parameters)
        {
            for (int i = 0; i < parameters.Count; i++)
            {
                int parameter = i;
                Field(parameters[i]!.AsObject(), value => Apply(new JsonObject { ["parameter"] = parameter, ["value"] = value }));
            }
        }
        foreach (var field in item["fields"]!.AsArray().OfType<JsonObject>())
            Field(field, value => Apply(new JsonObject { ["field"] = field["key"]!.ToString(), ["value"] = value }));
    }

    JsonObject Details(LayerRow row, string key)
    {
        var entry = owner.Info!.Value.GetProperty("rows").EnumerateArray().First(r => r.GetProperty("id").GetString() == row.Id);
        return JsonNode.Parse(entry.GetProperty(key).GetRawText())!.AsObject();
    }

    public FrameworkElement Adjustment(LayerRow row)
    {
        scroll.Content = null;
        items.Margin = new Thickness(0);
        items.Children.Clear();
        Settings(Details(row, "adjustment"), change =>
        {
            if (items.IsLoaded && owner.Selected == row.Id) owner.Update(change, row.Id);
        }, true);
        return items;
    }

    /// Text typed but not sent yet, and what it was typed over, by setting.
    readonly Dictionary<string, (string Initial, string Typed)> drafts = new();

    public void RefreshText()
    {
        ++generation;
        items.Children.Clear();
        if (owner.SelectedRow is not { Type: "text" } row) { drafts.Clear(); return; }
        if (layer != row.Id)
        {
            drafts.Clear();
            scroll.ChangeView(null, 0, null);
        }
        layer = row.Id;
        var text = Details(row, "text");
        void Set(string key, JsonNode? value)
        {
            if (owner.Selected == row.Id && IsLoaded && !row.GroupLocked)
                owner.Update(new JsonObject { ["text"] = new JsonObject { [key] = value } }, row.Id);
        }
        void Input(string key, string label, bool multiline)
        {
            var initial = text[key]?.ToString() ?? "";
            var box = new TextBox { Header = Loc.T(label), Text = initial, AcceptsReturn = multiline,
                TextWrapping = TextWrapping.Wrap, MaxHeight = 160, PlaceholderText = multiline ? "" : Loc.T("Text.Font.System") };
            var save = new Button { Content = Loc.T("Common.Done"), IsEnabled = false };
            box.TextChanged += (_, _) =>
            {
                save.IsEnabled = !row.GroupLocked && box.Text != initial && (!multiline || box.Text.Length > 0);
                if (!box.IsLoaded) return;
                if (box.Text == initial) drafts.Remove(key);
                else drafts[key] = (initial, box.Text);
            };
            save.Click += (_, _) =>
            {
                drafts.Remove(key);
                Set(key, box.Text);
            };
            items.Children.Add(box);
            if (multiline) owner.RunControls(items, box, text);
            if (drafts.TryGetValue(key, out var draft) && draft.Initial == initial) box.Text = draft.Typed;
            items.Children.Add(save);
        }
        void Choice(string key, string label, string[] ids, string[] names)
        {
            var box = new ComboBox { Header = Loc.T(label), HorizontalAlignment = HorizontalAlignment.Stretch,
                ItemsSource = names.Select(name => Loc.T(label + "." + name)).ToArray(), SelectedIndex = Array.IndexOf(ids, text[key]!.ToString()) };
            box.SelectionChanged += (_, _) => { if (box.SelectedIndex >= 0) Set(key, ids[box.SelectedIndex]); };
            items.Children.Add(box);
        }
        void Toggle(string key, string label, JsonNode? initial = null)
        {
            var toggle = new CheckBox { Content = Loc.T(label), IsChecked = initial == null ? (bool)text[key]! : text[key] != null };
            toggle.Click += (_, _) => Set(key, initial == null ? JsonValue.Create(toggle.IsChecked == true) : toggle.IsChecked == true ? initial.DeepClone() : null);
            items.Children.Add(toggle);
        }
        void ColorField(JsonObject source, string? parent = null) =>
            Field(new JsonObject { ["label"] = "Text.Color", ["color"] = source["color"]!.DeepClone() },
                value => Set(parent ?? "color", parent == null ? value : new JsonObject { ["color"] = value }));
        void Number(string key, string label, double min, double max, double step, string? parent = null)
        {
            var source = parent == null ? text : text[parent]!.AsObject();
            var current = (double)source[key]!;
            Range(Loc.T(label), min, Math.Max(max, current), current, step, value =>
                Set(parent ?? key, parent == null ? JsonValue.Create(value) : new JsonObject { [key] = value }));
        }
        Input("string", "Options.EditText", true);
        Input("fontName", "Text.Font", false);
        Choice("design", "Text.Design", ["standard", "serif", "rounded", "monospaced"], ["Default", "Serif", "Rounded", "Monospaced"]);
        Toggle("bold", "Text.Bold");
        Toggle("italic", "Text.Italic");
        Choice("alignment", "Text.Alignment", ["leading", "center", "trailing"], ["Leading", "Center", "Trailing"]);
        Number("fontSize", "Text.Size", 4, 1500, 1);
        Number("tracking", "Text.Tracking", -.2, 1, .01);
        Number("lineSpacing", "Text.LineSpacing", .6, 3, .05);
        Toggle("kerning", "Text.Kerning");
        ColorField(text);
        Toggle("boxWidth", "Text.Box", Math.Max(10, (double)text["naturalWidth"]!));
        if (text["boxWidth"] != null) Number("boxWidth", "Text.Box.Width", 10, owner.Info!.Value.GetProperty("width").GetDouble() * 1.5, 1);
        Toggle("outline", "Text.Outline.Show", new JsonObject());
        if (text["outline"] is JsonObject outline)
        {
            ColorField(outline, "outline");
            Number("width", "Text.Outline.Width", .01, .3, .01, "outline");
        }
        Toggle("background", "Text.Background.Show", new JsonObject());
        if (text["background"] is JsonObject background)
        {
            ColorField(background, "background");
            Number("padding", "Text.Background.Padding", 0, 1, .01, "background");
            Number("cornerRadius", "Text.Background.Corners", 0, 1, .01, "background");
        }
        foreach (var control in items.Children.OfType<Control>()) control.IsEnabled &= !row.GroupLocked;
    }

    void Field(JsonObject field, Action<JsonNode> apply)
    {
        var label = Loc.T(field["label"]!.ToString());
        if (field["hue"] is { } hue) label = $"{hue}° · {label}";
        var style = field["style"]?.ToString();
        if (field["color"] is JsonArray rgba)
        {
            byte Channel(int i) => (byte)Math.Round(Math.Clamp((double)rgba[i]!, 0, 1) * 255);
            var original = Color.FromArgb(Channel(3), Channel(0), Channel(1), Channel(2));
            var picker = new ColorPicker { Color = original, IsAlphaEnabled = true, IsMoreButtonVisible = false };
            var flyout = new Flyout { Content = picker };
            flyout.Closed += (_, _) =>
            {
                var c = picker.Color;
                if (!c.Equals(original)) apply(new JsonArray(c.R / 255d, c.G / 255d, c.B / 255d, c.A / 255d));
            };
            var swatch = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            swatch.Children.Add(new Border { Background = new SolidColorBrush(original), Width = 22, Height = 22, CornerRadius = new CornerRadius(11) });
            swatch.Children.Add(new TextBlock { Text = label });
            items.Children.Add(new Button { Content = swatch, Flyout = flyout });
            return;
        }
        var value = field["value"]!;
        if (style == "toggle" || value.GetValueKind() is System.Text.Json.JsonValueKind.True or System.Text.Json.JsonValueKind.False)
        {
            var toggle = new CheckBox { Content = label, IsChecked = style == "toggle" ? (double)value >= .5 : (bool)value };
            toggle.Click += (_, _) => apply(style == "toggle" ? JsonValue.Create(toggle.IsChecked == true ? 1 : 0)! : JsonValue.Create(toggle.IsChecked == true)!);
            items.Children.Add(toggle);
        }
        else if (field["choices"] is JsonArray options)
        {
            var box = new ComboBox { Header = label, HorizontalAlignment = HorizontalAlignment.Stretch };
            foreach (var option in options)
            {
                var pair = option as JsonArray;
                box.Items.Add(pair == null ? option!.ToString() : pair[1]!.ToString());
                if (pair != null && pair[0]!.ToString() == value.ToString()) box.SelectedIndex = box.Items.Count - 1;
            }
            if (style == "choice") box.SelectedIndex = (int)Math.Round((double)value);
            box.SelectionChanged += (_, _) =>
            {
                int i = box.SelectedIndex;
                if (i >= 0) apply(style == "choice" ? JsonValue.Create(i)! : options[i]![0]!.DeepClone());
            };
            items.Children.Add(box);
        }
        else Range(label, (double)field["min"]!, (double)field["max"]!, (double)value,
            style is "integer" or "degrees" or "signedPercent" ? 1 : .01, number => apply(number));
    }

    void Range(string label, double min, double max, double value, double step, Action<double> apply)
    {
        var slider = new Slider { Minimum = min, Maximum = max, StepFrequency = step, Value = value, Header = $"{label}  {value:0.##}" };
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
        bool dragging = false;
        slider.AddHandler(UIElement.PointerPressedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => dragging = true), true);
        slider.AddHandler(UIElement.PointerCaptureLostEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => dragging = false), true);
        slider.AddHandler(UIElement.PointerReleasedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => dragging = false), true);
        timer.Tick += (_, _) =>
        {
            if (dragging && slider.IsLoaded) return;
            timer.Stop();
            if (slider.IsLoaded) apply(slider.Value);
        };
        slider.ValueChanged += (_, e) =>
        {
            slider.Header = $"{label}  {e.NewValue:0.##}";
            timer.Stop();
            timer.Start();
        };
        items.Children.Add(slider);
    }
}
