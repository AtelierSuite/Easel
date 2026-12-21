using System.Text.Json.Nodes;
using Easel.Editor;
using Easel.Engine;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace Easel;

public sealed partial class MainWindow : Window
{
    static readonly int[] ZoomPercents = [25, 50, 75, 100, 150, 200, 400, 800];

    readonly EngineClient engine;
    readonly CanvasView canvas = new();
    readonly Inspector inspector;
    bool closeConfirmed;

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetDpiForWindow(IntPtr window);

    IntPtr Handle => WinRT.Interop.WindowNative.GetWindowHandle(this);

    public MainWindow(string? openPath)
    {
        InitializeComponent();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragRegion);
        AppWindow.TitleBar.PreferredHeightOption = Microsoft.UI.Windowing.TitleBarHeightOption.Tall;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "Easel.ico"));
        var scale = GetDpiForWindow(Handle) / 96.0;
        AppWindow.Resize(new Windows.Graphics.SizeInt32((int)(1280 * scale), (int)(820 * scale)));

        engine = new EngineClient(DispatcherQueue);
        CanvasHost.Child = canvas;
        inspector = new Inspector(this);
        InspectorHost.Child = inspector;
        canvas.SetDark(Root.ActualTheme == ElementTheme.Dark);
        Root.ActualThemeChanged += (_, _) => canvas.SetDark(Root.ActualTheme == ElementTheme.Dark);

        TitleBarArea.SizeChanged += (_, _) => PlaceTitle();
        TitleStack.SizeChanged += (_, _) => PlaceTitle();
        FinishObject.Content = Loc.T("Common.Done");
        DiscardObject.Content = Loc.T("Common.Cancel");
        FinishObject.Click += async (_, _) => await FinishContents(true);
        DiscardObject.Click += async (_, _) => await CancelContents();
        BuildMenus();
        BuildToolbar();
        BuildTools();
        canvas.ZoomChanged += ShowZoom;
        canvas.ViewChanged += RefreshTiles;
        canvas.ContextRequestedAt += ShowCanvasMenu;
        Root.PreviewKeyDown += OnLayerShortcut;
        Root.KeyDown += OnKeyDown;
        Root.KeyUp += (_, e) =>
        {
            if (e.Key == VirtualKey.Space) canvas.SpaceHeld = false;
        };
        AppWindow.Closing += (sender, e) =>
        {
            if (writing) { e.Cancel = true; return; }
            if (closeConfirmed || (!dirty && parents.Count == 0 && !switchingDocument)) return;
            e.Cancel = true;
            if (!switchingDocument) _ = ConfirmClose();
        };
        Closed += (_, _) => ClearRecovery();
        ShowTitle();
        ShowUndo();
        Root.Loaded += StartWhenReady;
        void StartWhenReady(object sender, RoutedEventArgs args)
        {
            Root.Loaded -= StartWhenReady;
            DispatcherQueue.TryEnqueue(() => _ = Start(openPath));
        }
    }

    async Task Start(string? openPath)
    {
        var strings = new JsonObject();
        foreach (var (key, value) in Loc.Table) strings[key] = value;
        await engine.Call("strings", new JsonObject { ["table"] = strings });
        EnableRecovery();
        if (openPath != null && (File.Exists(openPath) || Directory.Exists(openPath))) await Open(openPath);
        else if (!await Recover()) await Load(() => engine.Call("sample"), "Easel", null);
    }

    // MARK: - Menus

    static MenuFlyoutItem Item(string label, Action action, string? shortcut = null, VirtualKeyModifiers modifiers = VirtualKeyModifiers.None, VirtualKey key = VirtualKey.None)
    {
        var item = new MenuFlyoutItem { Text = label };
        if (key != VirtualKey.None)
        {
            item.KeyboardAccelerators.Add(new KeyboardAccelerator { Key = key, Modifiers = modifiers });
            if (shortcut != null) item.KeyboardAcceleratorTextOverride = shortcut;
        }
        else if (shortcut != null)
        {
            item.KeyboardAcceleratorTextOverride = shortcut;
        }
        item.Click += (_, _) => action();
        return item;
    }

    MenuFlyoutItem Command(string key, string command, string? shortcut = null, VirtualKeyModifiers modifiers = VirtualKeyModifiers.None, VirtualKey accelerator = VirtualKey.None) =>
        Item(Loc.T(key), () => Run(command), shortcut, modifiers, accelerator);

    readonly Dictionary<string, MenuFlyoutItem> layerCommands = new();

    MenuFlyoutItem LayerCommand(string key, string command) =>
        layerCommands[command] = Command(key, command);

    readonly List<MenuFlyoutItem> documentItems = new(), selectionItems = new();
    MenuFlyoutSubItem precisionMenu = null!;
    MenuFlyoutItem undoItem = null!, redoItem = null!;

    MenuFlyoutItem NeedsSelection(MenuFlyoutItem item)
    {
        selectionItems.Add(item);
        return item;
    }

    void BuildMenus()
    {
        static MenuFlyoutSeparator Line() => new();
        MenuFlyoutSubItem Sub(string title, params MenuFlyoutItemBase[] items)
        {
            var sub = new MenuFlyoutSubItem { Text = title };
            foreach (var item in items) sub.Items.Add(item);
            return sub;
        }
        MenuBarItem Bar(string key, params MenuFlyoutItemBase[] items)
        {
            var bar = new MenuBarItem { Title = Loc.T(key) };
            foreach (var item in items) bar.Items.Add(item);
            return bar;
        }
        const VirtualKeyModifiers Ctrl = VirtualKeyModifiers.Control, Shift = VirtualKeyModifiers.Shift, Alt = VirtualKeyModifiers.Menu;

        var file = Bar("Menu.File",
            Command("Launch.NewImage", "new", "Ctrl+N", Ctrl, VirtualKey.N), Command("Menu.Open", "open", "Ctrl+O", Ctrl, VirtualKey.O),
            RecentMenu(), Item(Loc.T("Web.Menu.OpenPackage"), () => _ = OpenPackage()), Item(Loc.T("Web.Menu.OpenSample"), () => Run("sample")), Line(),
            Command("Menu.Save", "save", "Ctrl+S", Ctrl, VirtualKey.S), Command("Windows.Menu.SaveAs", "saveAs", "Ctrl+Shift+S", Ctrl | Shift, VirtualKey.S),
            Command("Menu.RevertToSaved", "revert"), Line(),
            Command("Menu.ImportImage", "import", "Ctrl+Alt+I", Ctrl | Alt, VirtualKey.I),
            Sub(Loc.T("Menu.Export"), ExportItems().ToArray()), Line(),
            Command("Windows.Menu.Exit", "exit", "Alt+F4"));

        undoItem = Command("Toolbar.Undo", "undo", "Ctrl+Z", Ctrl, VirtualKey.Z);
        redoItem = Command("Toolbar.Redo", "redo", "Ctrl+Y", Ctrl, VirtualKey.Y);
        var edit = Bar("Menu.Edit",
            undoItem, redoItem, Line(),
            Command("Edit.Cut", "cut", "Ctrl+X", Ctrl, VirtualKey.X), Command("Edit.Copy", "copy", "Ctrl+C", Ctrl, VirtualKey.C),
            Command("Edit.Paste", "paste", "Ctrl+V", Ctrl, VirtualKey.V), NeedsSelection(Command("Select.Clear", "clear", "Del", VirtualKeyModifiers.None, VirtualKey.Delete)), Line(),
            Command("Select.All", "selectAll", "Ctrl+A", Ctrl, VirtualKey.A));

        var image = Bar("Menu.Image",
            Command("Generate.Expand", "generateExpand"),
            LayerCommand("Canvas.SuperResolution", "enlarge"),
            Command("Windows.ImageSize", "imageSize"), Item(Loc.T("Panel.ImageSize.Title"), () => _ = ImageSize(true)),
            Item(Loc.T("Windows.Histogram"), () => _ = Histogram()), Line(),
            Command("Canvas.RotateLeft", "rotateLeft"), Command("Canvas.RotateRight", "rotateRight"),
            Command("Canvas.FlipHorizontal", "flipHorizontal"), Command("Canvas.FlipVertical", "flipVertical"), Line(),
            Command("Layers.Flatten", "flatten"));

        precisionMenu = Sub(Loc.T("Adjust.Exposure"));
        var raw = Sub("RAW");
        foreach (var (command, label) in new[] { ("rawDarker", "−0.5 EV"), ("rawBrighter", "+0.5 EV"),
            ("rawCooler", "−500 K"), ("rawWarmer", "+500 K"), ("rawReset", Loc.T("Adjust.Reset")) })
        {
            layerCommands[command] = Item(label, () => Run(command));
            raw.Items.Add(layerCommands[command]);
        }
        var adjustment = Sub(Loc.T("Layers.NewAdjustment"));
        adjustmentMenu = adjustment;
        var layer = Bar("Menu.Layer",
            Command("Layers.NewLayer", "newLayer", "Ctrl+Shift+N", Ctrl | Shift, VirtualKey.N), adjustment,
            Command("Layers.Duplicate", "duplicate", "Ctrl+J", Ctrl, VirtualKey.J), LayerCommand("Layers.Delete", "deleteLayer"), Line(),
            Command("Layers.MergeDown", "mergeDown", "Ctrl+E", Ctrl, VirtualKey.E), Command("Groups.Group", "group", "Ctrl+G", Ctrl, VirtualKey.G),
            LayerCommand("Action.Record", "recordAction"), LayerCommand("Action.Stop", "stopAction"),
            LayerCommand("Action.Files", "actionFiles"),
            LayerCommand("Action.Cancel", "cancelAction"), LayerCommand("Action.Play", "playAction"), LayerCommand("Action.Batch", "batchAction"), Line(),
            raw, precisionMenu, LayerCommand("Filters.AutoNoise", "autoNoise"), LayerCommand("Filters.SaveAction", "saveFilters"),
            LayerCommand("Filters.Replay", "replayFilters"), LayerCommand("Filters.Batch", "batchFilters"), Line(),
            LayerCommand("Trace.Title", "trace"), LayerCommand("Mask.RemoveBackground", "removeBackground"), Line(),
            LayerCommand("Windows.Relink", "relink"), LayerCommand("Layers.Rasterize", "rasterize"), Line(),
            LayerCommand("Mask.Add", "addMask"), LayerCommand("Mask.Apply", "applyMask"), LayerCommand("Mask.Invert", "invertMask"), LayerCommand("Mask.Delete", "deleteMask"), Line(),
            Command("Layers.MoveUp", "moveUp", "Ctrl+]"), Command("Layers.MoveDown", "moveDown", "Ctrl+["),
            Command("Layers.SelectAbove", "selectAbove", "Alt+]"), Command("Layers.SelectBelow", "selectBelow", "Alt+["), Line(),
            Command("Layers.Hide", "toggleVisible", "Ctrl+,"), Command("Layers.Lock", "toggleLock", "Ctrl+/"));

        var select = Bar("Menu.Select",
            Command("Select.All", "selectAll"), Command("Select.Subject", "subject"), NeedsSelection(Command("Select.Deselect", "deselect", "Ctrl+D", Ctrl, VirtualKey.D)),
            NeedsSelection(Command("Select.Invert", "invertSelection", "Ctrl+Shift+I", Ctrl | Shift, VirtualKey.I)), Line(),
            NeedsSelection(Command("Select.CopyToLayer", "copyToLayer")), NeedsSelection(Command("Select.CutToLayer", "cutToLayer")),
            NeedsSelection(Command("Generate.Fill", "generateFill")),
            NeedsSelection(Command("Select.Fill", "fillSelection")), NeedsSelection(Command("Select.FillFromSurroundings", "fillFromSurroundings")),
            NeedsSelection(Command("Pattern.Define", "definePattern")), Line(),
            NeedsSelection(Command("Select.CropToSelection", "cropToSelection")));

        var zoomItems = new List<MenuFlyoutItemBase>
        {
            Command("Menu.ZoomIn", "zoomIn", "Ctrl++"), Command("Menu.ZoomOut", "zoomOut", "Ctrl+-"),
            Command("Canvas.FitToScreen", "zoomFit", "Ctrl+0", Ctrl, VirtualKey.Number0), Command("Canvas.ActualSize", "zoomActual", "Ctrl+1", Ctrl, VirtualKey.Number1),
        };
        var view = Bar("Menu.View", zoomItems.ToArray());
        var rulers = new ToggleMenuFlyoutItem { Text = Loc.T("Canvas.ShowRulers") };
        rulers.Click += (_, _) =>
        {
            canvas.Rulers = rulers.IsChecked;
            ToolPalette.Margin = new Thickness(canvas.Rulers ? 44 : 12, 12, 12, 12);
            canvas.RefreshView();
        };
        view.Items.Add(rulers);
        var snap = new ToggleMenuFlyoutItem { Text = Loc.T("Options.Snap") };
        snap.Click += (_, _) => canvas.Snap = snap.IsChecked;
        view.Items.Add(snap);
        view.Items.Add(Item(Loc.T("Web.Guide.Vertical"), () => _ = AddGuide(true)));
        view.Items.Add(Item(Loc.T("Web.Guide.Horizontal"), () => _ = AddGuide(false)));
        view.Items.Add(Item(Loc.T("Canvas.ClearGuides"), () => LayerAction("clearGuides")));
        view.Items.Add(Line());
        var panels = new[] { ("layers", "Panel.Layers.Title"), ("adjustments", "Panel.Adjustments.Title"), ("filters", "Panel.Filters.Title"),
            ("effects", "Panel.Effects.Title"), ("text", "Panel.Text.Title"), ("history", "Panel.History.Title"), ("comps", "Panel.Comps.Title"),
            ("artboards", "Panel.Artboards.Title") };
        for (var i = 0; i < panels.Length; i++)
        {
            var (id, key) = panels[i];
            view.Items.Add(Item(Loc.T(key), () => ShowPanel(id), $"Ctrl+Alt+{i + 1}", Ctrl | Alt, VirtualKey.Number1 + i));
        }
        view.Items.Add(Line());
        view.Items.Add(Command("Menu.ShowTools", "toggleTools", "Ctrl+Alt+T", Ctrl | Alt, VirtualKey.T));
        view.Items.Add(Command("Toolbar.Inspector", "toggleInspector"));

        var tools = Bar("Menu.Tools");
        for (var g = 0; g < ToolGroups.Length; g++)
        {
            if (g > 0) tools.Items.Add(Line());
            foreach (var tool in ToolGroups[g])
            {
                var item = Item(Loc.T(ToolLabel(tool)), () => PickTool(tool), ToolShortcut(tool).ToString().ToUpperInvariant());
                item.Icon = ToolIcon(tool);
                tools.Items.Add(item);
            }
        }
        tools.Items.Add(Line());
        tools.Items.Add(Item(Loc.T("Menu.SmallerBrush"), () => ResizeBrush(-1), "["));
        tools.Items.Add(Item(Loc.T("Menu.LargerBrush"), () => ResizeBrush(1), "]"));

        var help = Bar("Menu.Help", Command("Toolbar.SourceCode", "source"), Command("Menu.About %@", "about"));
        ((MenuFlyoutItem)help.Items[1]).Text = Loc.T("Menu.About %@", "Easel");

        foreach (var bar in new[] { file, edit, image, layer, select, view, tools, help }) Menu.Items.Add(bar);
    }

    MenuFlyoutSubItem adjustmentMenu = null!;

    IEnumerable<MenuFlyoutItemBase> ExportItems()
    {
        yield return Item(Loc.T("ExportPreset.Menu") + "…", () => _ = ExportPresets());
        foreach (var (key, format) in ExportFormats) yield return Item(Loc.T(key) + "…", () => _ = Export(format));
    }

    static readonly (string Key, string Format)[] ExportFormats =
        [("Export.Assets", "assets"), ("Export.PNG", "png"), ("Export.JPEG", "jpeg"), ("Export.PSD", "psd"), ("PSB", "psb"), ("Pixelmator Pro", "pxd"), ("Export.PDF", "pdf"), ("Export.SVG", "svg"), ("Export.Easel", "easel")];

    void BuildToolbar()
    {
        ToolTipService.SetToolTip(UndoButton, Loc.T("Toolbar.Undo"));
        ToolTipService.SetToolTip(RedoButton, Loc.T("Toolbar.Redo"));
        ToolTipService.SetToolTip(ZoomButton, Loc.T("Menu.ZoomGroup"));
        ToolTipService.SetToolTip(ExportButton, Loc.T("Menu.Export"));
        ToolTipService.SetToolTip(ShareButton, Loc.T("Toolbar.Share"));
        ToolTipService.SetToolTip(FormatButton, Loc.T("Inspector.Format"));
        ToolTipService.SetToolTip(DocumentButton, Loc.T("Inspector.Document"));
        ZoomMenu.Items.Add(Command("Menu.ZoomIn", "zoomIn"));
        ZoomMenu.Items.Add(Command("Menu.ZoomOut", "zoomOut"));
        ZoomMenu.Items.Add(new MenuFlyoutSeparator());
        ZoomMenu.Items.Add(Command("Canvas.FitToScreen", "zoomFit"));
        ZoomMenu.Items.Add(new MenuFlyoutSeparator());
        foreach (var percent in ZoomPercents) ZoomMenu.Items.Add(Item($"{percent}%", () => canvas.SetZoom(percent / 100.0 / Scale, null)));
        foreach (var item in ExportItems()) ExportMenu.Items.Add(item);
    }

    /// Device pixels per view unit: a 100% zoom shows one picture pixel on one screen pixel, as on the Mac.
    double Scale => Root.XamlRoot?.RasterizationScale ?? 1;

    void ShowZoom() => ZoomText.Text = $"{Math.Round(canvas.Zoom * Scale * 100)}%";

    void OnInspectorPage(object sender, RoutedEventArgs e)
    {
        var page = (string)((FrameworkElement)sender).Tag == "document" ? Inspector.Page.Document : Inspector.Page.Format;
        var hidden = InspectorColumn.Width.Value == 0;
        if (!hidden && inspector.Current == page) SetInspectorShown(false);
        else
        {
            SetInspectorShown(true);
            inspector.ShowPage(page);
        }
        ShowInspectorButtons();
    }

    internal void ShowPanel(string id)
    {
        SetInspectorShown(true);
        inspector.ShowPanel(id);
        ShowInspectorButtons();
    }

    void SetInspectorShown(bool shown)
    {
        InspectorColumn.Width = new GridLength(shown ? 300 : 0);
        InspectorHost.Visibility = shown ? Visibility.Visible : Visibility.Collapsed;
    }

    void ShowInspectorButtons()
    {
        var shown = InspectorHost.Visibility == Visibility.Visible;
        FormatButton.IsChecked = shown && inspector.Current == Inspector.Page.Format;
        DocumentButton.IsChecked = shown && inspector.Current == Inspector.Page.Document;
    }

    void OnCommand(object sender, RoutedEventArgs e) => Run((string)((FrameworkElement)sender).Tag);

    void ShowCanvasMenu(Windows.Foundation.Point at)
    {
        if (doc == null) return;
        var menu = new MenuFlyout();
        void Add(string key, string command, bool needsSelection = false)
        {
            var item = Command(key, command);
            item.IsEnabled = !needsSelection || HasSelection;
            menu.Items.Add(item);
        }
        Add("Edit.Cut", "cut", true);
        Add("Edit.Copy", "copy");
        Add("Edit.Paste", "paste");
        menu.Items.Add(new MenuFlyoutSeparator());
        Add("Select.All", "selectAll");
        Add("Select.Deselect", "deselect", true);
        Add("Select.Invert", "invertSelection", true);
        Add("Select.CopyToLayer", "copyToLayer", true);
        Add("Select.Fill", "fillSelection", true);
        Add("Select.CropToSelection", "cropToSelection", true);
        menu.Items.Add(new MenuFlyoutSeparator());
        Add("Layers.NewLayer", "newLayer");
        Add("Layers.Duplicate", "duplicate");
        Add("Layers.MergeDown", "mergeDown");
        menu.Items.Add(new MenuFlyoutSeparator());
        Add("Canvas.FitToScreen", "zoomFit");
        Add("Canvas.ActualSize", "zoomActual");
        menu.ShowAt(canvas, at);
    }

    void OnLayerShortcut(object sender, KeyRoutedEventArgs e)
    {
        if (FocusManager.GetFocusedElement(Root.XamlRoot) is TextBox or NumberBox or ComboBox) return;
        bool Down(VirtualKey key) => Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key)
            .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (Down(VirtualKey.Shift)) return;
        var command = (Down(VirtualKey.Control), Down(VirtualKey.Menu), (int)e.Key) switch
        {
            (true, false, 187) => "zoomIn", (true, false, 189) => "zoomOut",
            (true, false, 221) => "moveUp", (true, false, 219) => "moveDown",
            (false, true, 221) => "selectAbove", (false, true, 219) => "selectBelow",
            (true, false, 188) => "toggleVisible", (true, false, 191) => "toggleLock",
            _ => null,
        };
        if (command == null) return;
        e.Handled = true;
        Run(command);
    }

    void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (FocusManager.GetFocusedElement(Root.XamlRoot) is TextBox or NumberBox or ComboBox) return;
        var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (ctrl || Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down)) return;
        if (tool == "crop" && e.Key is VirtualKey.Escape or VirtualKey.Enter)
        {
            if (e.Key == VirtualKey.Enter) ApplyCrop();
            else ResetCrop();
            e.Handled = true;
            return;
        }
        if (e.Key == VirtualKey.Escape && tool is "pen" or "nodes" or "transform")
        {
            RefreshHandles();
            e.Handled = true;
            return;
        }
        if (e.Key == VirtualKey.Enter && (tool == "pen" || pendingDistortion))
        {
            if (tool == "pen") FinishPath(false);
            else ApplyDistortion();
            e.Handled = true;
            return;
        }
        if (e.Key == VirtualKey.Space)
        {
            canvas.SpaceHeld = true;
            return;
        }
        if (e.Key == (VirtualKey)219) { ResizeBrush(-1); e.Handled = true; return; }
        if (e.Key == (VirtualKey)221) { ResizeBrush(1); e.Handled = true; return; }
        if (e.Key is >= VirtualKey.A and <= VirtualKey.Z)
        {
            var letter = (char)('a' + (e.Key - VirtualKey.A));
            var tool = ToolGroups.SelectMany(g => g).FirstOrDefault(t => ToolShortcut(t) == letter);
            if (tool != null)
            {
                PickTool(tool);
                e.Handled = true;
            }
        }
    }

    // MARK: - Title

    void ShowTitle()
    {
        TitleText.Text = (dirty ? "• " : "") + (documentName.Length > 0 ? documentName : "Easel");
        SubtitleText.Text = Info is { } info ? Loc.T("Window.Subtitle %lld %lld", (int)info.GetProperty("width").GetDouble(), (int)info.GetProperty("height").GetDouble()) : "";
        Title = documentName.Length > 0 ? $"{documentName} - Easel" : "Easel";
    }

    void PlaceTitle()
    {
        var centred = (TitleBarArea.ActualWidth - TitleStack.ActualWidth) / 2;
        var menusEnd = Menu.TransformToVisual(TitleBarArea).TransformPoint(new Windows.Foundation.Point(Menu.ActualWidth, 0)).X;
        var fits = centred >= menusEnd + 12 && centred + TitleStack.ActualWidth <= TitleBarArea.ActualWidth - 152;
        Grid.SetColumn(TitleStack, fits ? 0 : 2);
        Grid.SetColumnSpan(TitleStack, fits ? 4 : 1);
    }

    void ShowUndo()
    {
        var canUndo = Info is { } info && info.TryGetProperty("canUndo", out var u) && u.GetBoolean();
        var canRedo = Info is { } info2 && info2.TryGetProperty("canRedo", out var r) && r.GetBoolean();
        UndoButton.IsEnabled = undoItem.IsEnabled = canUndo;
        RedoButton.IsEnabled = redoItem.IsEnabled = canRedo;
        var row = SelectedRow;
        layerCommands["enlarge"].IsEnabled = Info is { } canvasInfo && canvasInfo.TryGetProperty("canEnlarge", out var canEnlarge) && canEnlarge.GetBoolean();
        layerCommands["relink"].IsEnabled = CurrentLayer is { ValueKind: System.Text.Json.JsonValueKind.Object } selected &&
            selected.TryGetProperty("missingLink", out var link) && link.ValueKind == System.Text.Json.JsonValueKind.String;
        layerCommands["deleteLayer"].IsEnabled = CanDelete(row);
        layerCommands["trace"].IsEnabled = row is { IsGroup: false, GroupLocked: false, Type: not "adjustment" };
        bool recording = Info is { } actionInfo && actionInfo.TryGetProperty("recordingAction", out var active) && active.GetBoolean();
        bool playable = Info is { } playbackInfo && playbackInfo.TryGetProperty("actionSteps", out var steps) && steps.GetInt32() > 0;
        layerCommands["recordAction"].IsEnabled = !recording && layerCommands["trace"].IsEnabled;
        layerCommands["stopAction"].IsEnabled = layerCommands["cancelAction"].IsEnabled = recording;
        layerCommands["actionFiles"].IsEnabled = !recording && playable && Info is { } fileInfo
            && fileInfo.TryGetProperty("actionEditsLayers", out var editsLayers) && editsLayers.GetBoolean();
        layerCommands["playAction"].IsEnabled = layerCommands["batchAction"].IsEnabled = !recording && playable && layerCommands["trace"].IsEnabled;
        precisionMenu.Items.Clear();
        precisionMenu.Visibility = Visibility.Collapsed;
        if (row is { IsGroup: false } && CurrentLayer is { } pixel &&
            pixel.TryGetProperty("precision", out var format) && format.GetString() is { Length: > 0 } title)
        {
            precisionMenu.Text = $"{title} · {pixel.GetProperty("exposure").GetDouble():+0.0;-0.0;0} EV";
            precisionMenu.Visibility = Visibility.Visible;
            precisionMenu.IsEnabled = !row.GroupLocked && !row.Locked;
            void AddSteps(MenuFlyoutSubItem target, int? channel)
            {
                foreach (double delta in new[] { -0.5, 0.5 })
                {
                    var label = (delta < 0 ? "−0.5" : "+0.5") + (channel == null ? " EV" : "");
                    target.Items.Add(Item(label, () => LayerAction("precisionAdjust",
                        new JsonObject { ["delta"] = delta, ["channel"] = channel })));
                }
            }
            AddSteps(precisionMenu, null);
            int index = 0;
            foreach (var component in pixel.GetProperty("components").EnumerateArray())
            {
                var gain = pixel.GetProperty("gains")[index].GetDouble();
                var part = new MenuFlyoutSubItem { Text = $"{component.GetString()} {gain:+0.0;-0.0;0}" };
                AddSteps(part, index++);
                precisionMenu.Items.Add(part);
            }
            precisionMenu.Items.Add(Item(Loc.T("Adjust.Reset"), () => LayerAction("precisionReset")));
        }
        var hasRaw = row is { GroupLocked: false, Locked: false } && CurrentLayer is { } rawLayer &&
            rawLayer.TryGetProperty("raw", out var rawFlag) && rawFlag.GetBoolean();
        foreach (var command in new[] { "rawBrighter", "rawDarker", "rawCooler", "rawWarmer", "rawReset" })
            layerCommands[command].IsEnabled = hasRaw;
        layerCommands["autoNoise"].IsEnabled = layerCommands["trace"].IsEnabled;
        layerCommands["saveFilters"].IsEnabled = layerCommands["batchFilters"].IsEnabled = row?.Filters > 0;
        layerCommands["replayFilters"].IsEnabled = layerCommands["trace"].IsEnabled && Info is { } filterInfo && filterInfo.GetProperty("hasSavedFilters").GetBoolean();
        layerCommands["removeBackground"].IsEnabled = layerCommands["trace"].IsEnabled && row?.Masked == false;
        layerCommands["rasterize"].IsEnabled = row is { Type: "text" or "vector" or "smart", GroupLocked: false };
        layerCommands["addMask"].IsEnabled = row is { IsGroup: false, GroupLocked: false, Masked: false };
        layerCommands["invertMask"].IsEnabled = row is { IsGroup: false, GroupLocked: false, Masked: true };
        layerCommands["applyMask"].IsEnabled = layerCommands["deleteMask"].IsEnabled =
            layerCommands["invertMask"].IsEnabled && row?.Type != "adjustment";
        foreach (var item in selectionItems) item.IsEnabled = HasSelection;
        ExportButton.IsEnabled = ShareButton.IsEnabled = doc != null;
    }
}
