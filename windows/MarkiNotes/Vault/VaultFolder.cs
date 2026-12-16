using System.Text.Json;
using System.Text.RegularExpressions;
using System.Collections.Concurrent;

namespace MarkiNotes;

internal sealed partial class VaultFolder : IDisposable
{
    private readonly FileSystemWatcher? watcher;
    private int refresh = 1;
    private readonly ConcurrentDictionary<string, (DateTime Modified, long Length, string[] Aliases)> aliasCache = new(StringComparer.OrdinalIgnoreCase);
    private readonly ConcurrentDictionary<string, (DateTime Modified, long Length, string Text)> excerpts = new(StringComparer.OrdinalIgnoreCase);
    private readonly object contentLock = new();
    private readonly Dictionary<string, LinkedListNode<CachedNote>> contentCache = new(StringComparer.OrdinalIgnoreCase);
    private readonly LinkedList<CachedNote> contentOrder = new();
    private const long MaxCachedNoteBytes = 1_000_000;
    private const long MaxCacheCharacters = 32 * 1024 * 1024;
    private long cachedCharacters;

    public VaultFolder(string root)
    {
        Root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        if (!Directory.Exists(Root)) throw new DirectoryNotFoundException(Root);
        try
        {
            watcher = new FileSystemWatcher(Root) { IncludeSubdirectories = true };
            watcher.Changed += (_, _) => Invalidate();
            watcher.Created += (_, _) => Invalidate();
            watcher.Deleted += (_, _) => Invalidate();
            watcher.Renamed += (_, _) => Invalidate();
            watcher.Error += (_, _) => Invalidate();
            watcher.EnableRaisingEvents = true;
        }
        catch (IOException)
        {
            watcher?.Dispose();
            watcher = null;
        }
    }

    public string Root { get; }
    public bool AlwaysUpdateLinks => ReadSettings().AlwaysUpdateLinks == true;
    public bool UsesLocalTrash => ReadSettings().TrashOption == "local";
    /// <summary>True when file watching is unavailable and the caller must poll.</summary>
    public bool NeedsPolling => watcher is null;

    public void Invalidate() => Interlocked.Exchange(ref refresh, 1);
    public bool TakeRefresh() => Interlocked.Exchange(ref refresh, 0) != 0;
    public void Dispose() => watcher?.Dispose();

    public Snapshot Scan()
    {
        var settings = ReadSettings();
        var folders = new List<string>();
        var notes = new List<Entry>();
        var assets = new List<string>();
        ReadDirectory(Root);
        var present = notes.Select(note => note.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var path in aliasCache.Keys)
            if (!present.Contains(path)) aliasCache.TryRemove(path, out _);
        foreach (var path in excerpts.Keys)
            if (!present.Contains(path)) excerpts.TryRemove(path, out _);
        lock (contentLock)
            foreach (var path in contentCache.Keys.Where(path => !present.Contains(path)).ToArray())
                RemoveContent(contentCache[path]);
        folders.Sort(StringComparer.OrdinalIgnoreCase);
        return new(folders, notes, assets);

        void ReadDirectory(string directory)
        {
            var options = new EnumerationOptions { IgnoreInaccessible = true, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System };
            foreach (var item in new DirectoryInfo(directory).EnumerateFileSystemInfos("*", options))
            {
                var relative = Path.GetRelativePath(Root, item.FullName).Replace('\\', '/');
                if (item.Name.StartsWith('.') || settings.Excludes(relative)) continue;
                var attributes = item.Attributes;
                var offline = (attributes & (FileAttributes.Offline | (FileAttributes)0x400000)) != 0;
                if (attributes.HasFlag(FileAttributes.ReparsePoint) && item.LinkTarget is not null) continue;
                if (item is DirectoryInfo)
                {
                    if (attributes.HasFlag(FileAttributes.ReparsePoint)) continue;
                    folders.Add(relative);
                    ReadDirectory(item.FullName);
                }
                else if (item.Extension.Equals(".md", StringComparison.OrdinalIgnoreCase) ||
                         item.Extension.Equals(".markdown", StringComparison.OrdinalIgnoreCase))
                {
                    var entry = new Entry(relative, item.FullName, item.LastWriteTimeUtc, offline, ((FileInfo)item).Length);
                    notes.Add(entry);
                    if (!offline) Prime(entry);
                }
                else assets.Add(item.FullName);
            }
        }
    }

    public string CreateNote(string? folder, string? currentNoteFolder = null)
    {
        var settings = ReadSettings();
        var relative = settings.NewFileLocation switch
        {
            "root" => null,
            "folder" => settings.NewFileFolderPath,
            "current" => currentNoteFolder ?? folder,
            _ => folder
        };
        return CreateUntitledNote(Directory.CreateDirectory(CheckedFolder(relative)).FullName);
    }

