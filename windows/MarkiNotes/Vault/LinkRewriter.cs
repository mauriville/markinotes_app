using System.Text.RegularExpressions;

namespace MarkiNotes;

internal sealed class LinkRewriter(VaultLinks before, IReadOnlyDictionary<string, string> pathsMoved)
{
    private readonly VaultLinks after = before.Relocated(pathsMoved);
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;

    public LinkRewriter(VaultLinks before, string source, string destination)
        : this(before, new Dictionary<string, string>(Paths) { [source] = destination }) { }

    // Consume code and comments before matching links inside them.
    private static readonly Regex Tokens = new("""
        ^[\x20\t]*(?:>[\x20\t]*)*(?:(?:[-+*]|\d+[.)])[\x20\t]+)?(?<fence>`{3,}|~{3,})[^\r\n]*(?:\r?\n|\z)
          (?s:.*?)(?:^[\x20\t]*(?:>[\x20\t]*)*\k<fence>[`~]*[\x20\t]*(?=\r?$)|\z)
        | ^(?:\x20{4}|\t)[^\r\n]*
        | <!-- (?s:.*?) (?:-->|\z)
        | %% (?s:.*?) (?:%%|\z)
        | (?<!`)(?<ticks>`+)(?!`)(?s:.*?) (?<!`)\k<ticks>(?!`)
        | (?<!\\) \[\[ (?<wiki>[^\]\r\n]+) \]\]
        | (?<!\\) \[(?:\\.|[^\]\\\r\n])*\]\(
          [\x20\t]* (?:<(?<angle>[^>\r\n]+)>|(?<plain>(?:\\.|[^\s()\\]|\([^()\r\n]*\))+))
          (?:[\x20\t]+(?:"[^"\r\n]*"|'[^'\r\n]*'|\([^)\r\n]*\)))?[\x20\t]*\)
        """, RegexOptions.Multiline | RegexOptions.IgnorePatternWhitespace, TimeSpan.FromSeconds(2));

    public (string Text, int Count) Rewrite(string text, string note)
    {
        if (!text.Contains('[')) return (text, 0);
        var count = 0;
        var previousFolder = Path.GetDirectoryName(note)!;
        var folder = Path.GetDirectoryName(pathsMoved.GetValueOrDefault(note, note))!;
        var moved = !Paths.Equals(folder, previousFolder);
        var rewritten = Tokens.Replace(text, match =>
        {
            var wiki = match.Groups["wiki"].Success;
            var angle = match.Groups["angle"].Success;
            var group = match.Groups[wiki ? "wiki" : angle ? "angle" : "plain"];
            if (!group.Success) return match.Value;
            var raw = (wiki ? group.Value.Split(['#', '|'], 2) : group.Value.Split('#', 2))[0];
            var path = Uri.UnescapeDataString(raw);
            var oldTarget = before.Resolve(path, wiki, previousFolder);
            if (oldTarget is null) return match.Value;
            var renamed = pathsMoved.TryGetValue(oldTarget, out var destination);
            if (!renamed && !moved) return match.Value;
            var wanted = destination ?? oldTarget;
            var relative = path.StartsWith("./") || path.StartsWith("../") || (!wiki && !path.StartsWith('/'));
            var shortName = wiki && !path.Contains('/');
            var implicitExtension = !VaultLinks.IsMarkdown(path);
            var bareName = Paths.Equals(path, implicitExtension
                ? VaultLinks.WithoutExtension(Path.GetFileName(oldTarget)) : Path.GetFileName(oldTarget));
            if (Paths.Equals(after.Resolve(path, wiki, folder), wanted) && !(relative && moved) &&
                !(shortName && bareName && after.IsAmbiguous(path)) &&
                !(renamed && bareName && Paths.Equals(oldTarget, wanted) && oldTarget != wanted))
                return match.Value;

            string replacement;
            if (relative)
            {
                replacement = Path.GetRelativePath(folder, wanted).Replace('\\', '/');
                if ((wiki || path.StartsWith("./")) && !replacement.StartsWith("../")) replacement = "./" + replacement;
            }
            else if (shortName)
            {
                replacement = Path.GetFileName(wanted);
            }
            else
            {
                replacement = (path.StartsWith('/') ? "/" : "") + after.Relative(wanted);
            }
            if (implicitExtension) replacement = VaultLinks.WithoutExtension(replacement);
            if (!Paths.Equals(after.Resolve(replacement, wiki, folder), wanted) ||
                (shortName && after.IsAmbiguous(replacement)))
            {
                replacement = "/" + after.Relative(wanted);
                if (implicitExtension) replacement = VaultLinks.WithoutExtension(replacement);
            }
            if (!Paths.Equals(after.Resolve(replacement, wiki, folder), wanted)) return match.Value;
            if (wiki && replacement.IndexOfAny(['#', '|', '[', ']', '%', '\r', '\n']) >= 0) return match.Value;
            if (!wiki)
                replacement = string.Join('/', replacement.Split('/').Select(Uri.EscapeDataString));
            if (replacement == raw) return match.Value;
            count++;
            return match.Value[..(group.Index - match.Index)] + replacement +
                match.Value[(group.Index - match.Index + raw.Length)..];
        });
        return (rewritten, count);
    }
}
