using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.VisualBasic.FileIO;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private sealed record NoteRow(VaultFolder.Entry Entry, string Excerpt, bool Pinned);

    private void UpdateNoteList(IEnumerable<NoteRow> rows, string query)
    {
        var ordered = rows.OrderByDescending(row => row.Pinned).ThenByDescending(row => row.Entry.Modified)
            .ThenBy(row => row.Entry.Relative, StringComparer.CurrentCultureIgnoreCase).ToArray();
        var previous = NoteList.Items.Cast<ListViewItem>().ToDictionary(item => ((NoteRow)item.Tag).Entry.Path,
            StringComparer.OrdinalIgnoreCase);
        for (var index = 0; index < ordered.Length; index++)
        {
            var row = ordered[index];
            if (index < NoteList.Items.Count && NoteList.Items[index] is ListViewItem { Tag: NoteRow current } &&
                SamePath(current.Entry.Path, row.Entry.Path))
            {
                if (current != row) UpdateNoteRow((ListViewItem)NoteList.Items[index], row);
                continue;
            }
            if (previous.TryGetValue(row.Entry.Path, out var item))
            {
                NoteList.Items.Remove(item);
                if (!Equals(item.Tag, row)) UpdateNoteRow(item, row);
            }
            else
            {
                item = new ListViewItem { HorizontalContentAlignment = HorizontalAlignment.Stretch };
                UpdateNoteRow(item, row);
            }
            NoteList.Items.Insert(index, item);
        }
        while (NoteList.Items.Count > ordered.Length) NoteList.Items.RemoveAt(ordered.Length);
        SelectCurrentNote();
        NotesEmpty.Text = query.Length == 0 ? "No notes here yet" : "No matching notes";
        NotesEmpty.Visibility = ordered.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateNoteRow(ListViewItem item, NoteRow row)
    {
        var title = Path.GetFileNameWithoutExtension(row.Entry.Path);
        var secondary = (Style)Workspace.Resources["NoteMetadata"];
        var body = new StackPanel { Spacing = 4, Margin = new Thickness(3, 7, 3, 7) };
        var header = new Grid { ColumnSpacing = 6 };
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(new TextBlock
        {
            Text = title, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis
        });
        if (row.Pinned)
        {
            var pin = new FontIcon { Glyph = "\uE718", FontSize = 12 };
            Grid.SetColumn(pin, 1);
            header.Children.Add(pin);
        }
        body.Children.Add(header);
        body.Children.Add(new TextBlock
        {
            Text = row.Excerpt.Length == 0 ? "Empty note" : row.Excerpt, FontSize = 12,
            MaxLines = 2, TextWrapping = TextWrapping.Wrap, TextTrimming = TextTrimming.CharacterEllipsis, Style = secondary
        });
        body.Children.Add(new TextBlock { Text = row.Entry.Modified.ToLocalTime().ToString("MMM d, yyyy"), FontSize = 11, Style = secondary });
        item.Tag = row;
        item.Content = body;
        ToolTipService.SetToolTip(item, row.Entry.Relative);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(item, row.Pinned ? $"{title}, pinned" : title);
        var actions = new MenuFlyout();
        actions.Opening += (_, _) => PopulateNoteActions(actions, row.Entry);
        item.ContextFlyout = actions;
    }

    private async void NoteSelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (!editorReady || updatingLists || busy || NoteList.SelectedItem is not ListViewItem { Tag: NoteRow row }) return;
        await RunWorkspaceActionAsync(async () => { await SelectNoteAsync(row.Entry); });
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
        NoteList.SelectedItem = NoteList.Items.Cast<ListViewItem>().FirstOrDefault(item =>
            item.Tag is NoteRow row && SamePath(row.Entry.Path, note?.Path));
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
