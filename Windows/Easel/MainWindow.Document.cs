using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json;
using System.Text.Json.Nodes;
using Easel.Editor;
using Easel.Engine;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics.Imaging;
using Windows.Storage;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;

namespace Easel;

public sealed partial class MainWindow
{
    int? doc;
    string documentName = "";
    string? documentPath;
    bool dirty, writing, recovered;
    string diskStamp = "";
    double quality = 92, exportScale = 100;
    string background = "transparent";
    readonly Dictionary<string, ImageSource> thumbnailCache = new();
    byte[]? shownPixels;
    int shownWidth, shownHeight;

    JsonElement? infoSnapshot;
    internal List<LayerRow> Rows { get; private set; } = new();
    public JsonElement? Info
    {
        get => infoSnapshot;
        private set
        {
            infoSnapshot = value;
            Rows = value is { } snapshot ? LayerRow.All(snapshot) : new();
        }
    }
    public string? Selected { get; private set; }
    public LayerRow? SelectedRow => Rows.FirstOrDefault(r => r.Id == Selected);
    string? maskTarget;
    public bool EditingMask => EditingFilters || SelectedRow is { Masked: true } row && (row.Type == "adjustment" || row.Id == maskTarget);
    public int LayerCount => Info?.GetProperty("layerCount").GetInt32() ?? 0;
    public bool CanDelete(LayerRow? row) => row != null && (row.IsGroup
        ? Info!.Value.GetProperty("groups").EnumerateArray().Any(g => g.GetProperty("id").GetString() == row.Id && g.GetProperty("layerCount").GetInt32() < LayerCount)
        : LayerCount > 1);

    public void TargetMask(string id, bool mask)
    {
        filterTarget = null;
        maskTarget = mask ? id : null;
        if (Selected != id) Select(id, mask);
        else inspector.Refresh();
    }

    public bool HasSelection => Info is { } info && info.TryGetProperty("selection", out var s) && s.ValueKind == JsonValueKind.String;

    static readonly string[] PictureTypes = [".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic", ".heif", ".avif", ".ico"];
    static readonly string[] DocumentTypes = [".psd", ".psb", ".pxd", ".easel"];

    void Run(string command)
    {
        if (switchingDocument || writing) return;
        switch (command)
        {
            case "new": _ = NewImage(); break;
            case "open": _ = OpenChosen(); break;
            case "sample": _ = ConfirmDiscard(() => Load(() => engine.Call("sample"), "Easel", null)); break;
            case "save": _ = Save(); break;
            case "saveAs": _ = SaveParentAs(); break;
            case "revert": if (documentPath != null) _ = Revert(documentPath); break;
            case "relink": _ = Relink(); break;
            case "import": _ = ImportImage(); break;
            case "exit": Close(); break;
            case "undo": case "redo": _ = Edit(command, new JsonObject(), all: true); break;
            case "cut": _ = CopyPicture(cut: true); break;
            case "copy": _ = CopyPicture(cut: false); break;
            case "paste": _ = Paste(); break;
            case "clear": _ = Edit("clear", new JsonObject()); break;
            case "actionFiles": _ = ActionFiles(); break;
            case "recordAction" or "stopAction" or "cancelAction" or "playAction" or "batchAction": LayerAction(command); break;
            case "rawBrighter" or "rawDarker" or "rawCooler" or "rawWarmer" or "rawReset": LayerAction(command); break;
            case "autoNoise" or "saveFilters" or "replayFilters" or "batchFilters": LayerAction(command); break;
            case "subject": _ = SelectArea(new JsonObject { ["shape"] = "subject", ["mode"] = selectionMode }); break;
            case "removeBackground": LayerAction("removeBackground"); break;
            case "trace": _ = TraceImage(); break;
            case "selectAll": _ = SelectArea(new JsonObject { ["shape"] = "all" }); break;
            case "deselect": _ = SelectArea(new JsonObject { ["shape"] = "none" }); break;
            case "invertSelection": _ = SelectArea(new JsonObject { ["shape"] = "invert" }); break;
            case "copyToLayer": _ = Edit("withSelection", new JsonObject { ["action"] = "copy" }, all: true); break;
            case "cutToLayer": _ = Edit("withSelection", new JsonObject { ["action"] = "cut" }, all: true); break;
            case "fillSelection": _ = Edit("withSelection", new JsonObject { ["action"] = "fill", ["color"] = ColorArray(color) }); break;
            case "generateFill": _ = Generate(false); break;
            case "generateExpand": _ = Generate(true); break;
            case "fillFromSurroundings": _ = Edit("withSelection", new JsonObject { ["action"] = "surroundings" }); break;
            case "definePattern": _ = Edit("withSelection", new JsonObject { ["action"] = "definePattern" }, all: true); break;
            case "cropToSelection": _ = Edit("withSelection", new JsonObject { ["action"] = "crop" }, all: true); break;
            case "enlarge": _ = Edit("enlarge", new JsonObject(), all: true); break;
            case "imageSize": _ = ImageSize(); break;
            case "rotateLeft": _ = Edit("turnCanvas", new JsonObject { ["clockwise"] = false }, all: true); break;
            case "rotateRight": _ = Edit("turnCanvas", new JsonObject { ["clockwise"] = true }, all: true); break;
            case "flipHorizontal": _ = Edit("turnCanvas", new JsonObject { ["horizontal"] = true }, all: true); break;
            case "flipVertical": _ = Edit("turnCanvas", new JsonObject { ["horizontal"] = false }, all: true); break;
            case "flatten": LayerAction("flatten"); break;
            case "newLayer": LayerAction("add"); break;
            case "duplicate": LayerAction("duplicate"); break;
            case "deleteLayer": DeleteSelected(); break;
            case "mergeDown": LayerAction("mergeDown"); break;
            case "group": LayerAction("group"); break;
            case "rasterize": LayerAction("rasterize"); break;
            case "addMask": LayerAction("addMask"); break;
            case "applyMask": LayerAction("applyMask"); break;
            case "invertMask": LayerAction("invertMask"); break;
            case "deleteMask": LayerAction("deleteMask"); break;
            case "moveUp": LayerAction("moveBy", new JsonObject { ["offset"] = 1 }); break;
            case "moveDown": LayerAction("moveBy", new JsonObject { ["offset"] = -1 }); break;
            case "selectAbove": SelectNeighbour(-1); break;
            case "selectBelow": SelectNeighbour(1); break;
            case "toggleVisible": if (SelectedRow is { } v) Update(new JsonObject { ["visible"] = !v.Visible }, v.Id); break;
            case "toggleLock": if (SelectedRow is { } l) Update(new JsonObject { ["locked"] = !l.Locked }, l.Id); break;
            case "zoomIn": canvas.SetZoom(NextZoom(1), null); break;
            case "zoomOut": canvas.SetZoom(NextZoom(-1), null); break;
            case "zoomFit": canvas.ZoomToFit(); ShowZoom(); break;
            case "zoomActual": canvas.SetZoom(1 / Scale, null); break;
            case "toggleTools": ToolPalette.Visibility = ToolPalette.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible; break;
            case "toggleInspector": SetInspectorShown(InspectorHost.Visibility != Visibility.Visible); ShowInspectorButtons(); break;
            case "share": _ = Share(); break;
            case "source": _ = Windows.System.Launcher.LaunchUriAsync(new Uri("https://github.com/katagaki/Easel")); break;
            case "about": _ = About(); break;
        }
    }

    public void DeleteSelected()
    {
        if (CanDelete(SelectedRow)) LayerAction(SelectedRow!.IsGroup ? "deleteGroup" : "delete", GroupArgument());
    }

