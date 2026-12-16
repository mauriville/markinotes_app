using Xunit;

namespace MarkiNotes;

public sealed class VaultFolderTests : IDisposable
{
    private readonly DirectoryInfo root = Directory.CreateTempSubdirectory("markinotes-vault-");

    [Fact]
    public void DuplicateNoteCopiesContentsAndUsesAvailableNames()
    {
        const string contents = "# Original\r\n![Image](image.png)";
        Put("Projects/Note.md", contents);
        var source = Path.Combine(root.FullName, "Projects", "Note.md");
        using var vault = new VaultFolder(root.FullName);

        var first = vault.DuplicateNote(source);
        var second = vault.DuplicateNote(source);

        Assert.Equal(Path.Combine(root.FullName, "Projects", "Note copy.md"), first);
        Assert.Equal(Path.Combine(root.FullName, "Projects", "Note copy 2.md"), second);
        Assert.Equal(contents, File.ReadAllText(source));
        Assert.Equal(contents, File.ReadAllText(first));
        Assert.Equal(contents, File.ReadAllText(second));
        Assert.Equal(3, vault.Scan().Notes.Count);
    }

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

    [Fact]
    public void LocalTrashKeepsEarlierNotesWithTheSameName()
    {
        Put(".obsidian/app.json", """{"trashOption":"local"}""");
        Put(".trash/Note.md", "earlier note");
        Put("Projects/Note.md", "current note");
        using var vault = new VaultFolder(root.FullName);
        var source = Path.Combine(root.FullName, "Projects", "Note.md");

        Assert.True(vault.UsesLocalTrash);
        vault.MoveToLocalTrash(source);

        Assert.False(File.Exists(source));
        Assert.Equal("earlier note", File.ReadAllText(Path.Combine(root.FullName, ".trash", "Note.md")));
        Assert.Equal("current note", File.ReadAllText(Path.Combine(root.FullName, ".trash", "Note 2.md")));
        Assert.Empty(vault.Scan().Notes);
    }

    [Fact]
    public void FolderActionsTargetTheExplicitSubtree()
    {
        Put(".obsidian/app.json", """{"newFileLocation":"root","trashOption":"local"}""");
        Put("Folder/Nested/Note.md", "moved");
        Put("Folder Other/Note.md", "untouched");
        Put(".trash/folder/Note.md", "already trashed");
        using var vault = new VaultFolder(root.FullName);

        Assert.Equal(Path.Combine(root.FullName, "Folder", "Untitled.md"), vault.CreateNoteIn("Folder"));
        Assert.Throws<IOException>(() => vault.MoveFolder("Folder", "Folder/Nested", "Folder"));
        vault.MoveFolder("Folder", null, "folder");
        Assert.Contains("folder/Nested", vault.Scan().Folders);

        vault.MoveToLocalTrash(Path.Combine(root.FullName, "folder"), directory: true);
        Assert.Equal("moved", File.ReadAllText(Path.Combine(root.FullName, ".trash", "folder 2", "Nested", "Note.md")));
        Assert.Equal("already trashed", File.ReadAllText(Path.Combine(root.FullName, ".trash", "folder", "Note.md")));
        Assert.Equal("Folder Other/Note.md", Assert.Single(vault.Scan().Notes).Relative);
    }

    private void Put(string relative, string text)
    {
        var path = Path.Combine(root.FullName, relative);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
    }

    public void Dispose() => root.Delete(recursive: true);
}
