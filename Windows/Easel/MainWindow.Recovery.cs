using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Easel;

public sealed partial class MainWindow
{
    static readonly string storage = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "AtelierSuite", "Easel");
    static readonly string recentFile = Path.Combine(storage, "Recent.txt");
    readonly MenuFlyoutSubItem recent = new() { Text = Loc.T("Menu.OpenRecent") };
    readonly string recoveryFile = Path.Combine(storage, $"{Environment.ProcessId}-{Guid.NewGuid():N}.recovery");
    readonly DispatcherTimer autosave = new() { Interval = TimeSpan.FromSeconds(45) };
    int recoveryGeneration;
    bool snapshotting;

    MenuFlyoutSubItem RecentMenu()
    {
        Remember(null);
        return recent;
    }

    void Remember(string? path)
    {
        try
        {
            Directory.CreateDirectory(storage);
            var files = File.Exists(recentFile) ? File.ReadAllLines(recentFile).ToList() : [];
            if (path != null) files.Insert(0, path);
            files.RemoveAll(file => !File.Exists(file) && !Directory.Exists(file));
            files = files.Distinct(StringComparer.OrdinalIgnoreCase).Take(10).ToList();
            recent.Items.Clear();
            foreach (var file in files)
                recent.Items.Add(Item(file, () => _ = ConfirmDiscard(() => Open(file))));
            recent.IsEnabled = files.Count != 0;
            recent.Items.Add(Item(Loc.T("Menu.ClearRecent"), async () =>
            {
                try { File.Delete(recentFile); Remember(null); }
                catch (Exception error) { await Alert(error.Message); }
            }));
            if (path != null) File.WriteAllLines(recentFile, files);
        }
        catch (Exception error) { System.Diagnostics.Debug.WriteLine(error); }
    }

    void EnableRecovery()
    {
        autosave.Tick += async (_, _) =>
        {
            if (snapshotting || writing || switchingDocument || doc == null || !dirty && !parents.Any(p => p.Dirty)) return;
            var generation = recoveryGeneration;
            snapshotting = true;
            try
            {
                var stack = new JsonArray();
                foreach (var parent in parents) stack.Add(new JsonObject { ["doc"] = parent.Id, ["layer"] = parent.Layer });
                var data = await engine.Call("export", new JsonObject { ["doc"] = doc, ["format"] = "easel", ["snapshot"] = true, ["parents"] = stack });
                if (data.Payload == null || generation != recoveryGeneration) return;
                await File.WriteAllBytesAsync(recoveryFile + ".tmp", data.Payload);
                if (generation == recoveryGeneration && (dirty || parents.Any(p => p.Dirty))) File.Move(recoveryFile + ".tmp", recoveryFile, true);
                else File.Delete(recoveryFile + ".tmp");
            }
            catch (Exception error) { System.Diagnostics.Debug.WriteLine(error); }
            finally { snapshotting = false; }
        };
        autosave.Start();
        Closed += (_, _) => autosave.Stop();
    }

    void ClearRecovery()
    {
        recoveryGeneration++;
        try { File.Delete(recoveryFile); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    async Task<bool> Recover()
    {
        try
        {
            if (!Directory.Exists(storage)) return false;
            foreach (var path in Directory.GetFiles(storage, "*.recovery").OrderByDescending(File.GetLastWriteTimeUtc))
            {
                if (!int.TryParse(Path.GetFileName(path).Split('-')[0], out var pid)) continue;
                try
                {
                    using var process = System.Diagnostics.Process.GetProcessById(pid);
                    if (process.StartTime.ToUniversalTime() <= File.GetLastWriteTimeUtc(path)) continue;
                }
                catch (ArgumentException) { }
                if (!await Confirm(Loc.T("Web.Recovery"), File.GetLastWriteTime(path).ToString("g"), Loc.T("Menu.Open"))) continue;
                var bytes = await File.ReadAllBytesAsync(path);
                await Load(() => engine.Call("open", new JsonObject { ["name"] = "Recovered.easel" }, bytes),
                    Loc.T("Web.Recovery"), null, recovery: true);
                if (!recovered) continue;
                File.Move(path, recoveryFile);
                return true;
            }
        }
        catch (Exception error) { await Alert(error.Message); }
        return recovered;
    }
}
