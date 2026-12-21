using System.Text.Json;
using System.Text.Json.Nodes;
using Easel.Editor;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Easel;

public sealed partial class MainWindow
{
    sealed record ParentDocument(int Id, string Name, string? Path, string Layer, bool Dirty);
    readonly Stack<ParentDocument> parents = new();
    bool switchingDocument;

    void SetEditorEnabled(bool enabled)
    {
        Root.IsHitTestVisible = enabled;
        Menu.IsEnabled = enabled;
    }

    internal async Task OpenContents()
    {
        if (writing || switchingDocument || doc is not int id || SelectedRow is not { Type: "smart", GroupLocked: false } row) return;
        switchingDocument = true;
        try
        {
            SetEditorEnabled(false);
            var result = await engine.Call("openSmartObject", new JsonObject { ["doc"] = id, ["layer"] = row.Id });
            parents.Push(new(id, documentName, documentPath, row.Id, dirty));
            var info = result.Response;
            await SwitchDocument(info.GetProperty("doc").GetInt32(), row.Name, null, info, null, false);
        }
        catch (Exception error) { await Alert(error.Message); }
        finally { switchingDocument = false; SetEditorEnabled(true); }
    }

    async Task CancelContents()
    {
        if (dirty)
        {
            var dialog = new ContentDialog
            {
                Title = Loc.T("SmartObject.Discard"), PrimaryButtonText = Loc.T("Windows.Unsaved.DontSave"),
                CloseButtonText = Loc.T("Common.Cancel"), XamlRoot = Root.XamlRoot,
            };
            if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        }
        await FinishContents(false);
    }

    async Task<bool> FinishContents(bool apply)
    {
        if (switchingDocument || doc is not int child || !parents.TryPeek(out var parent)) return false;
        switchingDocument = true;
        try
        {
            SetEditorEnabled(false);
            var changed = apply && dirty;
            var result = await engine.Call(changed ? "updateSmartObject" : "describe",
                new JsonObject { ["doc"] = parent.Id, ["layer"] = parent.Layer, ["child"] = child });
            parents.Pop();
            _ = engine.Call("close", new JsonObject { ["doc"] = child });
            await SwitchDocument(parent.Id, parent.Name, parent.Path, result.Response, parent.Layer, parent.Dirty || changed);
            return true;
        }
        catch (Exception error) { await Alert(error.Message); return false; }
        finally { switchingDocument = false; SetEditorEnabled(true); }
    }

    async Task SwitchDocument(int id, string name, string? path, JsonElement info, string? selected, bool edited)
    {
        doc = id;
        documentName = name;
        documentPath = path;
        dirty = edited;
        filterTarget = maskTarget = null;
        cloneSource = null;
        ResetCrop();
        pattern = "none";
        thumbnailCache.Clear();
        Info = info;
        Selected = selected ?? Rows.LastOrDefault(r => !r.IsGroup)?.Id;
        ContentsBar.Visibility = parents.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        canvas.Clear();
        ShowInfo();
        await Render();
        canvas.ZoomToFit();
        ShowZoom();
    }
}
