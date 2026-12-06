using System.ComponentModel;

namespace MarkiNotes;

/// <summary>One row in the notes list. Bound to the list so only visible rows are created.</summary>
public sealed class NoteItem : INotifyPropertyChanged
{
    private string excerpt;
    private string date;
    private bool pinned;

    internal NoteItem(VaultFolder.Entry entry, string excerpt, bool pinned)
    {
        Entry = entry;
        this.excerpt = OrEmpty(excerpt);
        date = DateOf(entry);
        this.pinned = pinned;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    internal VaultFolder.Entry Entry { get; private set; }
    public string Title => System.IO.Path.GetFileNameWithoutExtension(Entry.Path);
    public string Excerpt => excerpt;
    public string Date => date;
    public bool Pinned => pinned;
    public string FullPath => Entry.Path;
    public string Description => Pinned ? $"{Title}, pinned" : Title;

    internal bool Matches(VaultFolder.Entry next, string nextExcerpt, bool nextPinned) =>
        string.Equals(Entry.Path, next.Path, StringComparison.OrdinalIgnoreCase) &&
        excerpt == OrEmpty(nextExcerpt) && date == DateOf(next) && pinned == nextPinned;

    internal void Update(VaultFolder.Entry next, string nextExcerpt, bool nextPinned)
    {
        Entry = next;
        Change(ref excerpt, OrEmpty(nextExcerpt), nameof(Excerpt));
        Change(ref date, DateOf(next), nameof(Date));
        Change(ref pinned, nextPinned, nameof(Pinned));
        Notify(nameof(Title));
        Notify(nameof(Description));
    }

    private void Change<T>(ref T field, T value, string name)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return;
        field = value;
        Notify(name);
    }

    private void Notify(string name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    private static string OrEmpty(string text) => string.IsNullOrEmpty(text) ? "Empty note" : text;
    private static string DateOf(VaultFolder.Entry entry) => entry.Modified.ToLocalTime().ToString("MMM d, yyyy");
}
