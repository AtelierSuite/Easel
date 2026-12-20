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
    bool dirty;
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
    public bool EditingMask => SelectedRow is { Masked: true } row && (row.Type == "adjustment" || row.Id == maskTarget);
    public int LayerCount => Info?.GetProperty("layerCount").GetInt32() ?? 0;
    public bool CanDelete(LayerRow? row) => row != null && (row.IsGroup
        ? Info!.Value.GetProperty("groups").EnumerateArray().Any(g => g.GetProperty("id").GetString() == row.Id && g.GetProperty("layerCount").GetInt32() < LayerCount)
        : LayerCount > 1);

    public void TargetMask(string id, bool mask)
    {
        maskTarget = mask ? id : null;
        if (Selected != id) Select(id, mask);
        else inspector.Refresh();
    }

    public bool HasSelection => Info is { } info && info.TryGetProperty("selection", out var s) && s.ValueKind == JsonValueKind.String;

    static readonly string[] PictureTypes = [".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic", ".heif", ".avif", ".ico"];
    static readonly string[] DocumentTypes = [".psd", ".psb", ".pxd", ".easel"];

    void Run(string command)
    {
        if (switchingDocument) return;
        switch (command)
        {
            case "new": _ = NewImage(); break;
            case "open": _ = OpenChosen(); break;
            case "sample": _ = ConfirmDiscard(() => Load(() => engine.Call("sample"), "Easel", null)); break;
            case "save": _ = Save(); break;
            case "saveAs": _ = SaveParentAs(); break;
            case "revert": if (documentPath != null) _ = Open(documentPath); break;
            case "import": _ = ImportImage(); break;
            case "exit": Close(); break;
            case "undo": case "redo": _ = Edit(command, new JsonObject(), all: true); break;
            case "cut": _ = CopyPicture(cut: true); break;
            case "copy": _ = CopyPicture(cut: false); break;
            case "paste": _ = Paste(); break;
            case "clear": _ = Edit("clear", new JsonObject()); break;
            case "selectAll": _ = SelectArea(new JsonObject { ["shape"] = "all" }); break;
            case "deselect": _ = SelectArea(new JsonObject { ["shape"] = "none" }); break;
            case "invertSelection": _ = SelectArea(new JsonObject { ["shape"] = "invert" }); break;
            case "copyToLayer": _ = Edit("withSelection", new JsonObject { ["action"] = "copy" }, all: true); break;
            case "cutToLayer": _ = Edit("withSelection", new JsonObject { ["action"] = "cut" }, all: true); break;
            case "fillSelection": _ = Edit("withSelection", new JsonObject { ["action"] = "fill", ["color"] = ColorArray(color) }); break;
            case "fillFromSurroundings": _ = Edit("withSelection", new JsonObject { ["action"] = "surroundings" }); break;
            case "definePattern": _ = Edit("withSelection", new JsonObject { ["action"] = "definePattern" }, all: true); break;
            case "cropToSelection": _ = Edit("withSelection", new JsonObject { ["action"] = "crop" }, all: true); break;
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

    async Task Load(Func<Task<EngineResult>> opening, string name, string? path)
    {
        Busy.IsActive = true;
        try
        {
            var result = await opening();
            if (doc is { } previous) _ = engine.Call("close", new JsonObject { ["doc"] = previous });
            await SwitchDocument(result.Response.GetProperty("doc").GetInt32(), name, path, result.Response, null, false);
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
        try
        {
            bytes = isPackage ? ZipFolder(path) : await PictureBytes(path);
        }
        catch (Exception error)
        {
            await Alert(Loc.T("Web.Error.Open %@ %@", name, error.Message));
            return;
        }
        var keeps = isPackage || DocumentTypes.Contains(Path.GetExtension(path).ToLowerInvariant());
        await Load(() => engine.Call("open", new JsonObject { ["name"] = Path.GetFileName(path.TrimEnd('\\', '/')), ["package"] = isPackage }, bytes), name, keeps ? path : null);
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
        foreach (var type in DocumentTypes.Append(".zip").Concat(PictureTypes)) picker.FileTypeFilter.Add(type);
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

    async Task NewImage()
    {
        var width = new NumberBox { Header = Loc.T("ImageSize.Width"), Value = 2048, Minimum = 1, Maximum = 30000, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
        var height = new NumberBox { Header = Loc.T("ImageSize.Height"), Value = 1536, Minimum = 1, Maximum = 30000, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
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
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        var fill = transparent.IsChecked == true ? new JsonArray(0, 0, 0, 0) : new JsonArray(1, 1, 1, 1);
        await ConfirmDiscard(() => Load(() => engine.Call("new", new JsonObject { ["width"] = width.Value, ["height"] = height.Value, ["fill"] = fill }), Loc.T("Export.DefaultName"), null));
    }

    async Task ImageSize()
    {
        if (Info is not { } info) return;
        var width = new NumberBox { Header = Loc.T("ImageSize.Width"), Value = info.GetProperty("width").GetDouble(), Minimum = 1, Maximum = 30000, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
        var height = new NumberBox { Header = Loc.T("ImageSize.Height"), Value = info.GetProperty("height").GetDouble(), Minimum = 1, Maximum = 30000, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact };
        var stack = new StackPanel { Spacing = 12, MinWidth = 280 };
        stack.Children.Add(width);
        stack.Children.Add(height);
        var dialog = new ContentDialog
        {
            Title = Loc.T("Panel.ImageSize.Title"), Content = stack, PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
            DefaultButton = ContentDialogButton.Primary, XamlRoot = Root.XamlRoot,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        await Edit("resize", new JsonObject { ["width"] = width.Value, ["height"] = height.Value }, all: true);
    }

    public async Task ImportImage()
    {
        if (doc == null) return;
        var picker = Initialize(new FileOpenPicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary });
        foreach (var type in PictureTypes) picker.FileTypeFilter.Add(type);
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
        dirty = false;
        ShowTitle();
        return true;
    }

    async Task<bool> SaveAs()
    {
        if (doc == null) return false;
        var picker = Initialize(new FileSavePicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary, SuggestedFileName = documentName });
        picker.FileTypeChoices.Add(Loc.T("Export.Easel"), [".easel"]);
        picker.FileTypeChoices.Add(Loc.T("Export.PSD"), [".psd"]);
        var file = await picker.PickSaveFileAsync();
        if (file == null) return false;
        var format = Path.GetExtension(file.Path).ToLowerInvariant() == ".psd" ? "psd" : "easel";
        if (!await WriteDocument(file.Path, format)) return false;
        documentPath = file.Path;
        documentName = Path.GetFileNameWithoutExtension(file.Path);
        dirty = false;
        ShowTitle();
        return true;
    }

    async Task Export(string format)
    {
        if (doc == null) return;
        var extension = format switch { "jpeg" => ".jpg", _ => "." + format };
        var key = ExportFormats.First(f => f.Format == format).Key;
        var picker = Initialize(new FileSavePicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary, SuggestedFileName = documentName });
        picker.FileTypeChoices.Add(Loc.T(key), [extension]);
        var file = await picker.PickSaveFileAsync();
        if (file != null) await WriteDocument(file.Path, format);
    }

    /// The picture in a format, written to `path`: an Easel image as the package folder the Apple apps keep.
    async Task<bool> WriteDocument(string path, string format)
    {
        Busy.IsActive = true;
        try
        {
            var result = await engine.Call("export", new JsonObject { ["doc"] = doc, ["format"] = format, ["quality"] = 0.92 });
            var bytes = result.Payload ?? [];
            if (format == "easel")
            {
                if (File.Exists(path)) File.Delete(path);
                var scratch = path + ".saving";
                if (Directory.Exists(scratch)) Directory.Delete(scratch, true);
                using (var zip = new ZipArchive(new MemoryStream(bytes))) zip.ExtractToDirectory(scratch);
                if (Directory.Exists(path)) Directory.Delete(path, true);
                Directory.Move(scratch, path);
            }
            else
            {
                await File.WriteAllBytesAsync(path, bytes);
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
            Busy.IsActive = false;
        }
    }

    async Task<byte[]?> PNG()
    {
        if (doc == null) return null;
        var result = await engine.Call("export", new JsonObject { ["doc"] = doc, ["format"] = "png" });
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
        var png = await PNG();
        if (png == null) return;
        var stream = new InMemoryRandomAccessStream();
        await stream.WriteAsync(png.AsBuffer());
        stream.Seek(0);
        var package = new DataPackage();
        package.SetBitmap(RandomAccessStreamReference.CreateFromStream(stream));
        Clipboard.SetContent(package);
        if (cut && HasSelection) await Edit("clear", new JsonObject());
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
        var result = await engine.Call("render", new JsonObject { ["doc"] = doc, ["maxSize"] = 4096 });
        if (result.Payload == null || Info is not { } info) return;
        var width = result.Response.GetProperty("width").GetInt32();
        var height = result.Response.GetProperty("height").GetInt32();
        shownPixels = (byte[])result.Payload.Clone();
        shownWidth = width;
        shownHeight = height;
        canvas.SetPicture(result.Payload, width, height, info.GetProperty("width").GetDouble(), info.GetProperty("height").GetDouble());
        ShowZoom();
    }

    void ShowInfo()
    {
        if (Info is { } info)
        {
            var rows = Rows;
            if (!rows.Any(r => r.Id == Selected)) Selected = (rows.LastOrDefault(r => !r.IsGroup) ?? rows.FirstOrDefault())?.Id;
            if (maskTarget != Selected || SelectedRow?.Masked != true) maskTarget = null;
            canvas.SetSelection(info.TryGetProperty("selection", out var s) && s.ValueKind == JsonValueKind.String ? s.GetString() : null);
        }
        ShowTitle();
        ShowUndo();
        RefreshHandles();
        inspector.Refresh();
    }

    public void Select(string id, bool mask = false)
    {
        if (Selected == id) return;
        Selected = id;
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
        if (doc == null) return false;
        parameters["doc"] = doc;
        if (EditingMask)
        {
            if (op is "stroke" or "fill" or "gradient") parameters["mask"] = true;
            if (op == "clear" && HasSelection)
                return await Edit("layers", new JsonObject { ["action"] = "maskSelection", ["reveal"] = false }, all: true);
        }
        if (!parameters.ContainsKey("layer") && Selected != null) parameters["layer"] = Selected;
        try
        {
            var result = await engine.Call(op, parameters, payload);
            var response = result.Response;
            if (response.TryGetProperty("rows", out _)) Info = response;
            if (response.TryGetProperty("added", out var added) && added.ValueKind == JsonValueKind.String) Selected = added.GetString();
            if (all) thumbnailCache.Clear();
            else if (Selected != null)
            {
                thumbnailCache.Remove(Selected);
                thumbnailCache.Remove("mask:" + Selected);
            }
            dirty = true;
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
        changes["doc"] = doc;
        changes["id"] = target;
        try
        {
            var result = await engine.Call("update", changes);
            if (result.Response.TryGetProperty("rows", out _)) Info = result.Response;
            if (changes.ContainsKey("text") || changes.ContainsKey("amount") || changes.ContainsKey("field") || changes.ContainsKey("parameter"))
                thumbnailCache.Remove(target);
            if (!changes.ContainsKey("expanded")) dirty = true;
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
        if (doc == null) return;
        parameters["doc"] = doc;
        try
        {
            var result = await engine.Call("select", parameters);
            if (result.Response.TryGetProperty("rows", out _)) Info = result.Response;
            ShowInfo();
        }
        catch (Exception error)
        {
            await Alert(error.Message);
        }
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

    /// The colour of the shown picture at a point in the document, for the eyedropper.
    Windows.UI.Color? ColorAt(double x, double y)
    {
        if (shownPixels == null || Info is not { } info) return null;
        var px = (int)(x / info.GetProperty("width").GetDouble() * shownWidth);
        var py = (int)(y / info.GetProperty("height").GetDouble() * shownHeight);
        if (px < 0 || py < 0 || px >= shownWidth || py >= shownHeight) return null;
        var i = (py * shownWidth + px) * 4;
        return Windows.UI.Color.FromArgb(255, shownPixels[i], shownPixels[i + 1], shownPixels[i + 2]);
    }
}
