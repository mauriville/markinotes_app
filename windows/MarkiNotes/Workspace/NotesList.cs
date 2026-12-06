using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.VisualBasic.FileIO;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private sealed record NoteRow(VaultFolder.Entry Entry, string Excerpt, bool Pinned);

    private readonly System.Collections.ObjectModel.ObservableCollection<NoteItem> noteItems = [];
    private bool noteItemsBound;

    private void UpdateNoteList(IEnumerable<NoteRow> rows, string query)
    {
        var ordered = rows.OrderByDescending(row => row.Pinned).ThenByDescending(row => row.Entry.Modified)
            .ThenBy(row => row.Entry.Relative, StringComparer.CurrentCultureIgnoreCase).ToArray();
        if (!noteItemsBound)
        {
            NoteList.ItemsSource = noteItems;
            noteItemsBound = true;
        }
        Reconcile(ordered);
        SelectCurrentNote();
        NotesEmpty.Text = query.Length == 0 ? "No notes here yet" : "No matching notes";
        NotesEmpty.Visibility = ordered.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>Update the bound rows in place; only rows that moved or changed are touched.</summary>
    private void Reconcile(NoteRow[] ordered)
    {
        if (noteItems.Count == ordered.Length && (ordered.Length == 0 || SameOrder()))
        {
            for (var index = 0; index < ordered.Length; index++)
            {
                var existing = noteItems[index];
                if (!existing.Matches(ordered[index].Entry, ordered[index].Excerpt, ordered[index].Pinned))
                    existing.Update(ordered[index].Entry, ordered[index].Excerpt, ordered[index].Pinned);
            }
            return;
        }

        // Order changed: patch in place where possible, then add or remove the tail.
        var byPath = noteItems.ToDictionary(item => item.FullPath, StringComparer.OrdinalIgnoreCase);
        var kept = new List<NoteItem>(ordered.Length);
        for (var index = 0; index < ordered.Length; index++)
        {
            var row = ordered[index];
            if (byPath.TryGetValue(row.Entry.Path, out var item))
            {
                byPath.Remove(row.Entry.Path);
                if (!item.Matches(row.Entry, row.Excerpt, row.Pinned)) item.Update(row.Entry, row.Excerpt, row.Pinned);
            }
            else item = new NoteItem(row.Entry, row.Excerpt, row.Pinned);
            kept.Add(item);
        }
        noteItems.Clear();
        foreach (var item in kept) noteItems.Add(item);

        bool SameOrder()
        {
            for (var index = 0; index < ordered.Length; index++)
                if (!string.Equals(noteItems[index].FullPath, ordered[index].Entry.Path, StringComparison.OrdinalIgnoreCase))
                    return false;
            return true;
        }
    }

    private void NoteContainerChanging(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.InRecycleQueue || args.Item is not NoteItem item) return;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(args.ItemContainer, item.Description);
        ToolTipService.SetToolTip(args.ItemContainer, item.FullPath);
        var actions = new MenuFlyout();
        actions.Opening += (_, _) => PopulateNoteActions(actions, item.Entry);
        args.ItemContainer.ContextFlyout = actions;
    }

    private async void NoteSelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (!editorReady || updatingLists || busy || NoteList.SelectedItem is not NoteItem item) return;
        await RunWorkspaceActionAsync(async () => { await SelectNoteAsync(item.Entry); });
        SelectCurrentNote();
    }

    private async Task<bool> SelectNoteAsync(VaultFolder.Entry entry)
    {
        if (!editorReady) return false;
        if (SamePath(note?.Path, entry.Path)) return true;
        if (vault is not { } current || !await ConfirmChangesAsync()) return false;
        var opened = await Task.Run(() =>
        {
            current.VerifyNotePath(entry.Path);
            return MarkdownFile.Open(entry.Path);
        });
        if (note?.Dirty == true && !await ConfirmChangesAsync()) return false;
        await LoadNoteAsync(opened);
        return true;
    }

    private void SelectCurrentNote()
    {
        if (!editorReady) return;
        var wasUpdating = updatingLists;
        updatingLists = true;
        NoteList.SelectedItem = noteItems.FirstOrDefault(item => SamePath(item.FullPath, note?.Path));
        updatingLists = wasUpdating;
    }

    private void NoteActionsOpening(object sender, object args)
    {
        if (note is null || vault is null) return;
        var entry = new VaultFolder.Entry(Relative(vault, note.Path), note.Path, default, false);
        PopulateNoteActions(NoteActionsMenu, entry);
    }

    private void PopulateNoteActions(MenuFlyout menu, VaultFolder.Entry entry)
    {
        menu.Items.Clear();
        if (vault is not { } current) return;
        Add("Rename…", async () =>
        {
            if (await SelectNoteAsync(entry)) await RenameNoteAsync();
        }, menu.Items);
        Add(IsPinned(current, entry.Relative) ? "Unpin" : "Pin", () =>
        {
            TogglePin(current, entry.Relative);
            return Task.CompletedTask;
        }, menu.Items);
        var moves = new MenuFlyoutSubItem { Text = "Move to folder" };
        foreach (var folder in vaultFolders.Prepend(null))
        {
            if (SamePath(folder, entry.Folder)) continue;
            Add(folder ?? "Vault root", async () =>
            {
                if (await SelectNoteAsync(entry) && note is { } opened)
                    await RelocateNoteAsync(current, opened, current.NoteDestination(folder, Path.GetFileName(entry.Path)));
            }, moves.Items);
        }
        if (moves.Items.Count > 0) menu.Items.Add(moves);
        menu.Items.Add(new MenuFlyoutSeparator());
        Add("Move to Trash…", () => TrashNoteAsync(entry), menu.Items);

        void Add(string text, Func<Task> action, IList<MenuFlyoutItemBase> items)
        {
            var item = new MenuFlyoutItem { Text = text };
            item.Click += async (_, _) => await RunWorkspaceActionAsync(action);
            items.Add(item);
        }
    }

    private async Task TrashNoteAsync(VaultFolder.Entry entry)
    {
        if (vault is not { } current) return;
        var dialog = new ContentDialog
        {
            Title = "Move note to Trash?",
            Content = Path.GetFileName(entry.Path),
            PrimaryButtonText = "Move to Trash",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = Workspace.XamlRoot
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || !await ConfirmChangesAsync()) return;
        current.VerifyNotePath(entry.Path);
        if (current.UsesLocalTrash) current.MoveToLocalTrash(entry.Path);
        else FileSystem.DeleteFile(entry.Path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
        if (SamePath(note?.Path, entry.Path)) ClearNote();
        if (IsPinned(current, entry.Relative)) TogglePin(current, entry.Relative);
        current.Invalidate();
    }
}
