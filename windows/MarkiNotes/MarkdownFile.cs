using System.Text;

namespace MarkiNotes;

internal sealed class MarkdownFile
{
    private static readonly UTF8Encoding Utf8 = new(false, true);
    private static readonly byte[] Bom = [0xEF, 0xBB, 0xBF];
    private byte[] savedBytes;
    private string savedText;
    private DateTime savedWriteTime;
    private bool hasBom;
    private string lineEnding;

    private MarkdownFile(string path, byte[] bytes)
    {
        Path = path;
        Apply(bytes);
    }

    private void Apply(byte[] bytes)
    {
        savedBytes = bytes;
        savedWriteTime = new FileInfo(Path).LastWriteTimeUtc;
        hasBom = bytes.AsSpan().StartsWith(Bom);
        var text = Utf8.GetString(bytes.AsSpan(hasBom ? Bom.Length : 0));
        lineEnding = text.Contains("\r\n", StringComparison.Ordinal) ? "\r\n" : "\n";
        Text = savedText = text.Replace("\r\n", "\n").Replace('\r', '\n');
    }

    /// <summary>Adopts the version currently on disk without changing the editor token.</summary>
    public void Reload() => Apply(File.ReadAllBytes(Path));

    public string Path { get; private set; }
    public string Token { get; } = Guid.NewGuid().ToString();
    public string Text { get; set; }
    public bool Dirty => Text != savedText;

    public static MarkdownFile Open(string path) => new(path, File.ReadAllBytes(path));

    // The parent directory has already moved; retain the original bytes for conflict checks.
    public void Rebase(string path) => Path = path;

    public void MoveTo(string destination)
    {
        if (HasChangedOnDisk()) throw new IOException("The note changed on disk before it could be moved.");
        File.Move(Path, destination);
        Path = destination;
    }

    /// <summary>Cheap check first: only reads the file when its size or timestamp moved.</summary>
    public bool HasChangedOnDisk(bool verifyBytes = false)
    {
        try
        {
            var file = new FileInfo(Path);
            if (!file.Exists) return true;
            if (!verifyBytes && file.Length == savedBytes.LongLength && file.LastWriteTimeUtc == savedWriteTime) return false;
            var bytes = File.ReadAllBytes(Path);
            if (bytes.AsSpan().SequenceEqual(savedBytes))
            {
                savedWriteTime = file.LastWriteTimeUtc;
                return false;
            }
            return true;
        }
        catch (FileNotFoundException) { return true; }
        catch (DirectoryNotFoundException) { return true; }
    }

    public string SaveRecoveredCopy()
    {
        var directory = System.IO.Path.GetDirectoryName(Path)!;
        var stem = System.IO.Path.GetFileNameWithoutExtension(Path);
        var extension = System.IO.Path.GetExtension(Path);
        var bytes = Encode();
        for (int index = 1; ; index++)
        {
            var suffix = index == 1 ? "" : $" {index}";
            var path = System.IO.Path.Combine(directory, $"{stem} (Recovered){suffix}{extension}");
            FileStream stream;
            try { stream = new(path, FileMode.CreateNew, FileAccess.Write); }
            catch (IOException) when (File.Exists(path)) { continue; }
            try
            {
                using (stream) stream.Write(bytes);
                return path;
            }
            catch
            {
                File.Delete(path);
                throw;
            }
        }
    }

    private byte[] Encode()
    {
        var body = Utf8.GetBytes(Text.Replace("\n", lineEnding));
        return hasBom ? Bom.Concat(body).ToArray() : body;
    }

    public void Save() => Save(verifyBytes: false);

    public void Save(bool verifyBytes)
    {
        if (!Dirty) return;

        var bytes = Encode();
        var temporary = System.IO.Path.Combine(System.IO.Path.GetDirectoryName(Path)!, $".markinotes-{Guid.NewGuid():N}.tmp");
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write))
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            if (HasChangedOnDisk(verifyBytes))
                throw new IOException("The file changed on disk. Your edits are still open in MarkiNotes.");

            File.Replace(temporary, Path, null);
            savedBytes = bytes;
            savedText = Text;
            savedWriteTime = new FileInfo(Path).LastWriteTimeUtc;
        }
        finally
        {
            File.Delete(temporary);
        }
    }
}
