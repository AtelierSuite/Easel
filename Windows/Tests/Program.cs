using System.IO.Compression;
using Easel;

static byte[] Archive(params (string Path, string Text)[] entries)
{
    using var data = new MemoryStream();
    using (var zip = new ZipArchive(data, ZipArchiveMode.Create, true))
        foreach (var (name, text) in entries)
        {
            using var stream = new StreamWriter(zip.CreateEntry(name).Open());
            stream.Write(text);
        }
    return data.ToArray();
}

static void ExpectFailure(Action action)
{
    try { action(); }
    catch (Exception e) when (e is UnauthorizedAccessException or IOException or InvalidDataException or System.Text.Json.JsonException) { return; }
    throw new Exception("Unexpectedly overwrote the document");
}

var temp = Directory.CreateTempSubdirectory("EaselTests");
try
{
    var path = Path.Combine(temp.FullName, "Example.easel");
    var manifest = Path.Combine(path, "Manifest.json");
    var asset = Path.Combine(path, "web-4cb34b0d-d046-46e4-a57e-c5f47b7aa0c9-image.png");
    var unrelated = Path.Combine(path, "Notes.txt");
    const string original = """{"layers":[{"file":"web-4cb34b0d-d046-46e4-a57e-c5f47b7aa0c9-image.png"}]}""";
    const string updated = """{"layers":[{"file":"web-new.png"}]}""";
    File.WriteAllText(path, "");
    DocumentStore.Write(path, Archive(("Manifest.json", original), ("web-4cb34b0d-d046-46e4-a57e-c5f47b7aa0c9-image.png", "old")), true, DocumentStore.Stamp(path));
    var stamp = DocumentStore.Stamp(path);
    File.WriteAllText(unrelated, "preserve me");
    var next = Archive(("Manifest.json", updated), ("web-new.png", "next"));
    ExpectFailure(() => DocumentStore.Write(path, next, true, stamp));
    stamp = DocumentStore.Stamp(path);
    ExpectFailure(() => DocumentStore.Write(path, Archive(("Manifest.json", "{")), true, stamp));
    ExpectFailure(() => DocumentStore.Write(path, Archive(("Manifest.json", updated), ("web-4cb34b0d-d046-46e4-a57e-c5f47b7aa0c9-image.png", "collision")), true, stamp));
    using (File.Open(manifest, FileMode.Open, FileAccess.Read, FileShare.Read))
        ExpectFailure(() => DocumentStore.Write(path, next, true, stamp));
    if (DocumentStore.Stamp(path) != stamp || File.ReadAllText(manifest) != original || File.ReadAllText(asset) != "old") throw new Exception("Original damaged");
    DocumentStore.Write(path, next, true, DocumentStore.Stamp(path));
    if (File.Exists(asset) || File.ReadAllText(Path.Combine(path, "web-new.png")) != "next") throw new Exception("Generation swap failed");
    if (File.ReadAllText(unrelated) != "preserve me" || File.ReadAllText(manifest) != updated) throw new Exception("Package save failed");
    var file = Path.Combine(temp.FullName, "test.psd");
    File.WriteAllText(file, "first");
    stamp = DocumentStore.Stamp(file);
    File.WriteAllText(file, "other");
    ExpectFailure(() => DocumentStore.Write(file, [1], false, stamp));
    if (File.ReadAllText(file) != "other") throw new Exception("External change lost");
    Console.WriteLine("Document tests passed");
}
finally { temp.Delete(true); }
