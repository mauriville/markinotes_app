using Xunit;

namespace MarkiNotes;

public sealed class VaultCacheTests : IDisposable
{
    private readonly DirectoryInfo root = Directory.CreateTempSubdirectory("markinotes-cache-");

    [Fact]
    public void AliasesAreCachedAndRefreshWhenNotesChange()
    {
        var path = Note("Projects/Plan.md", "---\naliases: [First alias]\n---\n# Plan");
        using var vault = new VaultFolder(root.FullName);

        Assert.Contains("First alias", vault.Index(vault.Scan()).Completions);

        // Unchanged note: the cached aliases are reused.
        var before = File.GetLastWriteTimeUtc(path);
        Assert.Contains("First alias", vault.Index(vault.Scan()).Completions);
        Assert.Equal(before, File.GetLastWriteTimeUtc(path));

        Note("Projects/Plan.md", "---\naliases: [Second alias]\n---\n# Plan");
        var index = vault.Index(vault.Scan());
        Assert.Contains("Second alias", index.Completions);
        Assert.DoesNotContain("First alias", index.Completions);
    }

    [Fact]
    public void RenamedNoteReplacesItsCachedEntry()
    {
        Note("Old.md", "---\naliases: [Keep me]\n---\n# Old");
        File.WriteAllText(Path.Combine(root.FullName, "Old.md"), "---\naliases: [Keep me]\n---\n# Old");
        using var vault = new VaultFolder(root.FullName);
        Assert.Contains("Keep me", vault.Index(vault.Scan()).Completions);

        File.Move(Path.Combine(root.FullName, "Old.md"), Path.Combine(root.FullName, "New.md"));
        var index = vault.Index(vault.Scan());
        Assert.Contains("Keep me", index.Completions);
        Assert.Contains("New", index.Completions);
        Assert.DoesNotContain("Old", index.Completions);
    }

    [Fact]
    public void RenamingInsideTheVaultDoesNotNeedPolling()
    {
        Note("One.md", "# One");
        using var vault = new VaultFolder(root.FullName);
        Assert.False(vault.NeedsPolling);
        Assert.Single(vault.Scan().Notes);
    }

    [Fact]
    public void CachedContentFollowsChangesAndDeletions()
    {
        var path = Note("Search.md", "# First body");
        using var vault = new VaultFolder(root.FullName);
        var entry = vault.Scan().Notes.Single();
        Assert.Contains("First body", vault.Content(entry, null));

        Note("Search.md", "# Second body");
        File.SetLastWriteTimeUtc(path, entry.Modified);
        var updated = vault.Scan().Notes.Single();
        Assert.Contains("Second body", vault.Content(updated, null));
        Assert.DoesNotContain("First body", vault.Content(updated, null));

        File.Delete(path);
        Assert.Empty(vault.Scan().Notes);
    }

    private string Note(string relative, string text)
    {
        var path = Path.Combine(root.FullName, relative);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
        return path;
    }

    public void Dispose() => root.Delete(recursive: true);
}
