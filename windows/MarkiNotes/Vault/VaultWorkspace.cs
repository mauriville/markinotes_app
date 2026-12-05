using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private readonly VaultPreferences preferences = VaultPreferences.Load();
    private VaultFolder? vault;
    private DispatcherQueueTimer? refreshTimer;
    private string? selectedFolder;
    private DateTime nextFullScan;
    private bool refreshing;
    private bool updatingLists;
    private bool diskConflict;
    private VaultLinks? links;
    private IReadOnlyList<string> vaultFolders = [];

    private void InitializeVaultWorkspace()
    {
        refreshTimer = DispatcherQueue.CreateTimer();
        refreshTimer.Interval = TimeSpan.FromMilliseconds(500);
        refreshTimer.Tick += RefreshTick;
        refreshTimer.Start();
        Closed += (_, _) =>
        {
            closing = true;
            refreshTimer.Stop();
            vault?.Dispose();
            vault = null;
        };
    }

    private async Task LoadNoteAsync(MarkdownFile next)
    {
        await editor.SetModeAsync(CurrentMode);
        EditorView.Visibility = Visibility.Visible;
        note = next;
        await editor.LoadAsync(next.Token, next.Text);
        diskConflict = false;
        EmptyState.Visibility = Visibility.Collapsed;
        Notice.IsOpen = false;
        SelectCurrentNote();
        UpdateControls();
    }

    private void ClearNote()
    {
        note = null;
        diskConflict = false;
        EditorView.Visibility = Visibility.Collapsed;
        EmptyState.Visibility = Visibility.Visible;
        UpdateControls();
    }

    private void SetVault(VaultFolder? next)
    {
        vault?.Dispose();
        vault = next;
        links = null;
        vaultFolders = [];
        if (editorReady) _ = editor.SetNoteNamesAsync([]);
        selectedFolder = null;
        SearchBox.Text = "";
        FolderPicker.ItemsSource = null;
        NoteList.Items.Clear();
        VaultPane.Visibility = next is null ? Visibility.Collapsed : Visibility.Visible;
        if (next is null) return;

        preferences.Recents.RemoveAll(path => SamePath(path, next.Root));
        preferences.Recents.Insert(0, next.Root);
        if (preferences.Recents.Count > 10) preferences.Recents.RemoveAt(10);
        preferences.Save();
    }

    private void VaultMenuOpening(object sender, object args)
    {
        VaultMenu.Items.Clear();
        Add("Open vault…", () => PickVaultAsync(create: false));
        Add("Create vault…", () => PickVaultAsync(create: true));
        if (vault is not null)
        {
            Add("Close vault", async () =>
            {
                if (!await ConfirmChangesAsync()) return;
                ClearNote();
                SetVault(null);
            });
            if (note is not null)
            {
                var path = Relative(vault, note.Path);
                Add(IsPinned(vault, path) ? "Unpin current note" : "Pin current note", () =>
                {
                    TogglePin(vault, path);
                    return Task.CompletedTask;
                });
                Add("Rename note…", RenameNoteAsync);
                Add("Move note…", MoveNoteAsync);
            }
        }
        var recents = preferences.Recents.Where(Directory.Exists).ToArray();
        if (recents.Length > 0)
        {
            VaultMenu.Items.Add(new MenuFlyoutSeparator());
            foreach (var path in recents) Add(path, () => OpenVaultAsync(path));
        }

        void Add(string label, Func<Task> action)
        {
            var item = new MenuFlyoutItem { Text = label };
            item.Click += async (_, _) => await RunWorkspaceActionAsync(action);
            VaultMenu.Items.Add(item);
        }
    }

    private async Task PickVaultAsync(bool create)
    {
        var picker = new Windows.Storage.Pickers.FolderPicker();
        picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        var folder = await picker.PickSingleFolderAsync();
        if (folder is null) return;
        if (!create)
        {
            await OpenVaultAsync(folder.Path);
            return;
        }
        var name = await PromptAsync("Name the new vault", "My Vault");
        if (name is null || !await ConfirmChangesAsync()) return;
        using var parent = new VaultFolder(folder.Path);
        parent.CreateFolder(null, name);
        ReplaceVault(Path.Combine(folder.Path, name));
    }

    private async Task OpenVaultAsync(string path)
    {
        if (SamePath(vault?.Root, path) || !await ConfirmChangesAsync()) return;
        ReplaceVault(path);
    }

    private void ReplaceVault(string path)
    {
        var next = new VaultFolder(path);
        ClearNote();
        SetVault(next);
    }

    private async void NewNoteClicked(object sender, RoutedEventArgs args) =>
        await RunWorkspaceActionAsync(async () =>
        {
            if (vault is null || !await ConfirmChangesAsync()) return;
            var path = vault.CreateNote(selectedFolder, note is null ? null : RelativeFolder(vault, note.Path));
            await LoadNoteAsync(MarkdownFile.Open(path));
            SearchBox.Text = "";
            selectedFolder = null;
        });

    private async void NewFolderClicked(object sender, RoutedEventArgs args) =>
        await RunWorkspaceActionAsync(async () =>
        {
            var name = await PromptAsync("New folder", "Untitled Folder");
            if (name is not null) vault?.CreateFolder(selectedFolder, name);
        });

    private async Task<string?> PromptAsync(string title, string initialValue, string primary = "Create")
    {
        var field = new TextBox { Text = initialValue };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(field, title);
        var dialog = new ContentDialog
        {
            XamlRoot = Workspace.XamlRoot,
            Title = title,
            Content = field,
            PrimaryButtonText = primary,
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary
        };
        return await dialog.ShowAsync() == ContentDialogResult.Primary ? field.Text.Trim() : null;
    }

    private async void NoteClicked(object sender, ItemClickEventArgs args)
    {
        if (args.ClickedItem is not ListViewItem { Tag: VaultFolder.Entry entry }) return;
        await RunWorkspaceActionAsync(async () =>
        {
            if (SamePath(note?.Path, entry.Path) || !await ConfirmChangesAsync()) return;
            await LoadNoteAsync(await Task.Run(() => MarkdownFile.Open(entry.Path)));
        });
        SelectCurrentNote();
    }

    private void SearchChanged(object sender, TextChangedEventArgs args) => vault?.Invalidate();

    private void FolderChanged(object sender, SelectionChangedEventArgs args)
    {
        if (updatingLists) return;
        selectedFolder = (FolderPicker.SelectedItem as FolderChoice)?.Path;
        vault?.Invalidate();
    }

    private async void RefreshTick(DispatcherQueueTimer sender, object args)
    {
        if (busy || refreshing || closing || !editorReady) return;
        refreshing = true;
        try
        {
            var current = vault;
            if (current is not null && (current.TakeRefresh() || DateTime.UtcNow >= nextFullScan))
            {
                nextFullScan = DateTime.UtcNow.AddSeconds(10);
                await RefreshVaultAsync(current);
            }
            if (busy || closing || !ReferenceEquals(current, vault) || note is not { } opened) return;
            var changed = await Task.Run(() => DiskChanged(opened));
            if (busy || closing || !ReferenceEquals(note, opened)) return;
            if (!changed)
            {
                if (diskConflict)
                {
                    diskConflict = false;
                    UpdateControls();
                }
                return;
            }
            await RunWorkspaceActionAsync(async () =>
            {
                if (opened.Dirty)
                {
                    diskConflict = true;
                    return;
                }
                if (File.Exists(opened.Path)) await LoadNoteAsync(MarkdownFile.Open(opened.Path));
                else ClearNote();
            });
        }
        catch (Exception error) { if (!closing) ShowError(error); }
        finally { refreshing = false; }
    }

    private async Task RefreshVaultAsync(VaultFolder current)
    {
        var query = SearchBox.Text.Trim();
        var folder = selectedFolder;
        var openedPath = note?.Path;
        var openedText = note?.Text;
        var result = await Task.Run(() =>
        {
            var snapshot = current.Scan();
            var scope = snapshot.Folders.Contains(folder) ? folder : null;
            var matches = snapshot.Notes.Where(entry =>
                (scope is null || SamePath(scope, entry.Folder)) && Matches(entry)).ToArray();
            return (snapshot.Folders, Matches: matches, Scope: scope, Links: current.Index(snapshot, openedPath, openedText));
        });
        if (busy || closing || !ReferenceEquals(current, vault) || folder != selectedFolder || query != SearchBox.Text.Trim())
        {
            current.Invalidate();
            return;
        }
        selectedFolder = result.Scope;
        vaultFolders = result.Folders;
        links = result.Links;
        await editor.SetNoteNamesAsync(links.Completions);
        if (busy || closing || !ReferenceEquals(current, vault) || selectedFolder != result.Scope ||
            query != SearchBox.Text.Trim())
        {
            current.Invalidate();
            return;
        }
        updatingLists = true;
        try
        {
            var folders = new[] { new FolderChoice(null) }.Concat(result.Folders.Select(path => new FolderChoice(path))).ToArray();
            if (FolderPicker.ItemsSource is not FolderChoice[] existing || !existing.SequenceEqual(folders))
                FolderPicker.ItemsSource = folders;
            else
                folders = existing;
            FolderPicker.SelectedItem = folders.First(choice => SamePath(choice.Path, selectedFolder));
            var entries = result.Matches.OrderByDescending(entry => IsPinned(current, entry.Relative))
                .ThenByDescending(entry => entry.Modified).ThenBy(entry => entry.Relative)
                .Select(entry => (Entry: entry, Label: (IsPinned(current, entry.Relative) ? "📌 " : "") +
                    entry.Relative + (entry.Offline ? " (online only)" : ""))).ToArray();
            var displayed = NoteList.Items.Cast<ListViewItem>()
                .Select(item => ((VaultFolder.Entry)item.Tag, (string)item.Content));
            if (!entries.SequenceEqual(displayed))
            {
                NoteList.Items.Clear();
                foreach (var item in entries)
                    NoteList.Items.Add(new ListViewItem { Content = item.Label, Tag = item.Entry });
            }
            SelectCurrentNote();
        }
        finally { updatingLists = false; }

        bool Matches(VaultFolder.Entry entry)
        {
            if (entry.Relative.Contains(query, StringComparison.OrdinalIgnoreCase)) return true;
            if (entry.Offline) return false;
            try
            {
                var text = SamePath(entry.Path, openedPath) ? openedText : File.ReadAllText(entry.Path);
                return text?.Contains(query, StringComparison.OrdinalIgnoreCase) == true;
            }
            catch (IOException) { return false; }
            catch (UnauthorizedAccessException) { return false; }
        }
    }

    private void SelectCurrentNote() => NoteList.SelectedItem = NoteList.Items.Cast<ListViewItem>()
        .FirstOrDefault(item => item.Tag is VaultFolder.Entry entry && SamePath(entry.Path, note?.Path));

    private async void ResolveClicked(object sender, RoutedEventArgs args) =>
        await RunWorkspaceActionAsync(ResolveConflictAsync);

    private async Task ResolveConflictAsync()
    {
        if (note is not { } opened) return;
        var dialog = new ContentDialog
        {
            XamlRoot = Workspace.XamlRoot,
            Title = "This note changed on disk",
            Content = "Keep your edits in a recovered copy, or reload the version on disk.",
            PrimaryButtonText = "Save edits as a copy",
            SecondaryButtonText = "Reload from disk",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary
        };
        var choice = await dialog.ShowAsync();
        if (choice == ContentDialogResult.Primary)
            await LoadNoteAsync(MarkdownFile.Open(opened.SaveRecoveredCopy()));
        else if (choice == ContentDialogResult.Secondary)
        {
            if (File.Exists(opened.Path)) await LoadNoteAsync(MarkdownFile.Open(opened.Path));
            else ClearNote();
        }
        vault?.Invalidate();
    }

    private async Task RunWorkspaceActionAsync(Func<Task> action)
    {
        if (busy) return;
        busy = true;
        UpdateControls();
        try { await action(); }
        catch (Exception error) { ShowError(error); }
        finally
        {
            busy = false;
            UpdateControls();
        }
    }

    private static bool DiskChanged(MarkdownFile opened)
    {
        try { return opened.HasChangedOnDisk(); }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    private bool IsPinned(VaultFolder current, string relative) =>
        preferences.Pins.TryGetValue(current.Root, out var pins) && pins.Contains(relative, StringComparer.OrdinalIgnoreCase);

    private void TogglePin(VaultFolder current, string relative)
    {
        if (!preferences.Pins.TryGetValue(current.Root, out var pins))
            preferences.Pins[current.Root] = pins = [];
        if (pins.RemoveAll(path => SamePath(path, relative)) == 0) pins.Add(relative);
        preferences.Save();
        current.Invalidate();
    }

    private static string Relative(VaultFolder current, string path) =>
        Path.GetRelativePath(current.Root, path).Replace('\\', '/');

    private static string? RelativeFolder(VaultFolder current, string path)
    {
        var relative = Relative(current, path);
        return relative.Contains('/') ? relative[..relative.LastIndexOf('/')] : null;
    }

    private static bool SamePath(string? left, string? right) => StringComparer.OrdinalIgnoreCase.Equals(left, right);

    private sealed record FolderChoice(string? Path)
    {
        public override string ToString() => Path ?? "All notes";
    }
}
