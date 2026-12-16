using System.Text.RegularExpressions;

namespace MarkiNotes;

internal sealed class VaultLinks
{
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;
    private readonly string root;
    private readonly Dictionary<string, string> paths;
    private readonly ILookup<string, string> names;
    private readonly ILookup<string, string> aliases;
    private readonly IReadOnlyDictionary<string, string[]> noteAliases;
    private readonly string[] assets;

    public VaultLinks(string root, IReadOnlyDictionary<string, string[]> notes, IEnumerable<string> assets)
    {
        this.root = root;
        noteAliases = notes;
        this.assets = assets.ToArray();
        paths = notes.Keys.Concat(this.assets).Distinct(Paths).ToDictionary(path => path, Paths);
        names = paths.Keys.ToLookup(path => Path.GetFileName(path), Paths);
        aliases = notes.SelectMany(note => note.Value.Distinct(Paths).Select(alias => (alias, note.Key)))
            .ToLookup(item => item.alias, item => item.Key, Paths);
    }

    public string[] Completions => noteAliases.Keys.Select(path => WithoutExtension(Relative(path)))
        .Concat(aliases.Where(group => group.Count() == 1 && group.Key.IndexOfAny(['#', '|', '[', ']', '/']) < 0)
            .Select(group => group.Key)).Distinct(Paths).Order(Paths).ToArray();

    public VaultLinks Relocated(IReadOnlyDictionary<string, string> moved) => new(root,
        noteAliases.ToDictionary(pair => moved.GetValueOrDefault(pair.Key, pair.Key), pair => pair.Value, Paths),
        assets.Select(path => moved.GetValueOrDefault(path, path)));

    public string Relative(string path) => Path.GetRelativePath(root, path).Replace('\\', '/');
    public bool IsNote(string path) => noteAliases.ContainsKey(path);

    public VaultLinks WithAttachments(IEnumerable<string> paths) => new(root, noteAliases, assets.Concat(paths).Distinct(Paths));
    public bool CanUseShortAttachmentName(string path) =>
        names[Path.GetFileName(path)].All(match => Paths.Equals(match, path));

    public string? Resolve(string path, bool wiki, string folder)
    {
        if (path.Length == 0 || path.StartsWith("//") || path.IndexOfAny(['\\', ':', '\0']) >= 0) return null;
        var address = path.TrimStart('/');
        var explicitRelative = address.StartsWith("./") || address.StartsWith("../");
        var bases = path.StartsWith('/') ? new[] { root } :
            explicitRelative ? [folder] : wiki ? [root, folder] : [folder, root];
        var candidates = IsMarkdown(path) ? new[] { address } : [address, address + ".md", address + ".markdown"];
        try
        {
            foreach (var basis in bases)
                foreach (var candidate in candidates)
                    if (paths.TryGetValue(Path.GetFullPath(candidate, basis), out var match)) return match;
        }
        catch (ArgumentException) { return null; }
        if (!wiki || path.Contains('/')) return null;
        foreach (var candidate in candidates)
        {
            var matches = names[candidate].ToArray();
            if (matches.Length == 1) return matches[0];
            if (matches.Length > 1) return UniqueLocal(matches, folder);
        }
        var aliasMatches = aliases[WithoutExtension(path)].ToArray();
        return aliasMatches.Length == 1 ? aliasMatches[0] : UniqueLocal(aliasMatches, folder);
    }

    public bool IsAmbiguous(string path) => !path.Contains('/') &&
        (names[path].Skip(1).Any() || names[path + ".md"].Skip(1).Any() ||
         names[path + ".markdown"].Skip(1).Any() || aliases[WithoutExtension(path)].Skip(1).Any());

    public static bool IsMarkdown(string path) => path.EndsWith(".md", StringComparison.OrdinalIgnoreCase) ||
        path.EndsWith(".markdown", StringComparison.OrdinalIgnoreCase);

    public static string WithoutExtension(string path) =>
        IsMarkdown(path) ? path[..^Path.GetExtension(path).Length] : path;

    public static (string Path, string Fragment) ParseTarget(string target, bool wiki)
    {
        var value = wiki ? Uri.UnescapeDataString(target[5..]) : target;
        var parts = value.Split('#', 2);
        return (wiki ? parts[0] : Uri.UnescapeDataString(parts[0]),
            parts.Length == 1 ? "" : wiki ? parts[1] : Uri.UnescapeDataString(parts[1]));
    }

    public static string[] ReadAliases(string text)
    {
        using var lines = new StringReader(text);
        if (lines.ReadLine() != "---") return [];
        var header = new List<string>();
        string? line;
        while ((line = lines.ReadLine()) is not null && line != "---") header.Add(line);
        if (line != "---") return [];
        var index = header.FindIndex(value => value.StartsWith("aliases:", StringComparison.Ordinal));
        if (index < 0) return [];
        var inline = header[index][8..].Trim();
        var values = inline.Length == 0
            ? header.Skip(index + 1).Select(value => value.TrimStart())
                .TakeWhile(value => value.StartsWith("- ")).Select(value => value[2..])
            : inline.StartsWith('[') && inline.EndsWith(']')
                ? Regex.Matches(inline[1..^1], """(?:'[^']*'|"[^"]*"|[^,'"])+""").Select(match => match.Value)
                : [inline];
        return values.Select(value => value.Trim().Trim('"', '\'')).Where(value => value.Length != 0).ToArray();
    }

    private static string? UniqueLocal(IEnumerable<string> matches, string folder)
    {
        var local = matches.Where(path => Paths.Equals(Path.GetDirectoryName(path), folder)).Take(2).ToArray();
        return local.Length == 1 ? local[0] : null;
    }
}
