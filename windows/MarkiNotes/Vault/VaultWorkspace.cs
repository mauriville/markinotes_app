using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private readonly VaultPreferences preferences = VaultPreferences.Load();
    private VaultFolder? vault;
    private DispatcherQueueTimer? refreshTimer;
    private string? selectedFolder;
    private DateTime nextFullScan;
    private bool refreshing;
    private int scanVersion;
    private bool updatingLists;
    private bool diskConflict;
    private VaultLinks? links;
    private DispatcherQueueTimer? searchRefresh;
    private string[]? sentNoteNames;
    private IReadOnlyList<VaultFolder.Match> searchDocuments = [];
    private CancellationTokenSource? searchCancellation;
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
            autosave.Stop();
            refreshTimer.Stop();
            searchRefresh?.Stop();
            searchCancellation?.Cancel();
            vault?.Dispose();
            vault = null;
            terminal.Close();
            editor.Close();
            Trace("workspace closed");
            // WinUI can keep the message loop alive after the last window closes; exit after the event returns.
            DispatcherQueue.TryEnqueue(() => Application.Current.Exit());
        };
    }

    private async Task LoadNoteAsync(MarkdownFile next)
    {
        var stopwatch = System.Diagnostics.Stopwatch.StartNew();
        await editor.SetModeAsync(CurrentMode);
        EditorView.Visibility = Visibility.Visible;
        note = next;
        ResetEditorStatus();
        await editor.LoadAsync(next.Token, next.Text);
        Trace($"note loaded '{Path.GetFileName(next.Path)}' characters={next.Text.Length} in {stopwatch.ElapsedMilliseconds}ms");
        diskConflict = false;
        EmptyState.Visibility = Visibility.Collapsed;
        Notice.IsOpen = false;
        SelectCurrentNote();
        UpdateControls();
    }

    private void ClearNote()
    {
        note = null;
        autosave.Stop();
        diskConflict = false;
        // Leave the editor before it is collapsed; hiding a focused WebView2 upsets WinUI's focus handling.
        if (EditorView.Visibility == Visibility.Visible) NoteList.Focus(FocusState.Programmatic);
        EditorView.Visibility = Visibility.Collapsed;
        EmptyState.Visibility = EditorLoading.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
        UpdateControls();
    }

    private void SetVault(VaultFolder? next)
    {
        terminal.Stop();
        SetTerminalVisible(false);
        vault?.Dispose();
        vault = next;
        searchRefresh?.Stop();
        searchCancellation?.Cancel();
        searchDocuments = [];
        editor.ClearMedia();
        links = null;
        vaultFolders = [];
        sentNoteNames = null;
        if (editorReady) _ = editor.SetNoteNamesAsync([]);
        selectedFolder = null;
        SearchBox.Text = "";
        FolderNavigation.MenuItems.Clear();
        noteItems = [];
        NoteList.ItemsSource = null;
        NotesHeading.Text = "All notes";
        NotesEmpty.Text = "Loading notes…";
        NotesEmpty.Visibility = Visibility.Visible;
        preferences.OpenVault = next?.Root;
        RenderWorkspace();
        if (next is null)
        {
            preferences.Save();
            return;
        }

        preferences.Recents.RemoveAll(path => SamePath(path, next.Root));
        preferences.Recents.Insert(0, next.Root);
        if (preferences.Recents.Count > 10) preferences.Recents.RemoveAt(10);
        preferences.Save();
        RenderWelcome();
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
        }
        var recents = preferences.Recents.Where(Directory.Exists).ToArray();
        if (recents.Length > 0)
        {
            VaultMenu.Items.Add(new MenuFlyoutSeparator());
            foreach (var path in recents) Add(path, () => OpenVaultAsync(path));
            Add("Clear recent vaults", () =>
            {
                preferences.Recents.Clear();
                preferences.Save();
                RenderWelcome();
                return Task.CompletedTask;
            });
        }
        VaultMenu.Items.Add(new MenuFlyoutSeparator());
        var themes = new MenuFlyoutSubItem { Text = "Theme" };
        foreach (var theme in ColorThemes.Options)
        {
            var item = new RadioMenuFlyoutItem
            {
                Text = theme.Title,
                GroupName = "ColorTheme",
                IsChecked = theme == ColorThemes.Find(preferences.ColorTheme)
            };
            item.Click += async (_, _) =>
            {
                try
                {
                    preferences.ColorTheme = theme.Id;
                    colors.Apply(theme);
                    await editor.SetThemeAsync(theme.Id);
                    preferences.Save();
                }
                catch (Exception error) { ShowError(error); }
            };
            themes.Items.Add(item);
        }
        VaultMenu.Items.Add(themes);

        void Add(string label, Func<Task> action)
        {
            var item = new MenuFlyoutItem { Text = label };
            item.Click += async (_, _) => await RunWorkspaceActionAsync(action);
            VaultMenu.Items.Add(item);
        }
    }

    private async Task PickVaultAsync(bool create)
    {
        var picker = new Microsoft.Windows.Storage.Pickers.FolderPicker(AppWindow.Id);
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

    private async void NewNoteClicked(object sender, RoutedEventArgs args) => await RunWorkspaceActionAsync(NewNoteAsync);

    private async Task NewNoteAsync()
    {
        if (!editorReady || vault is null || !await ConfirmChangesAsync()) return;
        var path = vault.CreateNote(selectedFolder, note is null ? null : RelativeFolder(vault, note.Path));
        await LoadNoteAsync(MarkdownFile.Open(path));
        SearchBox.Text = "";
        selectedFolder = null;
    }

    private async void NewFolderClicked(object sender, RoutedEventArgs args) => await RunWorkspaceActionAsync(NewFolderAsync);

    private async Task NewFolderAsync()
    {
        if (vault is null) return;
        var name = await PromptAsync("New folder", "Untitled Folder");
        if (name is not null) vault.CreateFolder(selectedFolder, name);
    }

    private async Task NewNoteInFolderAsync(VaultFolder current, string folder)
    {
        if (!editorReady || !await ConfirmChangesAsync()) return;
        var path = current.CreateNoteIn(folder);
        selectedFolder = folder;
        SearchBox.Text = "";
        await LoadNoteAsync(MarkdownFile.Open(path));
        await RefreshVaultAsync(current, workspaceAction: true);
    }

    private async Task DuplicateNoteAsync(VaultFolder current, VaultFolder.Entry entry)
    {
        if (!editorReady || entry.Offline || !await ConfirmChangesAsync()) return;
        var path = current.DuplicateNote(entry.Path);
        if (selectedFolder is not null) selectedFolder = RelativeFolder(current, path);
        SearchBox.Text = "";
        await LoadNoteAsync(MarkdownFile.Open(path));
        await RefreshVaultAsync(current, workspaceAction: true);
    }

    private async Task NewSubfolderAsync(VaultFolder current, string folder)
    {
        var name = await PromptAsync("New subfolder", "Untitled Folder");
        if (name is null || !await ConfirmChangesAsync()) return;
        current.CreateFolder(folder, name);
        await RefreshVaultAsync(current, workspaceAction: true);
    }

    private async Task RenameFolderAsync(VaultFolder current, string folder)
    {
        var name = await PromptAsync("Rename folder", Path.GetFileName(folder), "Rename");
        if (name is not null) await RelocateFolderAsync(current, folder, ParentFolder(folder), name);
    }

    private static string? ParentFolder(string relative) =>
        relative.LastIndexOf('/') is var index && index >= 0 ? relative[..index] : null;

    private async Task TrashFolderAsync(VaultFolder current, string folder)
    {
        var count = searchDocuments.Count(match => VaultFolder.InSubtree(match.Entry.Relative, folder));
        var dialog = new ContentDialog
        {
            Title = $"Move “{Path.GetFileName(folder)}” to Trash?",
            Content = $"The folder and all its contents will be moved to Trash, including {count} {(count == 1 ? "note" : "notes")}.",
            PrimaryButtonText = "Move to Trash",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = Workspace.XamlRoot
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || !await ConfirmChangesAsync()) return;
        var path = current.VerifyFolder(folder);
        await Task.Run(() =>
        {
            if (current.UsesLocalTrash) current.MoveToLocalTrash(path, directory: true);
            else Microsoft.VisualBasic.FileIO.FileSystem.DeleteDirectory(path,
                Microsoft.VisualBasic.FileIO.UIOption.OnlyErrorDialogs,
                Microsoft.VisualBasic.FileIO.RecycleOption.SendToRecycleBin);
        });
        if (note is not null && VaultFolder.InSubtree(Relative(current, note.Path), folder)) ClearNote();
        if (selectedFolder is not null && VaultFolder.InSubtree(selectedFolder, folder)) selectedFolder = null;
        if (terminalFolder is not null && VaultFolder.InSubtree(Relative(current, terminalFolder), folder)) terminalFolder = null;
        if (preferences.Pins.TryGetValue(current.Root, out var pins))
            pins.RemoveAll(path => VaultFolder.InSubtree(path, folder));
        current.Invalidate();
        SavePreferences();
        await RefreshVaultAsync(current, workspaceAction: true);
    }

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

    private void SearchChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
    {
        Trace("search input changed");
        searchCancellation?.Cancel();
        EnsureSearchTimer();
        searchRefresh!.Stop();
        searchRefresh.Start();
    }

    private async void RefreshTick(DispatcherQueueTimer sender, object args)
    {
        if (busy || refreshing || closing) return;
        refreshing = true;
        try
        {
            var current = vault;
            // The file watcher drives refreshes. Polling is only a fallback for folders it cannot watch.
            var poll = current is not null && current.NeedsPolling && DateTime.UtcNow >= nextFullScan;
            if (current is not null && (current.TakeRefresh() || poll))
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
                if (!File.Exists(opened.Path))
                {
                    ClearNote();
                    return;
                }
                var previous = opened.Text;
                await Task.Run(opened.Reload);
                if (opened.Text == previous) return;
                // Merge the outside edit into the open document so the caret and undo history survive.
                await editor.UpdateAsync(opened.Token, opened.Text, previous);
                diskConflict = false;
            });
        }
        catch (Exception error) { if (!closing) ShowError(error); }
        finally { refreshing = false; }
    }

    private async Task RefreshVaultAsync(VaultFolder current, bool workspaceAction = false)
    {
        var version = ++scanVersion;
        var query = SearchBox.Text.Trim();
        var openedPath = note?.Path;
        var openedText = note?.Text;
        var result = await Task.Run(() =>
        {
            var stopwatch = System.Diagnostics.Stopwatch.StartNew();
            var snapshot = current.Scan();
            var matches = snapshot.Notes
                .Select(entry => new VaultFolder.Match(entry,
                    current.Excerpt(entry, SamePath(entry.Path, openedPath) ? openedText : null)))
                .ToArray();
            Trace($"refresh query='{query}' notes={snapshot.Notes.Count} matches={matches.Length} in {stopwatch.ElapsedMilliseconds}ms");
            return (snapshot.Folders, Matches: matches, Links: current.Index(snapshot, openedPath, openedText));
        });
        if (closing || version != scanVersion || !ReferenceEquals(current, vault)) return;
        if (busy && !workspaceAction)
        {
            current.Invalidate();
            return;
        }
        EnsureSearchTimer();
        searchDocuments = result.Matches;
        vaultFolders = result.Folders;
        if (selectedFolder is not null)
            selectedFolder = result.Folders.FirstOrDefault(folder => SamePath(folder, selectedFolder));
        links = result.Links;
        // Autocomplete names rarely change; sending thousands of them on every refresh is wasteful.
        var names = links.Completions;
        if (editorReady && !(sentNoteNames is { } previous && previous.SequenceEqual(names)))
        {
            sentNoteNames = names;
            await editor.SetNoteNamesAsync(names);
        }
        if (!closing && ReferenceEquals(current, vault) && (workspaceAction || !searchRefresh!.IsRunning))
            await ApplyFilterAsync();
    }

    /// <summary>Re-filters the cached scan without touching the disk.</summary>
    private void EnsureSearchTimer() => searchRefresh ??= StartSearchTimer();

    private DispatcherQueueTimer StartSearchTimer()
    {
        var timer = DispatcherQueue.CreateTimer();
        timer.Interval = TimeSpan.FromMilliseconds(120);
        timer.IsRepeating = false;
        timer.Tick += async (_, _) => await ApplyFilterAsync();
        return timer;
    }

    private async Task ApplyFilterAsync()
    {
        if (closing || vault is not { } current) return;
        searchCancellation?.Cancel();
        using var cancellation = new CancellationTokenSource();
        searchCancellation = cancellation;
        var token = cancellation.Token;
        var stopwatch = System.Diagnostics.Stopwatch.StartNew();
        var query = SearchBox.Text.Trim();
        var scope = selectedFolder;
        var documents = searchDocuments;
        var openedPath = note?.Path;
        var openedText = note?.Text;
        try
        {
            var matches = query.Length == 0 ? Filter() : await Task.Run(Filter, token);
            if (token.IsCancellationRequested || closing || !ReferenceEquals(current, vault) ||
                !ReferenceEquals(documents, searchDocuments) || scope != selectedFolder ||
                query != SearchBox.Text.Trim()) return;
            updatingLists = true;
            var listStart = stopwatch.ElapsedMilliseconds;
            try
            {
                UpdateFolderNavigation(vaultFolders);
                UpdateNoteList(matches.Select(match => new NoteRow(match.Entry, match.Excerpt,
                    IsPinned(current, match.Entry.Relative))), query);
            }
            finally { updatingLists = false; }
            Trace($"filter query='{query}' matches={matches.Count} in {stopwatch.ElapsedMilliseconds}ms");
            Trace($"list update took {stopwatch.ElapsedMilliseconds - listStart}ms");
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception error) { if (!closing) ShowError(error); }
        finally
        {
            if (ReferenceEquals(searchCancellation, cancellation)) searchCancellation = null;
        }

        List<VaultFolder.Match> Filter()
        {
            var matches = new List<VaultFolder.Match>();
            foreach (var match in documents)
            {
                token.ThrowIfCancellationRequested();
                var entry = match.Entry;
                if (scope is not null && !SamePath(scope, entry.Folder)) continue;
                if (query.Length == 0 || entry.Relative.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                    current.Content(entry, SamePath(entry.Path, openedPath) ? openedText : null)
                        ?.Contains(query, StringComparison.OrdinalIgnoreCase) == true)
                    matches.Add(match);
            }
            return matches;
        }
    }

    private async void ResolveClicked(object sender, RoutedEventArgs args) =>
        await RunWorkspaceActionAsync(ResolveConflictAsync);

    private async Task ResolveConflictAsync()
    {
        if (note is not { } opened) return;
        shownConflictToken = opened.Token;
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
        var previous = note;
        UpdateControls();
        try
        {
            if (previous is not null)
                previous.Text = await editor.PauseAndReadAsync(previous.Token) ?? previous.Text;
            await action();
        }
        catch (Exception error) { ShowError(error); }
        finally
        {
            try
            {
                if (previous is not null) await editor.SetInteractionEnabledAsync(true);
                if (note is not null && !ReferenceEquals(note, previous))
                    await editor.FocusNoteAsync(CurrentMode == "reading");
            }
            catch (Exception error) { if (!closing) ShowError(error); }
            busy = false;
            ScheduleAutosave();
            UpdateControls();
            if (pendingClose && !closing)
            {
                pendingClose = false;
                Close();
            }
        }
    }

    /// <summary>The editor saw different text than expected while merging an outside edit.</summary>
    private void ExternalEditConflict(string token, string text)
    {
        if (closing || note?.Token != token) return;
        note.Text = text;
        diskConflict = true;
        UpdateControls();
    }

    private static bool DiskChanged(MarkdownFile opened)    {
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
        return ParentFolder(relative);
    }

    private static bool SamePath(string? left, string? right) => StringComparer.OrdinalIgnoreCase.Equals(left, right);
}
