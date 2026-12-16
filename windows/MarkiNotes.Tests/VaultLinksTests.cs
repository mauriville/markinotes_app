using Xunit;

namespace MarkiNotes;

public sealed class VaultLinksTests
{
    private static readonly string Root = Path.GetFullPath("Vault");

    [Fact]
    public void ResolvesRelativeLinksAndAliasesAndDetectsAmbiguousNames()
    {
        var source = At("Projects", "Sprint.md");
        var other = At("Archive", "Sprint.md");
        var index = MakeIndex((source, ["Current sprint"]), (other, []));

        Assert.Equal(source, index.Resolve("Sprint", true, At("Projects")));
        Assert.Null(index.Resolve("Sprint", true, Root));
        Assert.True(index.IsAmbiguous("Sprint"));
        Assert.Equal(source, index.Resolve("Current sprint", true, Root));
        Assert.Equal(other, index.Resolve("../Archive/Sprint.md", false, At("Projects")));
        Assert.Null(index.Resolve("../Archive/Sprint.md", false, Root));
        Assert.Contains("Projects/Sprint", index.Completions);
        Assert.Contains("Current sprint", index.Completions);
    }

    [Fact]
    public void ParsesEncodedPathsAndFrontmatterAliases()
    {
        Assert.Equal(("Projects/Meeting notes", "Next steps"),
            VaultLinks.ParseTarget("note:Projects%2FMeeting%20notes%23Next%20steps", true));
        Assert.Equal(("A#B.md", "heading"), VaultLinks.ParseTarget("A%23B.md#heading", false));
        Assert.Equal(new[] { "Weekly, review", "Meeting" },
            VaultLinks.ReadAliases("---\r\naliases: [\"Weekly, review\", Meeting]\r\n---\r\nBody"));
    }

    [Fact]
    public void RenameRewritesTargetsWhileKeepingLabelsFragmentsAndCode()
    {
        var source = At("Old.md");
        var caller = At("Caller.md");
        var index = MakeIndex((source, ["Stable alias"]), (caller, []));
        var rewriter = new LinkRewriter(index, source, At("New name.md"));
        const string input = """
            [[Old#Heading|Title]] [go](Old.md#heading "tooltip") [[Stable alias]]
            `[[Old]]` %% [[Old]] %%
            ```md
            [[Old]]
            ```
            """;
        var (text, count) = rewriter.Rewrite(input, caller);
        Assert.Equal(2, count);
        Assert.Equal(input.Replace("[[Old#Heading|Title]]", "[[New name#Heading|Title]]")
            .Replace("(Old.md#heading", "(New%20name.md#heading"), text);
    }

    [Fact]
    public void MovingANoteRebasesItsOutgoingLinksIncludingAssets()
    {
        var source = At("Projects", "Note.md");
        var target = At("Projects", "Sibling.md");
        var asset = At("Projects", "figure.png");
        var notes = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase) { [source] = [], [target] = [] };
        var rewriter = new LinkRewriter(new VaultLinks(Root, notes, [asset]), source, At("Archive", "Note.md"));
        var (text, count) = rewriter.Rewrite("[[./Sibling]] ![figure](figure.png)", source);
        Assert.Equal(2, count);
        Assert.Equal("[[../Projects/Sibling]] ![figure](../Projects/figure.png)", text);
    }

    [Fact]
    public void MovingFolderRewritesLinksToNotesAndAssetsAndRebasesOutgoingLinks()
    {
        var note = At("Old", "Nested", "Note.md");
        var peer = At("Old", "Peer.md");
        var image = At("Old", "image.png");
        var outside = At("Outside.md");
        var index = MakeIndex((note, ["Alias"]), (peer, []), (outside, [])).WithAttachments([image]);
        var rewriter = new LinkRewriter(index, new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            [note] = At("Archive", "Old", "Nested", "Note.md"),
            [peer] = At("Archive", "Old", "Peer.md"),
            [image] = At("Archive", "Old", "image.png")
        });

        Assert.Equal(("[[Archive/Old/Nested/Note]] [Note](Archive/Old/Nested/Note.md) ![Image](/Archive/Old/image.png) [[Alias]]", 3),
            rewriter.Rewrite("[[Old/Nested/Note]] [Note](Old/Nested/Note.md) ![Image](/Old/image.png) [[Alias]]", outside));
        Assert.Equal(("[Peer](../Peer.md) [Outside](../../../Outside.md)", 1),
            rewriter.Rewrite("[Peer](../Peer.md) [Outside](../../Outside.md)", note));
    }

    private static string At(params string[] parts) => Path.Combine([Root, .. parts]);

    private static VaultLinks MakeIndex(params (string Path, string[] Aliases)[] notes) =>
        new(Root, notes.ToDictionary(note => note.Path, note => note.Aliases, StringComparer.OrdinalIgnoreCase), []);
}
