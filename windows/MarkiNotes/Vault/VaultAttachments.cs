namespace MarkiNotes;

internal sealed partial class VaultFolder
{
    internal sealed record ImportedAttachment(string FullPath, string Name, string Path, bool Embed);

    public ImportedAttachment ImportAttachment(string source, string note, VaultLinks? index)
    {
        var name = Path.GetFileName(source);
        ValidateComponent(name);
        var settings = ReadSettings();
        var relative = Path.GetRelativePath(Root, source);
        if (!Path.IsPathRooted(relative) && relative != ".." && !relative.StartsWith(".." + Path.DirectorySeparatorChar)
            && !settings.Excludes(relative.Replace('\\', '/')))
        {
            VerifyVaultFile(source);
            return Describe(source, note, settings, index);
        }

        using var input = File.OpenRead(source);
        return WriteAttachment(name, input, note, settings, index);
    }

    public ImportedAttachment SaveClipboardImage(string mime, string payload, string note, VaultLinks? index)
    {
        var extension = mime switch
        {
            "image/png" => ".png", "image/jpeg" => ".jpg", "image/gif" => ".gif", "image/webp" => ".webp",
            _ => throw new IOException("Unsupported clipboard image format.")
        };
        if (payload.Length == 0 || payload.Length >= 20_000_000) throw new IOException("The clipboard image is too large.");
        using var bytes = new MemoryStream(Convert.FromBase64String(payload));
        return WriteAttachment($"Pasted image {DateTime.Now:yyyyMMddHHmmss}{extension}", bytes, note, ReadSettings(), index);
    }

    private ImportedAttachment WriteAttachment(string name, Stream input, string note, Settings settings, VaultLinks? index)
    {
        var preference = settings.AttachmentFolderPath ?? "attachments";
        var noteFolder = Path.GetRelativePath(Root, Path.GetDirectoryName(note)!).Replace('\\', '/');
        var relative = preference switch
        {
            "" or "/" => "",
            "." or "./" => noteFolder == "." ? "" : noteFolder,
            _ when preference.StartsWith("./") => noteFolder == "." ? preference[2..] : $"{noteFolder}/{preference[2..]}",
            _ => preference
        };
        var directory = CheckedFolder(relative);
        Directory.CreateDirectory(directory);
        for (var suffix = 0; ; suffix++)
        {
            var unique = suffix == 0 ? name : $"{Path.GetFileNameWithoutExtension(name)} {suffix}{Path.GetExtension(name)}";
            var target = Path.Combine(directory, unique);
            var targetRelative = Path.GetRelativePath(Root, target).Replace('\\', '/');
            if (settings.Excludes(targetRelative)) throw new IOException("The attachment is excluded by the vault settings.");
            var attachment = Describe(target, note, settings, index);
            FileStream output;
            try { output = new FileStream(target, FileMode.CreateNew, FileAccess.Write, FileShare.None); }
            catch (IOException) when (File.Exists(target) || Directory.Exists(target)) { continue; }
            try
            {
                using (output) input.CopyTo(output);
                Invalidate();
                return attachment;
            }
            catch
            {
                File.Delete(target);
                throw;
            }
        }
    }

    private ImportedAttachment Describe(string file, string note, Settings settings, VaultLinks? index)
    {
        var name = Path.GetFileName(file);
        var full = Path.GetRelativePath(Root, file).Replace('\\', '/');
        var folder = Path.GetDirectoryName(note)!;
        var wiki = settings.UseMarkdownLinks == false && full.IndexOfAny(['#', '%', '[', ']', '|']) < 0;
        var relative = Path.GetRelativePath(folder, file).Replace('\\', '/');
        var path = settings.NewLinkFormat switch
        {
            "absolute" => "/" + full,
            "shortest" when wiki && index?.CanUseShortAttachmentName(file) == true => name,
            "shortest" => "/" + full,
            _ => wiki && !relative.StartsWith("../", StringComparison.Ordinal) ? "./" + relative : relative
        };
        path = wiki ? $"[[{path}]]" : string.Join('/', path.Split('/').Select(Uri.EscapeDataString));
        var mime = AttachmentMime.Find(file);
        return new(file, name, path, AttachmentMime.IsMedia(mime) || mime == "application/pdf");
    }
}

internal static class AttachmentMime
{
    public static bool IsMedia(string mime) => mime.StartsWith("image/", StringComparison.Ordinal) ||
        mime.StartsWith("audio/", StringComparison.Ordinal) || mime.StartsWith("video/", StringComparison.Ordinal);

    public static string Find(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".png" => "image/png", ".jpg" or ".jpeg" => "image/jpeg", ".gif" => "image/gif",
        ".webp" => "image/webp", ".svg" => "image/svg+xml", ".bmp" => "image/bmp",
        ".avif" => "image/avif", ".ico" => "image/x-icon",
        ".mp3" => "audio/mpeg", ".wav" => "audio/wav", ".m4a" => "audio/mp4", ".aac" => "audio/aac",
        ".ogg" or ".oga" or ".opus" => "audio/ogg", ".flac" => "audio/flac",
        ".mp4" or ".m4v" => "video/mp4", ".webm" => "video/webm", ".mov" => "video/quicktime", ".ogv" => "video/ogg",
        ".pdf" => "application/pdf", ".txt" => "text/plain", ".csv" => "text/csv",
        ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        ".xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        ".pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        _ => "application/octet-stream"
    };
}
