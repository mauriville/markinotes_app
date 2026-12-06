using System.Text;
using Xunit;

namespace MarkiNotes;

public sealed class MarkdownFileTests : IDisposable
{
    private readonly DirectoryInfo folder = Directory.CreateTempSubdirectory("markinotes-");

    [Fact]
    public void UnchangedNoteIsNotReportedAsChangedEvenWithANewTimestamp()
    {
        var path = Path.Combine(folder.FullName, "Note.md");
        File.WriteAllText(path, "same text");
        var note = MarkdownFile.Open(path);
        File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddMinutes(5));
        Assert.False(note.HasChangedOnDisk());
        File.WriteAllText(path, "different text");
        Assert.True(note.HasChangedOnDisk());
    }

    [Fact]
    public void SavePreservesUtf8BomAndCrLf()
    {
        var path = Path.Combine(folder.FullName, "Note.md");
        File.WriteAllText(path, "one\r\ntwo", new UTF8Encoding(true));
        var note = MarkdownFile.Open(path);
        Assert.Equal("one\ntwo", note.Text);

        note.Text += "\nthree";
        note.Save();

        Assert.Equal(new UTF8Encoding(true).GetPreamble().Concat("one\r\ntwo\r\nthree"u8.ToArray()),
            File.ReadAllBytes(path));
        Assert.False(note.Dirty);
    }

    [Fact]
    public void SaveKeepsLocalEditsWhenDiskChanges()
    {
        var path = Path.Combine(folder.FullName, "Note.md");
        File.WriteAllText(path, "original");
        var note = MarkdownFile.Open(path);
        note.Text = "local edits";
        File.WriteAllText(path, "external edits");

        Assert.Throws<IOException>(note.Save);

        Assert.True(note.Dirty);
        Assert.Equal("local edits", note.Text);
        Assert.Equal("external edits", File.ReadAllText(path));
        Assert.Single(folder.GetFiles());
    }

    [Fact]
    public void RecoveredCopyDoesNotOverwriteOriginalOrEarlierCopy()
    {
        var path = Path.Combine(folder.FullName, "Note.md");
        File.WriteAllText(path, "original");
        File.WriteAllText(Path.Combine(folder.FullName, "Note (Recovered).md"), "earlier recovery");
        var note = MarkdownFile.Open(path);
        note.Text = "local edits";
        File.WriteAllText(path, "external edits");

        var recovered = note.SaveRecoveredCopy();
        Assert.Equal("Note (Recovered) 2.md", Path.GetFileName(recovered));
        Assert.Equal("local edits", File.ReadAllText(recovered));
        Assert.Equal("external edits", File.ReadAllText(path));
    }

    [Fact]
    public void MoveAndRewritePreserveEncodingAndCheckFileContent()
    {
        var path = Path.Combine(folder.FullName, "Old.md");
        var destination = Path.Combine(folder.FullName, "New.md");
        File.WriteAllText(path, "one\r\ntwo", new UTF8Encoding(true));
        var note = MarkdownFile.Open(path);
        note.MoveTo(destination);
        note.Text = "one\nthree";
        note.Save();

        Assert.False(File.Exists(path));
        Assert.Equal(new UTF8Encoding(true).GetPreamble().Concat("one\r\nthree"u8.ToArray()),
            File.ReadAllBytes(destination));
        File.WriteAllText(destination, "external");
        Assert.Throws<IOException>(() => note.MoveTo(path));
        Assert.False(File.Exists(path));
    }

    public void Dispose() => folder.Delete(recursive: true);
}