    JsonObject GroupArgument() => SelectedRow is { IsGroup: true } row ? new JsonObject { ["group"] = row.Id } : new JsonObject();

    double NextZoom(int direction)
    {
        var current = canvas.Zoom * Scale * 100;
        var next = direction > 0 ? ZoomPercents.FirstOrDefault(p => p > current + 0.5, ZoomPercents[^1] * 2) : ZoomPercents.AsEnumerable().Reverse().FirstOrDefault(p => p < current - 0.5, ZoomPercents[0] / 2);
        return next / 100.0 / Scale;
    }

    // MARK: - Loading

    async Task Load(Func<Task<EngineResult>> opening, string name, string? path, string stamp = "", bool recovery = false)
    {
        Busy.IsActive = true;
        try
        {
            var result = await opening();
            diskStamp = stamp;
            recovered = recovery;
            ClearRecovery();
            if (doc is { } previous) _ = engine.Call("close", new JsonObject { ["doc"] = previous });
            await SwitchDocument(result.Response.GetProperty("doc").GetInt32(), name, path, result.Response, null, recovery);
            BuildAdjustmentMenu();
        }
        catch (Exception error)
        {
            await Alert(Loc.T("Web.Error.Open %@ %@", name, error.Message));
        }
        finally
        {
            Busy.IsActive = false;
        }
    }

    public async Task Open(string path)
    {
        var name = Path.GetFileNameWithoutExtension(path.TrimEnd('\\', '/'));
        if (path.EndsWith(".easel.zip", StringComparison.OrdinalIgnoreCase) || path.EndsWith(".pxd.zip", StringComparison.OrdinalIgnoreCase))
            name = Path.GetFileNameWithoutExtension(name);
        var isPackage = Directory.Exists(path);
        byte[] bytes;
        string stamp;
        try
        {
            stamp = await Task.Run(() => DocumentStore.Stamp(path));
            bytes = isPackage ? ZipFolder(path) : await PictureBytes(path);
        }
        catch (Exception error)
        {
            await Alert(Loc.T("Web.Error.Open %@ %@", name, error.Message));
            return;
        }
        var keeps = isPackage || DocumentTypes.Contains(Path.GetExtension(path).ToLowerInvariant());
        await Load(() => engine.Call("open", new JsonObject { ["name"] = Path.GetFileName(path.TrimEnd('\\', '/')), ["package"] = isPackage }, bytes), name, keeps ? path : null, stamp);
        Remember(path);
    }

