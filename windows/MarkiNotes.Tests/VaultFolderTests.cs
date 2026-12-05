using Xunit;

namespace MarkiNotes;

public sealed class VaultFolderTests : IDisposable
{
    private readonly DirectoryInfo root = Directory.CreateTempSubdirectory("markinotes-vault-");

    [Fact]
    public void ScanAndCreateFollowObsidianSettings()
    {
        Put(".obsidian/app.json", """
            {"newFileLocation":"folder","newFileFolderPath":"Inbox","userIgnoreFilters":["Ignore","/^Drafts/"]}
            """);
        Put("Ignore/Hidden.md", "# Hidden");
        Put("Drafts/Hidden.md", "# Hidden");
        Put("Projects/Existing.md", "# Existing");
        using var vault = new VaultFolder(root.FullName);

        var first = vault.CreateNote("Projects");
        var second = vault.CreateNote("Projects");
        var snapshot = vault.Scan();

        Assert.Equal("Inbox/Untitled.md", Path.GetRelativePath(root.FullName, first).Replace('\\', '/'));
        Assert.Equal("Untitled 2.md", Path.GetFileName(second));
        Assert.Equal(new[] { "Inbox", "Projects" }, snapshot.Folders);
        Assert.Equal(3, snapshot.Notes.Count);
    }

    [Theory]
    [InlineData("../outside")]
    [InlineData("CON")]
    [InlineData("folder.")]
    public void RejectsInvalidFolderNames(string name)
    {
        using var vault = new VaultFolder(root.FullName);
        Assert.Throws<IOException>(() => vault.CreateFolder(null, name));
    }

    [Fact]
    public void CreatesWikiTargetsInsideTheVaultWithoutOverwritingNotes()
    {
        Put("Projects/Caller.md", "[[../Drafts/Plan]]");
        using var vault = new VaultFolder(root.FullName);

        var created = vault.CreateLinkedNote("../Drafts/Plan", "Projects");
        Assert.Equal(Path.Combine(root.FullName, "Drafts", "Plan.md"), created);
        Assert.Throws<IOException>(() => vault.CreateLinkedNote("../Drafts/Plan", "Projects"));
        Assert.Throws<IOException>(() => vault.CreateLinkedNote("../../Outside", "Projects"));
        Assert.Equal(2, vault.Scan().Notes.Count);
    }

    private void Put(string relative, string text)
    {
        var path = Path.Combine(root.FullName, relative);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
    }

    public void Dispose() => root.Delete(recursive: true);
}
