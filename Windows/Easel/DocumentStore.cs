using System.IO.Compression;
using System.Security.Cryptography;
using System.Text.Json;

namespace Easel;

internal static class DocumentStore
{
    public static string Stamp(string path, IReadOnlyCollection<string>? exclude = null)
    {
        if (!Directory.Exists(path) && !File.Exists(path)) return "";
        if (File.Exists(path))
        {
            using var file = File.OpenRead(path);
            return Convert.ToHexString(SHA256.HashData(file));
        }
        return string.Join("\n", Directory.EnumerateFiles(path, "*", SearchOption.AllDirectories).Where(file => exclude?.Contains(file) != true).Order().Select(file =>
        {
            var info = new FileInfo(file);
            return $"{file}:{info.Length}:{info.LastWriteTimeUtc.Ticks}:{Stamp(file)}";
        }));
    }

    public static void Write(string path, byte[] bytes, bool package, string expected)
    {
        if (bytes.Length == 0) throw new InvalidDataException();
        var temporary = path + "." + Guid.NewGuid().ToString("N");
        var backup = temporary + ".bak";
        void Check(IReadOnlyCollection<string>? exclude = null)
        {
            if (expected != Stamp(path, exclude)) throw new IOException(Loc.T("Windows.Conflict"));
        }
        Check();
        try
        {
            if (!package)
            {
                File.WriteAllBytes(temporary, bytes);
                Check();
                File.Move(temporary, path, true);
                return;
            }
            using var zip = new ZipArchive(new MemoryStream(bytes));
            zip.ExtractToDirectory(temporary);
            using var manifest = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(temporary, "Manifest.json")));
            bool folder = Directory.Exists(path);
            if (folder)
            {
                var original = Path.Combine(path, "Manifest.json");
                using var previous = JsonDocument.Parse(File.ReadAllBytes(original));
                var oldFiles = new HashSet<string>();
                foreach (var list in new[] { "layers", "patterns", "groupMasks" })
                    if (previous.RootElement.TryGetProperty(list, out var entries) && entries.ValueKind == JsonValueKind.Array)
                        foreach (var entry in entries.EnumerateArray())
                            foreach (var field in entry.EnumerateObject())
                                if (field.Name is "file" or "maskFile" or "filterMaskFile" or "smartFile" or "photoshopFile"
                                    && field.Value.ValueKind == JsonValueKind.String && field.Value.GetString() is { } name
                                    && Path.GetFileName(name) == name && name.Length > 41 && name.StartsWith("web-", StringComparison.Ordinal)
                                    && Guid.TryParseExact(name.AsSpan(4, 36), "D", out _) && name[40] == '-')
                                    oldFiles.Add(name);
                var added = new List<string>();
                try
                {
                    foreach (var file in Directory.EnumerateFiles(temporary))
                    {
                        var name = Path.GetFileName(file);
                        if (name is "Manifest.json" or "Thumbnail.png") continue;
                        if (!name.StartsWith("web-", StringComparison.Ordinal)) throw new InvalidDataException();
                        var target = Path.Combine(path, name);
                        File.Move(file, target);
                        added.Add(target);
                    }
                    Check(added);
                    File.Move(Path.Combine(temporary, "Manifest.json"), original, true);
                }
                catch
                {
                    foreach (var file in added) File.Delete(file);
                    throw;
                }
                try
                {
                    var preview = Path.Combine(temporary, "Thumbnail.png");
                    if (File.Exists(preview)) File.Move(preview, Path.Combine(path, "Thumbnail.png"), true);
                    foreach (var old in oldFiles) File.Delete(Path.Combine(path, old));
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
                return;
            }
            Check();
            if (File.Exists(path)) File.Move(path, backup);
            try { Directory.Move(temporary, path); }
            catch
            {
                if (File.Exists(backup)) File.Move(backup, path);
                throw;
            }
            File.Delete(backup);
        }
        finally
        {
            if (Directory.Exists(temporary)) Directory.Delete(temporary, true);
            else File.Delete(temporary);
        }
    }
}
