using System.Text.Json;
using System.Text.Json.Nodes;
using Easel.Editor;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;

namespace Easel;

public sealed partial class MainWindow
{
    internal static Button ActionButton(string label, Action action)
    {
        var button = new Button { Content = label, HorizontalAlignment = HorizontalAlignment.Stretch };
        button.Click += (_, _) => action();
        return button;
    }

    internal static StackPanel LineOf(params UIElement[] controls)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var control in controls) row.Children.Add(control);
        return row;
    }

    internal UIElement DocumentPanel(string page)
    {
        var list = new StackPanel { Margin = new Thickness(14), Spacing = 8 };
        var scroll = new ScrollViewer { Content = list };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(scroll, "Content-" + page);
        if (Info is not { } info) return scroll;
        if (page == "history")
        {
            var name = new TextBox { PlaceholderText = Loc.T("Windows.Checkpoint"), MaxLength = 100 };
            list.Children.Add(name);
            list.Children.Add(ActionButton(Loc.T("Menu.Save"), () =>
            {
                if (name.Text.Trim() is { Length: > 0 } value)
                    _ = Edit("checkpoint", new JsonObject { ["name"] = value });
            }));
            foreach (var item in info.GetProperty("checkpoints").EnumerateArray())
            {
                var key = item.GetString()!;
                void Apply(string action) => _ = Edit("checkpoint", new JsonObject { ["name"] = key, ["action"] = action }, true);
                var restore = ActionButton(key, () => Apply("restore"));
                restore.Width = 205;
                list.Children.Add(LineOf(restore, ActionButton("×", () => Apply("remove"))));
            }
            var current = info.GetProperty("historyIndex").GetInt32();
            var labels = info.GetProperty("historyLabels");
            for (int i = labels.GetArrayLength() - 1; i >= 0; i--)
            {
                int index = i;
                var button = ActionButton($"{i + 1}   {Loc.T(labels[i].GetString()!)}",
                    () => _ = Edit("history", new JsonObject { ["index"] = index }, true));
                if (i == current) button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
                list.Children.Add(button);
            }
            return scroll;
        }
        bool comps = page == "comps";
        var prefix = comps ? "Comps." : "Artboards.";
        var add = ActionButton(Loc.T(prefix + "Add"), () => LayerAction(comps ? "capture" : "board"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(add, "Add-" + page);
        list.Children.Add(add);
        list.Children.Add(new TextBlock { Text = Loc.T(comps ? "Comps.Footer" : "Windows.BoardHint"), TextWrapping = TextWrapping.Wrap, Opacity = 0.75 });
        foreach (var item in info.GetProperty(comps ? "comps" : "boards").EnumerateArray())
        {
            var id = item.GetProperty("id").GetString()!;
            var name = item.GetProperty("name").GetString()!;
            void Apply(string action) => LayerAction(action, new JsonObject { ["id"] = id });
            list.Children.Add(new TextBlock { Text = name, TextWrapping = TextWrapping.Wrap });
            if (comps) list.Children.Add(LineOf(ActionButton(Loc.T("Select.Apply"), () => Apply("applyComp")),
                ActionButton(Loc.T("Comps.Update"), () => Apply("updateComp"))));
            else list.Children.Add(ActionButton(Loc.T("Export.PNG") + "…", () => _ = ExportBoard(id, name)));
            list.Children.Add(LineOf(ActionButton(Loc.T("Layers.Rename"), async () =>
            {
                var box = new TextBox { Text = name, MaxLength = 120 };
                if (await Confirm(Loc.T("Layers.Rename"), box, Loc.T("Common.OK")) && box.Text.Trim().Length > 0)
                    LayerAction("manage", new JsonObject { ["id"] = id, ["name"] = box.Text.Trim() });
            }), ActionButton(Loc.T("ExportPreset.Delete"), () => Apply("manage"))));
        }
        return scroll;
    }

    async Task ExportBoard(string id, string name)
    {
        try
        {
            var picker = Initialize(new FileSavePicker { SuggestedFileName = string.Join("_", name.Split(Path.GetInvalidFileNameChars())) });
            picker.FileTypeChoices.Add(Loc.T("Export.PNG"), [".png"]);
            if (await picker.PickSaveFileAsync() is not { } file) return;
            var stamp = DocumentStore.Stamp(file.Path);
            var result = await engine.Call("board", new JsonObject { ["doc"] = doc, ["id"] = id });
            await Task.Run(() => DocumentStore.Write(file.Path, result.Payload ?? [], false, stamp));
        }
        catch (Exception error) { await Alert(error.Message); }
    }

    string? filterTarget;
    JsonElement? CurrentLayer => Info?.GetProperty("rows").EnumerateArray().FirstOrDefault(row => row.GetProperty("id").GetString() == Selected);
    bool EditingFilters => filterTarget != null && filterTarget == Selected;

    internal void FilterControls(StackPanel items, JsonObject data)
    {
        if (CurrentLayer is not { ValueKind: JsonValueKind.Object } row) return;
        var looks = new ComboBox { PlaceholderText = Loc.T("Panel.Looks.Title"), HorizontalAlignment = HorizontalAlignment.Stretch };
        foreach (var look in data["looks"]!.AsArray().OfType<JsonObject>())
            looks.Items.Add(new ComboBoxItem { Content = look["label"]!.ToString(), Tag = look["id"]!.ToString() });
        looks.SelectionChanged += (_, _) =>
        {
            if (looks.SelectedItem is ComboBoxItem item) LayerAction("style", new JsonObject { ["look"] = true, ["kind"] = (string)item.Tag });
        };
        items.Children.Add(looks);
        if (!row.GetProperty("filterMask").GetBoolean())
        {
            items.Children.Add(ActionButton(Loc.T("FilterMask.Add"), () => LayerAction("addFilterMask")));
            return;
        }
        var enabled = row.GetProperty("filterMaskEnabled").GetBoolean();
        void Mask(string action) => _ = Edit("layers", new JsonObject { ["action"] = action, ["filterMask"] = true, ["enabled"] = !enabled }, true);
        items.Children.Add(ActionButton(Loc.T(EditingFilters ? "Common.Done" : "FilterMask.Paint"), () =>
        {
            filterTarget = EditingFilters ? null : Selected;
            maskTarget = null;
            if (EditingFilters) PickTool("brush");
            inspector.Refresh();
        }));
        items.Children.Add(ActionButton(Loc.T(enabled ? "FilterMask.Disable" : "FilterMask.Enable"), () => Mask("enableMask")));
        items.Children.Add(ActionButton(Loc.T("FilterMask.Delete"), () => Mask("deleteMask")));
    }

    internal void RunControls(StackPanel items, TextBox box, JsonObject text)
    {
        var initial = box.Text;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(box, "CharacterSource");
        var layer = Selected;
        var changes = new JsonObject();
        var loading = false;
        int start = 0, length = 0;
        void Apply(bool clear)
        {
            if (length == 0 || box.Text != initial || layer != Selected || (!clear && changes.Count == 0)) return;
            var args = clear ? new JsonObject { ["clear"] = true } : (JsonObject)changes.DeepClone();
            args["start"] = start;
            args["length"] = length;
            LayerAction("textRun", args);
        }
        var controls = new StackPanel { Spacing = 6, Visibility = Visibility.Collapsed };
        var selection = new TextBlock { TextTrimming = TextTrimming.CharacterEllipsis, FontSize = 18 };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(selection, "CharacterSelection");
        controls.Children.Add(selection);
        var font = new TextBox { Header = Loc.T("Text.Font"), PlaceholderText = text["fontName"]?.ToString() ?? Loc.T("Text.Font.System") };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(font, "CharacterFont");
        // Text boxes report a change only later, after `loading` is over.
        var shownFont = "";
        font.TextChanged += (_, _) =>
        {
            if (font.Text != shownFont) changes["fontName"] = font.Text;
            else changes.Remove("fontName");
        };
        controls.Children.Add(font);
        CheckBox Toggle(string key, string label)
        {
            var check = new CheckBox { Content = Loc.T(label) };
            check.Click += (_, _) => changes[key] = check.IsChecked == true;
            controls.Children.Add(check);
            return check;
        }
        var bold = Toggle("bold", "Text.Bold");
        var italic = Toggle("italic", "Text.Italic");
        var underline = Toggle("underline", "Text.Underline");
        var useColor = new CheckBox { Content = Loc.T("Options.Color") };
        useColor.Click += (_, _) =>
        {
            if (useColor.IsChecked == true) changes["color"] = ColorArray(color);
            else changes.Remove("color");
        };
        controls.Children.Add(useColor);
        NumberBox Number(string key, string label, double min, double max, double scale, string unit)
        {
            var number = new NumberBox { Header = Loc.T(label) + " (" + unit + ")", Minimum = min, Maximum = max,
                SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(number, "Character-" + key);
            number.ValueChanged += (_, e) =>
            {
                if (loading) return;
                if (double.IsFinite(e.NewValue)) changes[key] = e.NewValue / scale;
                else changes.Remove(key);
            };
            controls.Children.Add(number);
            return number;
        }
        var size = Number("size", "Text.Size", 10, 800, 100, "%");
        var spacing = Number("kerning", "Text.Selection.Kerning", -300, 1000, 1000, "‰");
        var baseline = Number("baseline", "Text.Selection.Baseline", -100, 100, 100, "%");
        Button Script(string label, string key, string script)
        {
            var button = ActionButton(label, () =>
            {
                loading = true;
                changes["script"] = script;
                changes.Remove("baseline");
                changes.Remove("size");
                size.Value = script == "normal" ? 100 : 65;
                baseline.Value = script == "super" ? 36 : script == "sub" ? -20 : 0;
                loading = false;
            });
            ToolTipService.SetToolTip(button, Loc.T(key));
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(button, "Character-" + script);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, Loc.T(key));
            return button;
        }
        controls.Children.Add(LineOf(Script("x²", "Text.Super", "super"), Script("x₂", "Text.Sub", "sub"), Script("x", "Text.NormalPosition", "normal")));
        var apply = ActionButton(Loc.T("Select.Apply"), () => Apply(false));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(apply, "CharacterApply");
        controls.Children.Add(apply);
        controls.Children.Add(ActionButton(Loc.T("Text.Selection.Clear"), () => Apply(true)));
        box.SelectionChanged += (_, _) =>
        {
            controls.Visibility = box.SelectionLength > 0 && box.Text == initial ? Visibility.Visible : Visibility.Collapsed;
            if (controls.Visibility == Visibility.Collapsed) return;
            selection.Text = box.SelectedText;
            start = box.SelectionStart;
            length = box.SelectionLength;
            var run = text["runs"]?.AsArray().FirstOrDefault(r => r is not null && r["start"]!.GetValue<int>() <= start &&
                r["start"]!.GetValue<int>() + r["length"]!.GetValue<int>() > start);
            loading = true;
            changes.Clear();
            font.Text = shownFont = run?["fontName"]?.ToString() ?? "";
            bold.IsChecked = run?["bold"]?.GetValue<bool>() ?? text["bold"]?.GetValue<bool>() ?? false;
            italic.IsChecked = run?["italic"]?.GetValue<bool>() ?? text["italic"]?.GetValue<bool>() ?? false;
            underline.IsChecked = run?["underline"]?.GetValue<bool>() ?? false;
            useColor.IsChecked = false;
            size.Value = (run?["size"]?.GetValue<double>() ?? 1) * 100;
            spacing.Value = (run?["kerning"]?.GetValue<double>() ?? 0) * 1000;
            baseline.Value = (run?["baseline"]?.GetValue<double>() ?? 0) * 100;
            loading = false;
        };
        items.Children.Add(controls);
    }

    async Task Relink()
    {
        if (CurrentLayer is not { ValueKind: JsonValueKind.Object } row || !row.TryGetProperty("missingLink", out var link) || link.GetString() is not { } name) return;
        if (!await Confirm(Loc.T("LinkedFile.Missing %@", name), name, Loc.T("LinkedFile.Choose"))) return;
        var picker = Initialize(new FileOpenPicker());
        picker.FileTypeFilter.Add("*");
        if (await picker.PickSingleFileAsync() is not { } file) return;
        try { await Edit("layers", new JsonObject { ["action"] = "relink" }, true, await File.ReadAllBytesAsync(file.Path)); }
        catch (Exception error) { await Alert(error.Message); }
    }
}