    /// The file's bytes; pictures Swift can't decode (HEIC, WebP, TIFF…) are decoded by Windows into PNG first.
    static async Task<byte[]> PictureBytes(string path)
    {
        var bytes = await File.ReadAllBytesAsync(path);
        var extension = Path.GetExtension(path).ToLowerInvariant();
        if (!PictureTypes.Contains(extension) || extension is ".png" or ".jpg" or ".jpeg" or ".gif") return bytes;
        using var input = new InMemoryRandomAccessStream();
        await input.WriteAsync(bytes.AsBuffer());
        input.Seek(0);
        var decoder = await BitmapDecoder.CreateAsync(input);
        using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Rgba8, BitmapAlphaMode.Straight);
        using var output = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, output);
        encoder.SetSoftwareBitmap(bitmap);
        await encoder.FlushAsync();
        var result = new byte[output.Size];
        output.Seek(0);
        await output.ReadAsync(result.AsBuffer(), (uint)output.Size, InputStreamOptions.None);
        return result;
    }

    /// A package folder (.easel, .pxd), zipped, as the engine takes it.
    static byte[] ZipFolder(string folder)
    {
        using var memory = new MemoryStream();
        using (var zip = new ZipArchive(memory, ZipArchiveMode.Create, leaveOpen: true))
        {
            foreach (var file in Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories))
            {
                var entry = zip.CreateEntry(Path.GetRelativePath(folder, file).Replace('\\', '/'), CompressionLevel.NoCompression);
                using var stream = entry.Open();
                using var source = File.OpenRead(file);
                source.CopyTo(stream);
            }
        }
        return memory.ToArray();
    }

    T Initialize<T>(T picker)
    {
        WinRT.Interop.InitializeWithWindow.Initialize(picker, Handle);
        return picker;
    }

    async Task OpenChosen()
    {
        var picker = Initialize(new FileOpenPicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary });
        foreach (var type in DocumentTypes.Append(".zip").Append(".pdf").Append(".ai").Append(".dng").Concat(PictureTypes)) picker.FileTypeFilter.Add(type);
        var file = await picker.PickSingleFileAsync();
        if (file != null) await ConfirmDiscard(() => Open(file.Path));
    }

    async Task OpenPackage()
    {
        var picker = Initialize(new FolderPicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary });
        picker.FileTypeFilter.Add("*");
        var folder = await picker.PickSingleFolderAsync();
        if (folder != null) await ConfirmDiscard(() => Open(folder.Path));
    }

    static void ValidateCanvas(ContentDialog dialog, StackPanel stack, NumberBox width, NumberBox height)
    {
        var warning = new TextBlock { Text = $"≤ {CanvasLimits.Pixels:N0} {Loc.T("ImageSize.Pixels")}" };
        stack.Children.Add(warning);
        void Validate()
        {
            dialog.IsPrimaryButtonEnabled = CanvasLimits.Fits(width.Value, height.Value);
            warning.Visibility = dialog.IsPrimaryButtonEnabled ? Visibility.Collapsed : Visibility.Visible;
        }
        width.ValueChanged += (_, _) => Validate();
        height.ValueChanged += (_, _) => Validate();
        Validate();
    }

    async Task NewImage()
    {
        var width = new NumberBox { Header = Loc.T("ImageSize.Width"), Value = 2048, Minimum = 1, Maximum = CanvasLimits.Side, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
        var height = new NumberBox { Header = Loc.T("ImageSize.Height"), Value = 1536, Minimum = 1, Maximum = CanvasLimits.Side, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
        var transparent = new CheckBox { Content = Loc.T("Web.New.Background") };
        var stack = new StackPanel { Spacing = 12, MinWidth = 280 };
        stack.Children.Add(width);
        stack.Children.Add(height);
        stack.Children.Add(transparent);
        var dialog = new ContentDialog
        {
            Title = Loc.T("Web.New.Title"), Content = stack, PrimaryButtonText = Loc.T("Web.New.Create"), CloseButtonText = Loc.T("Common.Cancel"),
            DefaultButton = ContentDialogButton.Primary, XamlRoot = Root.XamlRoot,
        };
        ValidateCanvas(dialog, stack, width, height);
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || !CanvasLimits.Fits(width.Value, height.Value)) return;
        var fill = transparent.IsChecked == true ? new JsonArray(0, 0, 0, 0) : new JsonArray(1, 1, 1, 1);
        await ConfirmDiscard(() => Load(() => engine.Call("new", new JsonObject { ["width"] = width.Value, ["height"] = height.Value, ["fill"] = fill }), Loc.T("Export.DefaultName"), null));
    }

    async Task TraceImage()
    {
        var colors = new NumberBox { Header = Loc.T("Trace.Colors %lld", "1–32"), Minimum = 1, Maximum = 32, Value = 8 };
        if (await Confirm(Loc.T("Trace.Title"), colors, Loc.T("Common.OK")) && double.IsFinite(colors.Value))
            LayerAction("trace", new JsonObject { ["colors"] = (int)colors.Value });
    }

    async Task Generate(bool expand)
    {
        if (doc is not int current || Info is not { } info || (!expand && !HasSelection)) return;
        const string host = "http://127.0.0.1:7860";
        var fields = new StackPanel { Spacing = 12, Width = 340 };
        NumberBox Dimension(string key, string title)
        {
            var original = info.GetProperty(key).GetInt32();
            var input = new NumberBox { Header = Loc.T(title), Minimum = original, Maximum = CanvasLimits.Side,
                Value = Math.Min(CanvasLimits.Side, Math.Ceiling(original * 1.25)), SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
            if (expand) fields.Children.Add(input);
            return input;
        }
        var width = Dimension("width", "ImageSize.Width");
        var height = Dimension("height", "ImageSize.Height");
        var prompt = new TextBox { Header = Loc.T("Generate.Prompt"), MaxLength = 1024, AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap, MinHeight = 84, MaxHeight = 160 };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(prompt, "GenerationPrompt");
        fields.Children.Add(prompt);
        fields.Children.Add(new TextBlock { Text = host });
        fields.Children.Add(new TextBlock { Text = Loc.T("Generate.Disclosure"), TextWrapping = TextWrapping.Wrap });
        var message = new TextBlock { TextWrapping = TextWrapping.Wrap };
        fields.Children.Add(message);
        var dialog = new ContentDialog { Title = Loc.T(expand ? "Generate.Expand" : "Generate.Fill"),
            Content = new ScrollViewer { Content = fields, MaxHeight = 480 }, XamlRoot = Root.XamlRoot,
            PrimaryButtonText = Loc.T("Generate.Start"), CloseButtonText = Loc.T("Common.Cancel") };
        using var cancellation = new CancellationTokenSource();
        string? token = null;
        byte[]? answer = null;
        dialog.Closing += (_, _) => cancellation.Cancel();
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            args.Cancel = true;
            if (!dialog.IsPrimaryButtonEnabled || doc != current) return;
            if (string.IsNullOrWhiteSpace(prompt.Text) || !double.IsFinite(width.Value) || !double.IsFinite(height.Value) ||
                (expand && Math.Round(width.Value) == width.Minimum && Math.Round(height.Value) == height.Minimum))
            {
                message.Text = Loc.T("Generate.Invalid");
                return;
            }
            var stop = cancellation.Token;
            dialog.IsPrimaryButtonEnabled = fields.IsHitTestVisible = false;
            prompt.IsReadOnly = true;
            message.Text = Loc.T("Generate.Wait");
            try
            {
                var request = new JsonObject { ["doc"] = current, ["prompt"] = prompt.Text };
                if (expand)
                {
                    request["width"] = (int)Math.Round(width.Value);
                    request["height"] = (int)Math.Round(height.Value);
                }
                var plan = await engine.Call("generationRequest", request);
                token = plan.Response.GetProperty("token").GetString();
                stop.ThrowIfCancellationRequested();
                using var handler = new System.Net.Http.HttpClientHandler { AllowAutoRedirect = false, UseCookies = false, UseProxy = false };
                using var client = new System.Net.Http.HttpClient(handler) { Timeout = TimeSpan.FromMinutes(5), MaxResponseContentBufferSize = 24 * 1024 * 1024 };
                using var body = new System.Net.Http.ByteArrayContent(plan.Payload!);
                body.Headers.ContentType = new System.Net.Http.Headers.MediaTypeHeaderValue("application/json");
                using var response = await client.PostAsync(host + "/sdapi/v1/img2img", body, stop);
                response.EnsureSuccessStatusCode();
                var bytes = await response.Content.ReadAsByteArrayAsync(stop);
                stop.ThrowIfCancellationRequested();
                answer = bytes;
                dialog.Hide();
            }
            catch (Exception)
            {
                if (token != null)
                {
                    try { await engine.Call("generationCancel", new JsonObject { ["doc"] = current, ["token"] = token }); }
                    catch (EngineException) { }
                    token = null;
                }
                if (!stop.IsCancellationRequested)
                {
                    message.Text = Loc.T("Generate.Response");
                    dialog.IsPrimaryButtonEnabled = fields.IsHitTestVisible = true;
                    prompt.IsReadOnly = false;
                }
            }
        };
        await dialog.ShowAsync();
        if (doc == current && token != null && answer != null)
            await Edit("generationApply", new JsonObject { ["token"] = token }, all: true, payload: answer);
    }

    async Task ImageSize(bool resizeCanvas = false)
    {
        if (Info is not { } info) return;
        var width = new NumberBox { Header = Loc.T("ImageSize.Width"), Value = info.GetProperty("width").GetDouble(), Minimum = 1, Maximum = CanvasLimits.Side, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
        var height = new NumberBox { Header = Loc.T("ImageSize.Height"), Value = info.GetProperty("height").GetDouble(), Minimum = 1, Maximum = CanvasLimits.Side, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
        var stack = new StackPanel { Spacing = 12, MinWidth = 280 };
        stack.Children.Add(width);
        stack.Children.Add(height);
        var extend = new CheckBox { Content = Loc.T("Canvas.Extend") };
        if (resizeCanvas) stack.Children.Add(extend);
        var dialog = new ContentDialog
        {
            Title = Loc.T(resizeCanvas ? "Panel.ImageSize.Title" : "Windows.ImageSize"), Content = stack, PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
            DefaultButton = ContentDialogButton.Primary, XamlRoot = Root.XamlRoot,
        };
        ValidateCanvas(dialog, stack, width, height);
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || !CanvasLimits.Fits(width.Value, height.Value)) return;
        await Edit("resize", new JsonObject { ["canvas"] = resizeCanvas, ["extend"] = extend.IsChecked == true, ["width"] = width.Value, ["height"] = height.Value }, all: true);
    }

    public async Task ImportImage()
    {
        if (doc == null) return;
        var picker = Initialize(new FileOpenPicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary });
        foreach (var type in PictureTypes.Append(".dng")) picker.FileTypeFilter.Add(type);
        var file = await picker.PickSingleFileAsync();
        if (file == null) return;
        var bytes = await PictureBytes(file.Path);
        await Edit("layers", new JsonObject { ["action"] = "addImage", ["name"] = file.Name }, all: true, payload: bytes);
    }

    // MARK: - Saving

    async Task SaveParentAs()
    {
        while (parents.Count > 0)
            if (!await FinishContents(true)) return;
        await SaveAs();
    }

    async Task<bool> Save()
    {
        while (parents.Count > 0)
            if (!await FinishContents(true)) return false;
        if (doc == null) return false;
        var extension = documentPath == null ? "" : Path.GetExtension(documentPath).ToLowerInvariant();
        if (extension is not (".psd" or ".psb" or ".easel")) return await SaveAs();
        if (!await WriteDocument(documentPath!, extension.TrimStart('.'))) return false;
        ShowTitle();
        return !dirty;
    }

    async Task<bool> SaveAs()
    {
        if (doc == null) return false;
        var picker = Initialize(new FileSavePicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary, SuggestedFileName = documentName });
        picker.FileTypeChoices.Add(Loc.T("Export.Easel"), [".easel"]);
        picker.FileTypeChoices.Add(Loc.T("Export.PSD"), [".psd"]);
        picker.FileTypeChoices.Add("PSB", [".psb"]);
        var file = await picker.PickSaveFileAsync();
        if (file == null) return false;
        var format = Path.GetExtension(file.Path).TrimStart('.').ToLowerInvariant();
        if (!await WriteDocument(file.Path, format)) return false;
        documentPath = file.Path;
        documentName = Path.GetFileNameWithoutExtension(file.Path);
        ShowTitle();
        return !dirty;
    }

    async Task ActionFiles()
    {
        if (doc is not int id || writing) return;
        writing = true;
        try
        {
            var picker = Initialize(new FileOpenPicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary });
            foreach (var type in new[] { ".png", ".jpeg", ".jpg" }) picker.FileTypeFilter.Add(type);
            var files = await picker.PickMultipleFilesAsync();
            if (files.Count == 0 || doc != id) return;
            var destination = Initialize(new FileSavePicker { SuggestedFileName = "Easel" });
            destination.FileTypeChoices.Add("ZIP", [".zip"]);
            var output = await destination.PickSaveFileAsync();
            if (output == null || doc != id) return;
            var stamp = await Task.Run(() => DocumentStore.Stamp(output.Path));
            using var bytes = new MemoryStream();
            using (var zip = new ZipArchive(bytes, ZipArchiveMode.Create, true))
            {
                var index = 0;
                foreach (var file in files)
                {
                    if (doc != id) return;
                    var result = await engine.Call("actionImage", new JsonObject { ["doc"] = id }, await File.ReadAllBytesAsync(file.Path));
                    var png = result.Payload ?? throw new InvalidDataException();
                    if (index >= 1000 || bytes.Length + png.Length > 256 * 1024 * 1024) throw new InvalidDataException(Loc.T("Error.ImageUnwritable"));
                    using var entry = zip.CreateEntry($"{++index}-{Path.GetFileNameWithoutExtension(file.Name)}.png", CompressionLevel.NoCompression).Open();
                    await entry.WriteAsync(png);
                }
            }
            await Task.Run(() => DocumentStore.Write(output.Path, bytes.ToArray(), false, stamp));
        }
        catch (Exception error) { await Alert(error.Message); }
        finally { writing = false; }
    }

    async Task<ExportPreset?> NewExportPreset()
    {
        var name = new TextBox { Header = Loc.T("ExportPreset.Name"), MaxLength = 60 };
        NumberBox Side(string key) => new() { Header = Loc.T(key), Minimum = 1, Maximum = CanvasLimits.Side,
            PlaceholderText = Loc.T("ExportPreset.Any"), Width = 150 };
        var width = Side("ExportPreset.MaxWidth");
        var height = Side("ExportPreset.MaxHeight");
        var qualitySlider = new Slider { Header = Loc.T("ExportPreset.Quality") + " (%)", Minimum = 10, Maximum = 100, Value = 85 };
        var format = new ComboBox { Header = Loc.T("ExportPreset.Format"), ItemsSource = new[] { "JPEG", "PNG" }, SelectedIndex = 0 };
        format.SelectionChanged += (_, _) => qualitySlider.Visibility = format.SelectedIndex == 0 ? Visibility.Visible : Visibility.Collapsed;
        var form = new StackPanel { Spacing = 10, Children = { name, format, LineOf(width, height), qualitySlider } };
        var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, Title = Loc.T("ExportPreset.New"),
            Content = new ScrollViewer { Content = form, MaxHeight = 360 }, PrimaryButtonText = Loc.T("Menu.Save"),
            CloseButtonText = Loc.T("Common.Cancel"), IsPrimaryButtonEnabled = false };
        name.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(name.Text);
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return null;
        static int Limit(NumberBox box) => double.IsFinite(box.Value) ? (int)Math.Round(box.Value) : CanvasLimits.Side;
        return new ExportPreset(Guid.NewGuid().ToString("N"), Limit(width), Limit(height),
            format.SelectedIndex == 0 ? (int)qualitySlider.Value : 0, name.Text.Trim());
    }

    async Task ExportPresets()
    {
        if (doc is not int id || Info is not { } info || writing) return;
        var settings = Path.Combine(storage, "ExportPresets.txt");
        var selected = new HashSet<string> { "Web", "Thumbnail" };
        try { if (File.Exists(settings)) selected = new HashSet<string>(await File.ReadAllLinesAsync(settings)); }
        catch (IOException) { }
        var library = Path.Combine(storage, "CustomExports.json");
        List<ExportPreset> custom;
        string libraryStamp;
        try
        {
            libraryStamp = DocumentStore.Stamp(library);
            custom = ExportPreset.Read(library);
        }
        catch (Exception error) { await Alert(error.Message); return; }
        var presets = ExportPreset.Defaults.Concat(custom).ToList();
        var list = new StackPanel { Spacing = 6 };
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("ExportPreset.Title"),
            Content = new ScrollViewer { Content = list, MaxHeight = 360 },
            PrimaryButtonText = Loc.T("Menu.Export"), SecondaryButtonText = Loc.T("ExportPreset.New"),
            CloseButtonText = Loc.T("Common.Cancel")
        };
        var warning = new TextBlock { TextWrapping = TextWrapping.Wrap };
        bool SaveLibrary(List<ExportPreset> updated)
        {
            try
            {
                Directory.CreateDirectory(storage);
                DocumentStore.Write(library, JsonSerializer.SerializeToUtf8Bytes(updated), false, libraryStamp);
                libraryStamp = DocumentStore.Stamp(library);
                custom = updated;
                warning.Text = "";
                return true;
            }
            catch (Exception error) { warning.Text = error.Message; return false; }
        }
        void Update() => dialog.IsPrimaryButtonEnabled = presets.Any(p => selected.Contains(p.Key));
        void AddRow(ExportPreset preset)
        {
            var format = preset.Quality == 0 ? "PNG" : $"JPEG {preset.Quality}%";
            var size = preset.Width == CanvasLimits.Side && preset.Height == CanvasLimits.Side ? "" : $" {preset.Width} × {preset.Height}";
            var title = preset.Name ?? Loc.T("ExportPreset." + preset.Key);
            var check = new CheckBox { IsChecked = selected.Contains(preset.Key), MaxWidth = 245,
                Content = new TextBlock { Text = title + " · " + format + size, TextWrapping = TextWrapping.Wrap } };
            check.Checked += (_, _) => { selected.Add(preset.Key); Update(); };
            check.Unchecked += (_, _) => { selected.Remove(preset.Key); Update(); };
            var row = LineOf(check);
            if (preset.Name != null)
                row.Children.Add(ActionButton(Loc.T("ExportPreset.Delete"), () =>
                {
                    if (!SaveLibrary(custom.Where(p => p != preset).ToList())) return;
                    presets.Remove(preset);
                    selected.Remove(preset.Key);
                    list.Children.Remove(row);
                    Update();
                }));
            list.Children.Add(row);
        }
        list.Children.Add(warning);
        foreach (var preset in presets) AddRow(preset);
        while (true)
        {
            Update();
            var result = await dialog.ShowAsync();
            if (result == ContentDialogResult.None || doc != id) return;
            if (result == ContentDialogResult.Primary) break;
            if (await NewExportPreset() is not { } added) continue;
            if (!SaveLibrary([.. custom, added])) continue;
            presets.Add(added);
            selected.Add(added.Key);
            AddRow(added);
        }
        var picker = Initialize(new FileSavePicker { SuggestedFileName = documentName + ".exports" });
        picker.FileTypeChoices.Add("ZIP", [".zip"]);
        var file = await picker.PickSaveFileAsync();
        if (file == null || doc != id || writing) return;
        writing = true;
        try
        {
            var stamp = await Task.Run(() => DocumentStore.Stamp(file.Path));
            var width = info.GetProperty("width").GetDouble();
            var height = info.GetProperty("height").GetDouble();
            using var bytes = new MemoryStream();
            using (var zip = new ZipArchive(bytes, ZipArchiveMode.Create, true))
            {
                int index = 0;
                foreach (var preset in presets.Where(p => selected.Contains(p.Key)))
                {
                    bool jpeg = preset.Quality > 0;
                    var result = await engine.Call("export", new JsonObject { ["doc"] = id, ["snapshot"] = true,
                        ["scale"] = preset.Scale(width, height),
                        ["format"] = jpeg ? "jpeg" : "png", ["quality"] = preset.Quality / 100.0,
                        ["background"] = jpeg ? "white" : "transparent" });
                    using var entry = zip.CreateEntry(preset.Filename(++index), CompressionLevel.NoCompression).Open();
                    await entry.WriteAsync(result.Payload ?? throw new InvalidDataException());
                }
            }
            await Task.Run(() => DocumentStore.Write(file.Path, bytes.ToArray(), false, stamp));
            Directory.CreateDirectory(storage);
            await File.WriteAllLinesAsync(settings, selected);
        }
        catch (Exception error) { await Alert(error.Message); }
        finally { writing = false; }
    }

    async Task Export(string format)
    {
        if (doc == null) return;
        if (format == "pxd" && (Info is not { } source || !source.GetProperty("canExportPXD").GetBoolean()))
        {
            await Alert(Loc.T("Web.Losses.Message"));
            return;
        }
        if (format is "jpeg" or "png")
        {
            var options = new StackPanel { Spacing = 10, Width = 300 };
            var scale = new NumberBox { Header = Loc.T("Options.Scale") + " (%)", Minimum = 1, Maximum = 100, Value = exportScale };
            var slider = new Slider { Header = Loc.T("ExportPreset.Quality") + " (%)", Minimum = 1, Maximum = 100, Value = quality };
            var matte = format == "jpeg" && background == "transparent" ? "white" : background;
            options.Children.Add(scale);
            options.Children.Add(Choices("Web.New.Background", format == "png" ? "transparent white black" : "white black", matte,
                x => matte = x, x => Loc.T(x == "transparent" ? "LayerFilters.Transparent" : "Color." + Capital(x))));
            if (format == "jpeg") options.Children.Add(slider);
            if (!await Confirm(Loc.T("Menu.Export"), options, Loc.T("Common.OK")) || !double.IsFinite(scale.Value)) return;
            quality = slider.Value;
            exportScale = scale.Value;
            background = matte;
        }
        var extension = format switch { "assets" => ".zip", "jpeg" => ".jpg", _ => "." + format };
        var key = ExportFormats.First(f => f.Format == format).Key;
        var picker = Initialize(new FileSavePicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary, SuggestedFileName = documentName });
        picker.FileTypeChoices.Add(Loc.T(key), [extension]);
        var file = await picker.PickSaveFileAsync();
        if (file != null) await WriteDocument(file.Path, format, false);
    }

    async Task<bool> Confirm(string title, object message, string accept)
    {
        var dialog = new ContentDialog { Title = title, Content = message, PrimaryButtonText = accept,
            CloseButtonText = Loc.T("Common.Cancel"), XamlRoot = Root.XamlRoot };
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }

    async Task Revert(string path)
    {
        if (!dirty || await Confirm(Loc.T("Menu.RevertToSaved"), Loc.T("Windows.Unsaved.Message %@", documentName),
            Loc.T("Windows.Unsaved.DontSave"))) await Open(path);
    }

    async Task<bool> WriteDocument(string path, string format, bool saving = true)
    {
        if (writing || doc is not int id || Info is not { } info) return false;
        writing = true;
        Busy.IsActive = true;
        try
        {
            bool original = string.Equals(path, documentPath, StringComparison.OrdinalIgnoreCase);
            if (format is "pxd" or "assets" && original) { await Alert(Loc.T("Web.Losses.Message")); return false; }
            var losses = info.GetProperty("losses").EnumerateArray().Select(x => x.GetString()).ToList();
            if (info.GetProperty("hasSmartObjects").GetBoolean()) losses.Add(Loc.T("SmartObject.Badge"));
            if (format is "psd" or "psb" && losses.Count > 0)
            {
                if (original) { await Alert(Loc.T("Web.Losses.Message") + "\n" + string.Join("\n", losses)); return false; }
                if (!await Confirm(Loc.T("Web.Losses.Title"), Loc.T("Web.Losses.Message") + "\n" + string.Join("\n", losses),
                    Loc.T("Web.Losses.Export"))) return false;
            }
            var stamp = original ? diskStamp : await Task.Run(() => DocumentStore.Stamp(path));
            bool folder = Directory.Exists(path);
            var result = await engine.Call("export", new JsonObject { ["doc"] = id, ["format"] = folder && format == "easel" ? "package" : format,
                ["snapshot"] = !saving, ["scale"] = exportScale / 100, ["background"] = background, ["quality"] = quality / 100 });
            await Task.Run(() => DocumentStore.Write(path, result.Payload ?? [], format == "easel" && (folder || !original), stamp));
            if (doc != id) return false;
            if (original || saving) diskStamp = await Task.Run(() => DocumentStore.Stamp(path));
            if (saving)
            {
                var saved = await engine.Call("saved", new JsonObject { ["doc"] = id });
                if (doc != id) return false;
                recovered = false;
                dirty = saved.Response.GetProperty("edited").GetBoolean();
                if (!dirty) ClearRecovery();
                Remember(path);
            }
            return true;
        }
        catch (Exception error)
        {
            await Alert(Loc.T("Web.Error.Export %@", error.Message));
            return false;
        }
        finally
        {
            writing = false;
            Busy.IsActive = false;
        }
    }

    async Task<byte[]?> PNG()
    {
        if (doc == null) return null;
        var result = await engine.Call("export", new JsonObject { ["doc"] = doc, ["format"] = "png", ["snapshot"] = true });
        return result.Payload;
    }

    async Task Share()
    {
        var png = await PNG();
        if (png == null) return;
        var folder = Path.Combine(Path.GetTempPath(), "Easel-Share-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        var path = Path.Combine(folder, (documentName.Length > 0 ? documentName : "Easel") + ".png");
        await File.WriteAllBytesAsync(path, png);
        var file = await StorageFile.GetFileFromPathAsync(path);
        var manager = DataTransferManagerInterop.GetForWindow(Handle);
        manager.DataRequested += (_, e) =>
        {
            e.Request.Data.Properties.Title = documentName;
            e.Request.Data.SetStorageItems([file]);
        };
        DataTransferManagerInterop.ShowShareUIForWindow(Handle);
    }

    async Task CopyPicture(bool cut)
    {
        if (doc == null || SelectedRow is not { IsGroup: false } row) return;
        if (EditingMask) { await Alert(Loc.T("Error.MaskTool")); return; }
        var snapshot = Info;
        try
        {
            var png = (await engine.Call("copy", new JsonObject { ["doc"] = doc, ["layer"] = row.Id })).Payload;
            if (png == null) return;
            var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(png.AsBuffer());
            stream.Seek(0);
            var package = new DataPackage();
            package.SetBitmap(RandomAccessStreamReference.CreateFromStream(stream));
            Clipboard.SetContent(package);
            if (cut && Selected == row.Id && !EditingMask && Nullable.Equals(snapshot, Info))
            {
                if (!HasSelection) await SelectArea(new JsonObject { ["shape"] = "all" });
                if (HasSelection && Selected == row.Id && !EditingMask) await Edit("clear", new JsonObject());
            }
        }
        catch (Exception error) { await Alert(error.Message); }
    }

    async Task Paste()
    {
        var content = Clipboard.GetContent();
        if (doc == null || !content.Contains(StandardDataFormats.Bitmap))
        {
            await Alert(Loc.T("Error.NothingToPaste"));
            return;
        }
        var reference = await content.GetBitmapAsync();
        using var stream = await reference.OpenReadAsync();
        var decoder = await BitmapDecoder.CreateAsync(stream);
        using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Rgba8, BitmapAlphaMode.Straight);
        using var output = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, output);
        encoder.SetSoftwareBitmap(bitmap);
        await encoder.FlushAsync();
        var bytes = new byte[output.Size];
        output.Seek(0);
        await output.ReadAsync(bytes.AsBuffer(), (uint)output.Size, InputStreamOptions.None);
        await Edit("layers", new JsonObject { ["action"] = "addImage", ["name"] = Loc.T("Layers.Paste") }, all: true, payload: bytes);
    }

    async Task ConfirmDiscard(Func<Task> then)
    {
        if (!await MayLeaveDocument()) return;
        await then();
    }

    /// Asks whether to save changes; false when the user cancels.
    async Task<bool> AskToSave()
    {
        var dialog = new ContentDialog
        {
            Title = "Easel", Content = Loc.T("Windows.Unsaved.Message %@", documentName),
            PrimaryButtonText = Loc.T("Windows.Unsaved.Save"), SecondaryButtonText = Loc.T("Windows.Unsaved.DontSave"),
            CloseButtonText = Loc.T("Common.Cancel"), DefaultButton = ContentDialogButton.Primary, XamlRoot = Root.XamlRoot,
        };
        return await dialog.ShowAsync() switch
        {
            ContentDialogResult.Primary => await Save(),
            ContentDialogResult.Secondary => true,
            _ => false,
        };
    }

    async Task<bool> MayLeaveDocument()
    {
        while (parents.Count > 0)
        {
            if (dirty && !await AskToSave()) return false;
            if (parents.Count > 0 && !await FinishContents(false)) return false;
        }
        return !dirty || await AskToSave();
    }

    async Task ConfirmClose()
    {
        if (!await MayLeaveDocument()) return;
        closeConfirmed = true;
        Close();
    }

    async Task Alert(string message)
    {
        if (Root.XamlRoot == null) return;
        var dialog = new ContentDialog { Title = Loc.T("Alert.Error.Title"), Content = message, CloseButtonText = Loc.T("Common.OK"), XamlRoot = Root.XamlRoot };
        try
        {
            await dialog.ShowAsync();
        }
        catch (COMException)
        {
            // Another dialog is already showing.
        }
    }

    async Task About()
    {
        var version = typeof(App).Assembly.GetName().Version;
        var dialog = new ContentDialog
        {
            Title = "Easel", Content = $"{Loc.T("Web.About.Version", $"{version?.Major}.{version?.Minor}")}\n\n{Loc.T("Web.About.Message")}",
            CloseButtonText = Loc.T("Common.OK"), XamlRoot = Root.XamlRoot,
        };
        await dialog.ShowAsync();
    }

    // MARK: - Showing

    async Task Render()
    {
        if (doc == null) return;
        var version = ++renderVersion;
        var currentDocument = doc;
        var result = await engine.Call("render", new JsonObject { ["doc"] = currentDocument, ["maxSize"] = 4096 });
        if (currentDocument != doc || version != renderVersion || result.Payload == null || Info is not { } info) return;
        var width = result.Response.GetProperty("width").GetInt32();
        var height = result.Response.GetProperty("height").GetInt32();
        shownPixels = (byte[])result.Payload.Clone();
        shownWidth = width;
        shownHeight = height;
        canvas.SetPicture(result.Payload, width, height, info.GetProperty("width").GetDouble(), info.GetProperty("height").GetDouble());
        RefreshTiles();
        ShowZoom();
    }

    void ShowInfo()
    {
        if (Info is { } info)
        {
            canvas.Guides = info.GetProperty("guides").EnumerateArray()
                .Select(g => (g.GetProperty("axis").GetString() == "vertical", g.GetProperty("position").GetDouble())).ToList();
            var rows = Rows;
            if (!rows.Any(r => r.Id == Selected)) Selected = (rows.LastOrDefault(r => !r.IsGroup) ?? rows.FirstOrDefault())?.Id;
            if (filterTarget != Selected || CurrentLayer is not { ValueKind: JsonValueKind.Object } target || !target.TryGetProperty("filterMask", out var hasFilter) || !hasFilter.GetBoolean()) filterTarget = null;
            if (maskTarget != Selected || SelectedRow?.Masked != true) maskTarget = null;
            canvas.SetSelection(info.TryGetProperty("selection", out var s) && s.ValueKind == JsonValueKind.String ? s.GetString() : null);
        }
        if (!dirty && parents.Count == 0) ClearRecovery();
        ShowTitle();
        ShowUndo();
        RefreshHandles();
        inspector.Refresh();
    }

    public void Select(string id, bool mask = false)
    {
        if (Selected == id) return;
        movePeers.Clear();
        Selected = id;
        filterTarget = null;
        maskTarget = mask ? id : null;
        ShowUndo();
        RefreshHandles();
        inspector.Refresh();
    }

    void SelectNeighbour(int direction)
    {
        if (Rows.Count == 0) return;
        var rows = Rows;
        var index = rows.FindIndex(r => r.Id == Selected);
        var next = Math.Clamp(index + direction, 0, rows.Count - 1);
        if (next >= 0 && next < rows.Count) Select(rows[next].Id);
    }

    // MARK: - Changing

    /// A change the engine makes to the picked layer's pixels, or Undo or Redo (`all`, as any layer may change).
    public async Task<bool> Edit(string op, JsonObject parameters, bool all = false, byte[]? payload = null)
    {
        if (doc is not int id) return false;
        parameters["doc"] = id;
        if (EditingMask)
        {
            if (op == "withSelection" && parameters["action"]?.ToString() is "cut" or "fill" or "surroundings")
            {
                await Alert(Loc.T("Error.MaskTool"));
                return false;
            }
            if (op is "stroke" or "fill" or "gradient")
            {
                parameters["mask"] = true;
                parameters["filterMask"] = EditingFilters;
            }
            if (op == "clear" && HasSelection)
                return await Edit("layers", new JsonObject { ["action"] = "maskSelection", ["filterMask"] = EditingFilters, ["reveal"] = false }, all: true);
        }
        if (!parameters.ContainsKey("layer") && Selected != null) parameters["layer"] = Selected;
        try
        {
            var result = await engine.Call(op, parameters, payload);
            if (doc != id) return false;
            var response = result.Response;
            if (response.TryGetProperty("rows", out _)) Info = response;
            if (response.TryGetProperty("added", out var added) && added.ValueKind == JsonValueKind.String) Selected = added.GetString();
            if (all) thumbnailCache.Clear();
            else if (Selected != null)
            {
                thumbnailCache.Remove(Selected);
                thumbnailCache.Remove("mask:" + Selected);
            }
            dirty = (parents.Count == 0 && recovered) || response.GetProperty("edited").GetBoolean();
            ShowInfo();
            await Render();
            return true;
        }
        catch (Exception error)
        {
            canvas.CancelStroke();
            await Alert(error.Message);
            return false;
        }
    }

    internal async Task<JsonObject> ReadStyles(string layer)
    {
        var result = await engine.Call("styles", new JsonObject { ["doc"] = doc, ["layer"] = layer });
        return JsonNode.Parse(result.Response.GetRawText())!.AsObject();
    }

    public void LayerAction(string action, JsonObject? extra = null)
    {
        if (action is "applyMask" or "deleteMask" or "enableMask" or "addMask" or "invertMask" or "maskSelection")
        {
            if (SelectedRow is not { IsGroup: false, GroupLocked: false } row || row.Masked == (action == "addMask")) return;
            if (row.Type == "adjustment" && action is "applyMask" or "deleteMask") return;
        }
        var parameters = extra ?? new JsonObject();
        parameters["action"] = action;
        _ = Edit("layers", parameters, all: true);
    }

    public async void Update(JsonObject changes, string? id = null, bool render = true)
    {
        if (doc == null || (id ?? Selected) is not { } target) return;
        var document = doc;
        changes["doc"] = document;
        changes["id"] = target;
        try
        {
            var result = await engine.Call("update", changes);
            if (document != doc) return;
            if (result.Response.TryGetProperty("rows", out _)) Info = result.Response;
            if (changes.ContainsKey("text") || changes.ContainsKey("amount") || changes.ContainsKey("field") || changes.ContainsKey("parameter"))
                thumbnailCache.Remove(target);
            dirty = (parents.Count == 0 && recovered) || result.Response.GetProperty("edited").GetBoolean();
            ShowInfo();
            if (render) await Render();
        }
        catch (Exception error)
        {
            await Alert(error.Message);
        }
    }

    async Task SelectArea(JsonObject parameters)
    {
        if (doc is not int id) return;
        parameters["doc"] = id;
        try
        {
            var result = await engine.Call("select", parameters);
            if (doc != id) return;
            if (result.Response.TryGetProperty("rows", out _)) Info = result.Response;
            ShowInfo();
        }
        catch (Exception error)
        {
            await Alert(error.Message);
        }
    }

    async Task RefinePanel()
    {
        if (doc is not int current || !HasSelection) return;
        var layer = SelectedRow;
        var list = new StackPanel { Spacing = 6, Width = 360 };
        var preview = new Image { Height = 190, Stretch = Stretch.Uniform };
        var surface = new Grid { Height = 190 };
        surface.Children.Add(preview);
        var ink = new Canvas { Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), ManipulationMode = Microsoft.UI.Xaml.Input.ManipulationModes.None };
        surface.Children.Add(ink);
        list.Children.Add(new TextBlock { Text = Loc.T("Refine.Brush") });
        list.Children.Add(surface);
        var strokes = new List<List<double[]>>();
        var back = new Button { Content = Loc.T("Refine.UndoBrush"), IsEnabled = false };
        list.Children.Add(back);
        var views = new[] { "Overlay", "Matte", "Black", "White" };
        var view = new ComboBox { ItemsSource = views.Select(x => Loc.T("Refine." + x)).ToArray(), SelectedIndex = 0,
            HorizontalAlignment = HorizontalAlignment.Stretch };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(view, Loc.T("Refine.View"));
        list.Children.Add(view);
        Slider Control(string key, int min, double initial)
        {
            var slider = new Slider { Header = Loc.T(key), Minimum = min, Maximum = 100, Value = initial, StepFrequency = 1 };
            list.Children.Add(slider);
            return slider;
        }
        var brush = Control("Refine.BrushSize", 1, 10);
        brush.Maximum = 50;
        var size = Control("Select.Radius", 1, radius);
        var feather = Control("Select.Feather", 0, 0);
        var contrast = Control("Adjust.Contrast", 0, 0);
        var shift = Control("LayerFilter.Offset", -100, 0);
        var dialog = new ContentDialog { Title = Loc.T("Select.RefineEdge"),
            Content = new ScrollViewer { Content = list, MaxHeight = 520 }, XamlRoot = Root.XamlRoot,
            PrimaryButtonText = Loc.T("Select.Apply"), CloseButtonText = Loc.T("Common.Cancel") };
        var clean = new CheckBox { Content = Loc.T("Refine.CleanCopy") };
        if (layer is { IsGroup: false, Masked: false, Locked: false, GroupLocked: false })
        {
            dialog.SecondaryButtonText = Loc.T("Mask.AddFromSelection");
            if (layer.Type == "pixel")
            {
                list.Children.Add(clean);
                clean.Checked += (_, _) => dialog.IsPrimaryButtonEnabled = false;
                clean.Unchecked += (_, _) => dialog.IsPrimaryButtonEnabled = true;
            }
        }
        JsonObject Values() => new() { ["radius"] = size.Value, ["feather"] = feather.Value,
            ["contrast"] = contrast.Value / 100, ["shift"] = shift.Value, ["brushes"] = JsonSerializer.SerializeToNode(strokes) };
        int generation = 0;
        bool closed = false;
        async Task RefreshPreview()
        {
            int ticket = ++generation;
            await Task.Delay(120);
            if (closed || generation != ticket || current != doc || view.SelectedIndex < 0) return;
            var args = Values();
            args["doc"] = current;
            args["view"] = views[view.SelectedIndex];
            try
            {
                var result = await engine.Call("refinePreview", args);
                if (closed || ticket != generation || result.Payload == null) return;
                using var stream = new MemoryStream(result.Payload).AsRandomAccessStream();
                var image = new BitmapImage();
                await image.SetSourceAsync(stream);
                if (!closed && ticket == generation) preview.Source = image;
            }
            catch (Exception error)
            {
                if (!closed && ticket == generation) dialog.Title = error.Message;
            }
        }
        uint? pointer = null;
        var samples = new List<double[]>();
        var trail = new Microsoft.UI.Xaml.Shapes.Polyline {
            Stroke = new SolidColorBrush(Microsoft.UI.Colors.DeepSkyBlue), Opacity = 0.5,
            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round
        };
        ink.Children.Add(trail);
        bool Sample(Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
        {
            if (preview.Source is not BitmapImage bitmap || bitmap.PixelWidth == 0 || bitmap.PixelHeight == 0) return false;
            var point = e.GetCurrentPoint(ink).Position;
            double scale = Math.Min(ink.ActualWidth / bitmap.PixelWidth, ink.ActualHeight / bitmap.PixelHeight);
            double w = bitmap.PixelWidth * scale, h = bitmap.PixelHeight * scale;
            double x = (point.X - (ink.ActualWidth - w) / 2) / w, y = (point.Y - (ink.ActualHeight - h) / 2) / h;
            if (w <= 0 || h <= 0 || x < 0 || y < 0 || x > 1 || y > 1) return false;
            samples.Add(new[] { x, y, brush.Value / 200 });
            trail.StrokeThickness = Math.Min(w, h) * brush.Value / 100;
            trail.Points.Add(point);
            return true;
        }
        void ClearTrail()
        {
            pointer = null;
            samples = new();
            trail.Points.Clear();
        }
        ink.PointerPressed += (_, e) =>
        {
            if (pointer != null || !Sample(e)) return;
            if (!ink.CapturePointer(e.Pointer)) { ClearTrail(); return; }
            pointer = e.Pointer.PointerId;
            e.Handled = true;
        };
        ink.PointerMoved += (_, e) => { if (pointer == e.Pointer.PointerId) Sample(e); };
        ink.PointerReleased += (_, e) =>
        {
            if (pointer != e.Pointer.PointerId) return;
            Sample(e);
            strokes.Add(samples);
            ClearTrail();
            ink.ReleasePointerCapture(e.Pointer);
            back.IsEnabled = true;
            _ = RefreshPreview();
        };
        ink.PointerCaptureLost += (_, e) => { if (pointer == e.Pointer.PointerId) ClearTrail(); };
        ink.PointerCanceled += (_, e) => { if (pointer == e.Pointer.PointerId) ClearTrail(); };
        back.Click += (_, _) =>
        {
            if (strokes.Count == 0) return;
            strokes.RemoveAt(strokes.Count - 1);
            back.IsEnabled = strokes.Count > 0;
            _ = RefreshPreview();
        };
        foreach (var slider in new[] { size, feather, contrast, shift })
            slider.ValueChanged += (_, _) => { _ = RefreshPreview(); };
        view.SelectionChanged += (_, _) => { _ = RefreshPreview(); };
        _ = RefreshPreview();
        var answer = await dialog.ShowAsync();
        closed = true;
        if (current != doc || answer == ContentDialogResult.None) return;
        radius = size.Value;
        var options = Values();
        if (answer == ContentDialogResult.Secondary && Selected == layer?.Id)
        {
            options["action"] = "refineMask";
            options["cleanColors"] = clean.IsChecked == true;
            await Edit("layers", options, all: true);
        }
        else if (answer == ContentDialogResult.Primary)
        {
            options["shape"] = "refine";
            await SelectArea(options);
        }
    }

    async Task ChannelPanel()
    {
        if (doc is not int current || Info is not { } info) return;
        try
        {
            var result = await engine.Call("channelPreviews", new JsonObject { ["doc"] = current });
            if (doc != current) return;
            var previews = result.Response.GetProperty("previews");
            var list = new StackPanel { Spacing = 8, Width = 360 };
            var dialog = new ContentDialog { Title = Loc.T("Channels.Title"), Content = new ScrollViewer { Content = list, MaxHeight = 420 },
                CloseButtonText = Loc.T("Common.Done"), XamlRoot = Root.XamlRoot };
            Func<Task>? next = null;
            Button ActionItem(string label, Func<Task> action) => ActionButton(label, () => { next = action; dialog.Hide(); });
            async Task Row(string key, string title, bool saved, bool spotInk = false)
            {
                var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                var button = ActionItem(title, () => SelectArea(new JsonObject { ["shape"] = "channel", ["id"] = key, ["mode"] = selectionMode }));
                var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                if (previews.TryGetProperty(key, out var data))
                {
                    using var stream = new MemoryStream(Convert.FromBase64String(data.GetString()!)).AsRandomAccessStream();
                    var image = new BitmapImage();
                    await image.SetSourceAsync(stream);
                    content.Children.Add(new Image { Source = image, Width = 56, Height = 40 });
                }
                content.Children.Add(new TextBlock { Text = (spotInk ? "◉ " : "") + title, MaxWidth = 110, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
                button.Content = content;
                line.Children.Add(button);
                list.Children.Add(line);
                if (!saved) return;
                var input = new TextBox { Text = title, Visibility = Visibility.Collapsed };
                list.Children.Add(input);
                var rename = new Button { Content = new FontIcon { Glyph = "\uE70F", FontSize = 16 } };
                void Label(Button control, string key)
                {
                    Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(control, Loc.T(key));
                    ToolTipService.SetToolTip(control, Loc.T(key));
                }
                Label(rename, "Layers.Rename.Confirm");
                rename.Click += (_, _) =>
                {
                    if (input.Visibility == Visibility.Collapsed)
                    {
                        input.Visibility = Visibility.Visible;
                        input.Focus(FocusState.Programmatic);
                        input.SelectAll();
                        rename.Content = new FontIcon { Glyph = "\uE73E", FontSize = 16 };
                        Label(rename, "Common.OK");
                    }
                    else if (!string.IsNullOrWhiteSpace(input.Text))
                    {
                        next = () => Edit("layers", new JsonObject { ["action"] = "renameChannel", ["id"] = key, ["name"] = input.Text });
                        dialog.Hide();
                    }
                };
                line.Children.Add(rename);
                var remove = ActionItem(Loc.T("Channels.Delete"), () => Edit("layers", new JsonObject { ["action"] = "deleteChannel", ["id"] = key }));
                remove.Content = new FontIcon { Glyph = "\uE74D", FontSize = 16 };
                Label(remove, "Channels.Delete");
                line.Children.Add(remove);
            }
            foreach (var key in new[] { "red", "green", "blue", "alpha" })
                await Row(key, Loc.T(key == "alpha" ? "Channels.Alpha" : "Color." + Capital(key)), false);
            foreach (var channel in info.GetProperty("channels").EnumerateArray())
                await Row(channel.GetProperty("id").GetString()!, channel.GetProperty("name").GetString()!, true, channel.GetProperty("spot").GetBoolean());
            if (HasSelection)
            {
                var name = new TextBox { PlaceholderText = "α" };
                var spot = new CheckBox { Content = Loc.T("Channels.Spot") };
                list.Children.Add(spot);
                list.Children.Add(name);
                list.Children.Add(ActionItem(Loc.T("Channels.Save"), () =>
                {
                    var args = new JsonObject { ["action"] = "saveChannel", ["name"] = name.Text };
                    if (spot.IsChecked == true) args["spot"] = ColorArray(color);
                    return Edit("layers", args);
                }));
            }
            if (doc != current) return;
            await dialog.ShowAsync();
            if (next != null && doc == current) await next();
        }
        catch (Exception error) { await Alert(error.Message); }
    }

    public async Task<ImageSource?> Thumbnail(string id, bool mask = false)
    {
        var key = mask ? "mask:" + id : id;
        var current = doc;
        if (thumbnailCache.TryGetValue(key, out var cached)) return cached;
        if (doc == null) return null;
        try
        {
            var result = await engine.Call("thumbnail", new JsonObject { ["doc"] = doc, ["layer"] = id, ["size"] = 72, ["mask"] = mask });
            if (result.Payload == null) return null;
            var width = result.Response.GetProperty("width").GetInt32();
            var height = result.Response.GetProperty("height").GetInt32();
            var bitmap = new WriteableBitmap(width, height);
            var pixels = result.Payload;
            // Straight RGBA to premultiplied BGRA.
            for (var i = 0; i < pixels.Length; i += 4)
            {
                var a = pixels[i + 3];
                var r = pixels[i];
                pixels[i] = (byte)((pixels[i + 2] * a + 127) / 255);
                pixels[i + 1] = (byte)((pixels[i + 1] * a + 127) / 255);
                pixels[i + 2] = (byte)((r * a + 127) / 255);
            }
            using (var stream = bitmap.PixelBuffer.AsStream()) stream.Write(pixels, 0, Math.Min(pixels.Length, (int)stream.Length));
            bitmap.Invalidate();
            if (current == doc) thumbnailCache[key] = bitmap;
            return bitmap;
        }
        catch
        {
            return null;
        }
    }

    public IEnumerable<(string Id, string Label)> BlendModes()
    {
        if (Info is not { } info || !info.TryGetProperty("blendModes", out var modes)) yield break;
        foreach (var mode in modes.EnumerateArray()) yield return (mode.GetProperty("id").GetString()!, mode.GetProperty("label").GetString()!);
    }

    public string BlendModeLabel(string id) => BlendModes().FirstOrDefault(m => m.Id == id).Label ?? id;

    public IEnumerable<MenuFlyoutItemBase> AdjustmentMenuItems()
    {
        if (Info is not { } info || !info.TryGetProperty("adjustmentKinds", out var groups)) yield break;
        var first = true;
        foreach (var group in groups.EnumerateArray())
        {
            if (!first) yield return new MenuFlyoutSeparator();
            first = false;
            foreach (var kind in group.EnumerateArray())
            {
                var id = kind.GetProperty("id").GetString()!;
                var item = new MenuFlyoutItem { Text = kind.GetProperty("label").GetString() };
                item.Click += (_, _) => LayerAction("addAdjustment", new JsonObject { ["kind"] = id });
                yield return item;
            }
        }
    }

    void BuildAdjustmentMenu()
    {
        adjustmentMenu.Items.Clear();
        foreach (var item in AdjustmentMenuItems()) adjustmentMenu.Items.Add(item);
    }
}