    public string CreateNoteIn(string folder) => CreateUntitledNote(VerifyFolder(folder));

    public string DuplicateNote(string path)
    {
        VerifyNotePath(path);
        var contents = File.ReadAllBytes(path);
        var directory = Path.GetDirectoryName(path)!;
        var title = Path.GetFileNameWithoutExtension(path) + " copy";
        for (int suffix = 1; ; suffix++)
        {
            var name = suffix == 1 ? $"{title}.md" : $"{title} {suffix}.md";
            var destination = Path.Combine(directory, name);
            FileStream copy;
            try { copy = new FileStream(destination, FileMode.CreateNew, FileAccess.Write); }
            catch (IOException) when (File.Exists(destination) || Directory.Exists(destination)) { continue; }
            try
            {
                using (copy) copy.Write(contents);
            }
            catch
            {
                try { File.Delete(destination); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
                throw;
            }
            Invalidate();
            return destination;
        }
    }

    private string CreateUntitledNote(string directory)
    {
        for (int suffix = 1; ; suffix++)
        {
            var name = suffix == 1 ? "Untitled.md" : $"Untitled {suffix}.md";
            var path = Path.Combine(directory, name);
            try
            {
                using var stream = new FileStream(path, FileMode.CreateNew);
                Invalidate();
                return path;
            }
            catch (IOException) when (File.Exists(path)) { }
        }
    }

    public void CreateFolder(string? folder, string name)
    {
        ValidateComponent(name);
        if (folder is not null) VerifyFolder(folder);
        var relative = folder is null ? name : $"{folder}/{name}";
        var directory = CheckedFolder(relative);
        if (Directory.Exists(directory)) throw new IOException("That folder already exists.");
        Directory.CreateDirectory(directory);
        Invalidate();
    }

    public string VerifyFolder(string? relative)
    {
        var path = CheckedFolder(relative);
        if (relative is null) return path;
        var settings = ReadSettings();
        var parent = path;
        while (!parent.Equals(Root, StringComparison.OrdinalIgnoreCase))
        {
            const FileAttributes mask = FileAttributes.Directory | FileAttributes.Hidden |
                FileAttributes.System | FileAttributes.ReparsePoint;
            if ((File.GetAttributes(parent) & mask) != FileAttributes.Directory ||
                settings.Excludes(Path.GetRelativePath(Root, parent).Replace('\\', '/')))
                throw new IOException("The path does not point to a managed vault folder.");
            parent = Path.GetDirectoryName(parent)!;
        }
        return path;
    }

    internal static bool InSubtree(string path, string folder) =>
        path.Equals(folder, StringComparison.OrdinalIgnoreCase) ||
        path.StartsWith(folder + "/", StringComparison.OrdinalIgnoreCase);

    public string FolderDestination(string source, string? parent, string name)
    {
        ValidateComponent(name);
        VerifyFolder(source);
        var relative = parent is null ? name : $"{parent}/{name}";
        if (parent is not null && InSubtree(parent, source))
            throw new IOException("A folder cannot be moved into itself or its descendants.");
        VerifyFolder(parent);
        var destination = CheckedFolder(relative);
        if (!source.Equals(relative, StringComparison.OrdinalIgnoreCase) &&
            (File.Exists(destination) || Directory.Exists(destination)))
            throw new IOException("A file or folder already exists at the destination.");
        return destination;
    }

    public void MoveFolder(string source, string? parent, string name)
    {
        var destination = FolderDestination(source, parent, name);
        var original = VerifyFolder(source);
        if (original == destination) return;
        Directory.Move(original, destination);
        Invalidate();
    }

    public VaultLinks Index(Snapshot snapshot, string? editedPath = null, string? editedText = null) =>
        new(Root, snapshot.Notes.ToDictionary(note => note.Path,
            note => editedText is not null && StringComparer.OrdinalIgnoreCase.Equals(note.Path, editedPath)
                ? VaultLinks.ReadAliases(editedText) : AliasesFromDisk(note),
            StringComparer.OrdinalIgnoreCase), snapshot.Assets);

    // Index online-only notes by name without opening their content.
    private string[] AliasesFromDisk(Entry note)
    {
        if (note.Offline) return [];
        if (aliasCache.TryGetValue(note.Path, out var cached) && cached.Modified == note.Modified &&
            cached.Length == note.Length) return cached.Aliases;
        Prime(note);
        return aliasCache.TryGetValue(note.Path, out cached) && cached.Modified == note.Modified &&
            cached.Length == note.Length ? cached.Aliases : [];
    }

    public string NoteDestination(string? folder, string name, string extension = ".md")
    {
        if (name.Length == 0 || name.Contains('/') || name.Contains('\\')) throw new IOException("Enter a single note name.");
        if (!VaultLinks.IsMarkdown(name)) name += extension;
        ValidateComponent(name);
        var directory = CheckedFolder(folder);
        var path = Path.Combine(directory, name);
        if (ReadSettings().Excludes(Path.GetRelativePath(Root, path).Replace('\\', '/')))
            throw new IOException("That note is excluded by the vault settings.");
        return path;
    }

    public string CreateLinkedNote(string link, string? currentFolder)
    {
        var settings = ReadSettings();
        var address = link.TrimStart('/');
        if (address.Length == 0 || link.StartsWith("//")) throw new IOException("Invalid link destination.");
        var folder = settings.NewFileLocation switch
        {
            "root" => null,
            "folder" => settings.NewFileFolderPath,
            _ => currentFolder
        };
        var name = address;
        if (address.Contains('/') || link.StartsWith('/'))
        {
            var index = address.LastIndexOf('/');
            name = address[(index + 1)..];
            var prefix = index == -1 ? "" : address[..index];
            if (address.StartsWith("./") || address.StartsWith("../"))
            {
                if (prefix.IndexOfAny(['\\', ':']) >= 0) throw new IOException("Invalid link destination.");
                var absolute = Path.GetFullPath(prefix, CheckedFolder(currentFolder));
                prefix = Path.GetRelativePath(Root, absolute).Replace('\\', '/');
                if (prefix == ".") prefix = "";
            }
            folder = prefix;
        }
        var path = NoteDestination(folder, name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        using var stream = new FileStream(path, FileMode.CreateNew);
        Invalidate();
        return path;
    }

    public void VerifyNotePath(string path) => VerifyVaultFile(path);

    public void VerifyVaultFile(string path)
    {
        var relative = Path.GetRelativePath(Root, path).Replace('\\', '/');
        var index = relative.LastIndexOf('/');
        CheckedFolder(index < 0 ? null : relative[..index]);
        var attributes = File.GetAttributes(path);
        if (attributes.HasFlag(FileAttributes.Directory) ||
            (attributes.HasFlag(FileAttributes.ReparsePoint) && new FileInfo(path).LinkTarget is not null))
            throw new IOException("The path does not point to a regular vault file.");
    }

    public string Excerpt(Entry entry, string? edited)
    {
        if (edited is not null) return Preview(edited);
        if (entry.Offline) return "Online only";
        if (excerpts.TryGetValue(entry.Path, out var cached) && cached.Modified == entry.Modified &&
            cached.Length == entry.Length) return cached.Text;
        Prime(entry);
        return excerpts.TryGetValue(entry.Path, out cached) && cached.Modified == entry.Modified &&
            cached.Length == entry.Length ? cached.Text : "";
    }

    private static string Preview(string text)
    {
        var lines = new List<string>(3);
        using var reader = new StringReader(text);
        for (var index = 0; index < 3 && reader.ReadLine() is { } line; index++)
            lines.Add(line.Trim(' ', '\t', '#'));
        var joined = string.Join(' ', lines).Trim();
        return joined.Length > 100 ? joined[..100] + "…" : joined;
    }

    /// <summary>
    /// Note text for searching. Cached by path and modified time; very large notes are not cached.
    /// </summary>
    public string? Content(Entry entry, string? edited, bool allowLarge = false)
    {
        if (edited is not null) return edited;
        if (entry.Offline) return null;
        lock (contentLock)
            if (contentCache.TryGetValue(entry.Path, out var cached) &&
                cached.Value.Modified == entry.Modified && cached.Value.Length == entry.Length)
                return cached.Value.Text;
        try
        {
            var file = new FileInfo(entry.Path);
            if ((file.Attributes & (FileAttributes.Offline | (FileAttributes)0x400000)) != 0) return null;
            var cacheable = file.Length <= MaxCachedNoteBytes;
            if (!cacheable && !allowLarge) return null;
            var content = File.ReadAllText(entry.Path);
            if (!cacheable) return content;
            lock (contentLock)
            {
                if (contentCache.TryGetValue(entry.Path, out var old)) RemoveContent(old);
                contentCache[entry.Path] = contentOrder.AddLast(new CachedNote(entry.Path, entry.Modified, entry.Length, content));
                cachedCharacters += content.Length;
                while (cachedCharacters > MaxCacheCharacters && contentOrder.First is { } oldest)
                    RemoveContent(oldest);
            }
            return content;
        }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    private void RemoveContent(LinkedListNode<CachedNote> node)
    {
        contentOrder.Remove(node);
        contentCache.Remove(node.Value.Path);
        cachedCharacters -= node.Value.Text.Length;
    }

    private sealed record CachedNote(string Path, DateTime Modified, long Length, string Text);

    public void MoveToLocalTrash(string path, bool directory = false)
    {
        if (directory)
        {
            var relative = Path.GetRelativePath(Root, path).Replace('\\', '/');
            VerifyFolder(relative);
        }
        else VerifyNotePath(path);
        var trash = Path.Combine(Root, ".trash");
        Directory.CreateDirectory(trash);
        if (File.GetAttributes(trash).HasFlag(FileAttributes.ReparsePoint))
            throw new IOException("Cannot use a linked vault trash folder.");
        for (var index = 1; ; index++)
        {
            var name = index == 1 ? Path.GetFileName(path) :
                directory ? $"{Path.GetFileName(path)} {index}" :
                $"{Path.GetFileNameWithoutExtension(path)} {index}{Path.GetExtension(path)}";
            var target = Path.Combine(trash, name);
            try
            {
                if (directory) Directory.Move(path, target);
                else File.Move(path, target);
                break;
            }
            catch (IOException) when (File.Exists(target) || Directory.Exists(target)) { }
        }
        Invalidate();
    }

    /// <summary>
    /// Reads a changed note once so its aliases and preview are ready for the next refresh.
    /// </summary>
    private void Prime(Entry entry)
    {
        var (path, modified) = (entry.Path, entry.Modified);
        if (aliasCache.TryGetValue(path, out var aliases) && aliases.Modified == modified && aliases.Length == entry.Length &&
            excerpts.TryGetValue(path, out var excerpt) && excerpt.Modified == modified && excerpt.Length == entry.Length) return;
        if (Content(entry, null, allowLarge: true) is not { } text) return;
        excerpts[path] = (modified, entry.Length, Preview(text));
        aliasCache[path] = (modified, entry.Length, VaultLinks.ReadAliases(text));
    }

    private string CheckedFolder(string? relative)
    {
        if (string.IsNullOrEmpty(relative)) return Root;
        var path = Root;
        foreach (var part in relative.Split('/'))
        {
            ValidateComponent(part);
            path = Path.Combine(path, part);
            if (new DirectoryInfo(path).Exists && File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint))
                throw new IOException("Cannot create files through a linked folder.");
        }
        if (ReadSettings().Excludes(relative)) throw new IOException("That folder is excluded by the vault settings.");
        return path;
    }

    private static void ValidateComponent(string part)
    {
        if (part.Length == 0 || part.StartsWith('.') || part.EndsWith('.') || part.EndsWith(' ') ||
            part.IndexOfAny(Path.GetInvalidFileNameChars()) != -1 ||
            Regex.IsMatch(part.Split('.')[0].TrimEnd(), @"^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])$", RegexOptions.IgnoreCase))
            throw new IOException($"Invalid vault filename: {part}");
    }

    private Settings ReadSettings()
    {
        var folder = new DirectoryInfo(Path.Combine(Root, ".obsidian"));
        var file = new FileInfo(Path.Combine(folder.FullName, "app.json"));
        if (!file.Exists || folder.Attributes.HasFlag(FileAttributes.ReparsePoint) ||
            file.Attributes.HasFlag(FileAttributes.ReparsePoint)) return new();
        try
        {
            return JsonSerializer.Deserialize<Settings>(File.ReadAllText(file.FullName),
                new JsonSerializerOptions { PropertyNameCaseInsensitive = true }) ?? new();
        }
        catch (JsonException) { return new(); }
    }

    internal sealed record Entry(string Relative, string Path, DateTime Modified, bool Offline, long Length = 0)
    {
        public string? Folder => Relative.Contains('/') ? Relative[..Relative.LastIndexOf('/')] : null;
    }

    internal sealed record Snapshot(IReadOnlyList<string> Folders, IReadOnlyList<Entry> Notes, IReadOnlyList<string> Assets);

    /// <summary>A note and its preview from the latest scan.</summary>
    internal sealed record Match(Entry Entry, string Excerpt);

    private sealed record Settings(string? NewFileLocation = null, string? NewFileFolderPath = null,
        string[]? UserIgnoreFilters = null, bool? AlwaysUpdateLinks = null, string? TrashOption = null,
        string? AttachmentFolderPath = null, bool? UseMarkdownLinks = null, string? NewLinkFormat = null)
    {
        public bool Excludes(string path)
        {
            foreach (var filter in UserIgnoreFilters ?? [])
            {
                if (string.IsNullOrWhiteSpace(filter)) continue;
                if (filter.Length > 2 && filter.StartsWith('/') && filter.EndsWith('/'))
                {
                    try
                    {
                        if (Regex.IsMatch(path, filter[1..^1], RegexOptions.None, TimeSpan.FromMilliseconds(50))) return true;
                    }
                    catch (ArgumentException) { }
                    catch (RegexMatchTimeoutException) { }
                }
                else
                {
                    var prefix = filter.Trim('/');
                    if (path.Equals(prefix, StringComparison.OrdinalIgnoreCase) ||
                        path.StartsWith(prefix + "/", StringComparison.OrdinalIgnoreCase)) return true;
                }
            }
            return false;
        }
    }
}
