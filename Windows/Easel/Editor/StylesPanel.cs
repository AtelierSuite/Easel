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
            int index = 0;
            foreach (var item in data[effects ? "effects" : "filters"]!.AsArray().OfType<JsonObject>())
            {
                int position = index++;
                void Apply(JsonObject change)
                {
                    change[showEffects ? "effectIndex" : "filterIndex"] = position;
                    Change(change);
                }
                var enabled = new CheckBox { Content = item["label"]!.ToString(), IsChecked = (bool)item["enabled"]! };
                enabled.Click += (_, _) => Apply(new JsonObject { ["enabled"] = enabled.IsChecked == true });
                items.Children.Add(enabled);
                if (item["opacity"] != null)
                    Range(Loc.T("Layers.Opacity"), 0, 1, (double)item["opacity"]!, .01, value => Apply(new JsonObject { ["value"] = value }));
                if (item["amount"] is JsonObject amount)
                    Range(Loc.T("LayerFilters.Amount"), (double)amount["min"]!, (double)amount["max"]!, (double)amount["value"]!, .01,
                        value => Apply(new JsonObject { ["value"] = value }));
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
                var remove = new Button { Content = Loc.T(showEffects ? "LayerEffects.Remove" : "LayerFilters.Remove") };
                remove.Click += (_, _) => Apply(new JsonObject { ["remove"] = true });
                items.Children.Add(remove);
            }
        }
        catch (Exception error)
        {
            if (version != generation) return;
            items.Children.Clear();
            items.Children.Add(new TextBlock { Text = error.Message, TextWrapping = TextWrapping.Wrap });
        }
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
