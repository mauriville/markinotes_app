using MarkiNotes.Editor;
using Xunit;

namespace MarkiNotes;

public sealed class AttachmentTests : IDisposable
{
    private readonly DirectoryInfo temp = Directory.CreateTempSubdirectory("markinotes-attachments-");

    [Fact]
    public void ImportsToNoteRelativeFolderWithoutOverwritingFiles()
    {
        var root = temp.CreateSubdirectory("Vault");
        var notes = root.CreateSubdirectory("Journal");
        var settings = root.CreateSubdirectory(".obsidian");
        File.WriteAllText(Path.Combine(settings.FullName, "app.json"), """
            {"attachmentFolderPath":"./Media","useMarkdownLinks":false}
            """);
        var source = Path.Combine(temp.FullName, "Chart.png");
        File.WriteAllText(source, "first");
        using var vault = new VaultFolder(root.FullName);
        var note = Path.Combine(notes.FullName, "Note.md");

        var first = vault.ImportAttachment(source, note, null);
        File.WriteAllText(source, "second");
        var second = vault.ImportAttachment(source, note, null);
        var reused = vault.ImportAttachment(first.FullPath, note, null);

        Assert.True(first.Embed);
        Assert.Equal("[[./Media/Chart.png]]", first.Path);
        Assert.Equal("[[./Media/Chart 1.png]]", second.Path);
        Assert.Equal(first, reused);
        Assert.Equal("first", File.ReadAllText(first.FullPath));
        Assert.Equal("second", File.ReadAllText(second.FullPath));
    }

    [Fact]
    public void EncodesMarkdownPathsAndRejectsAttachmentFolderOutsideVault()
    {
        var root = temp.CreateSubdirectory("Vault");
        var settings = root.CreateSubdirectory(".obsidian");
        var settingsPath = Path.Combine(settings.FullName, "app.json");
        var source = Path.Combine(temp.FullName, "Photo #1.png");
        File.WriteAllText(source, "photo");
        using var vault = new VaultFolder(root.FullName);
        var note = Path.Combine(root.FullName, "Note.md");
        File.WriteAllText(settingsPath, """{"attachmentFolderPath":"/","newLinkFormat":"absolute"}""");
        Assert.Equal("/Photo%20%231.png", vault.ImportAttachment(source, note, null).Path);
        File.WriteAllText(settingsPath, """{"attachmentFolderPath":"../outside"}""");
        Assert.Throws<IOException>(() => vault.ImportAttachment(source, note, null));
        Assert.False(Directory.Exists(Path.Combine(temp.FullName, "outside")));
    }

    [Theory]
    [InlineData("bytes=2-4", 2, 3)]
    [InlineData("bytes=8-99", 8, 2)]
    [InlineData("bytes=8-", 8, 2)]
    [InlineData("bytes=-3", 7, 3)]
    public void ParsesMediaRanges(string header, long offset, long length) =>
        Assert.Equal(new MediaRange(offset, length), MediaRange.Parse(header, 10));

    [Theory]
    [InlineData("bytes=5-4")]
    [InlineData("bytes=10-")]
    [InlineData("bytes=-0")]
    [InlineData("bytes=0-1,5-6")]
    public void RejectsInvalidRanges(string header) => Assert.Null(MediaRange.Parse(header, 10));

    [Fact]
    public void StreamExposesOnlyTheRequestedRange()
    {
        var path = Path.Combine(temp.FullName, "sample");
        File.WriteAllBytes(path, [0, 1, 2, 3, 4, 5]);
        using var stream = new MediaStream(File.OpenRead(path), new(2, 3));
        using var result = new MemoryStream();
        stream.CopyTo(result);
        Assert.Equal(new byte[] { 2, 3, 4 }, result.ToArray());
        Assert.Equal(2, stream.Seek(-1, SeekOrigin.End));
        Assert.Equal(4, stream.ReadByte());
        Assert.Equal(-1, stream.ReadByte());
    }

    public void Dispose() => temp.Delete(recursive: true);
}
