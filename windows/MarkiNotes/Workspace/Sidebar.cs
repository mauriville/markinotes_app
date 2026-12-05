using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private readonly Dictionary<string, NavigationViewItem> folderItems = new(StringComparer.OrdinalIgnoreCase);
    private NavigationViewItem? allNotes;

    private void InitializeWorkspaceLayout()
    {
        AddShortcut(VirtualKey.N, VirtualKeyModifiers.Control, "new-note");
        AddShortcut(VirtualKey.N, VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift, "new-folder");
        AddShortcut(VirtualKey.O, VirtualKeyModifiers.Control, "open-vault");
        AddShortcut(VirtualKey.F, VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift, "search");
        AddShortcut(VirtualKey.E, VirtualKeyModifiers.Control, "reading");
        AddShortcut(VirtualKey.S, VirtualKeyModifiers.Control, "save");
        AddShortcut((VirtualKey)0xC0, VirtualKeyModifiers.Control, "terminal"); // VK_OEM_3 (backtick on US keyboards)
        var delete = new KeyboardAccelerator { Key = VirtualKey.Delete, ScopeOwner = NoteList };
        delete.Invoked += async (_, args) =>
        {
            if (NoteList.SelectedItem is not ListViewItem { Tag: NoteRow row }) return;
            args.Handled = true;
            await RunWorkspaceActionAsync(() => TrashNoteAsync(row.Entry));
        };
        NoteList.KeyboardAccelerators.Add(delete);
        VaultPane.SizeChanged += (_, _) => ApplyColumnWidths();
        RenderWorkspace();
        UpdateControls();

        void AddShortcut(VirtualKey key, VirtualKeyModifiers modifiers, string action)
        {
            var shortcut = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
            shortcut.Invoked += async (_, args) =>
            {
                args.Handled = true;
                await HandleShortcutAsync(action);
            };
            Workspace.KeyboardAccelerators.Add(shortcut);
        }
    }

    private Task HandleShortcutAsync(string action)
    {
        if (busy) return Task.CompletedTask;
        if (action == "search" && vault is not null)
        {
            SearchBox.Focus(FocusState.Keyboard);
            return Task.CompletedTask;
        }
        return action switch
        {
            "new-note" => RunWorkspaceActionAsync(NewNoteAsync),
            "new-folder" => RunWorkspaceActionAsync(NewFolderAsync),
            "open-vault" => RunWorkspaceActionAsync(() => PickVaultAsync(create: false)),
            "reading" when note is not null => ChangeModeAsync(CurrentMode == "reading" ? preferences.EditingMode : "reading"),
            "save" => RunWorkspaceActionAsync(async () => { await ConfirmChangesAsync(); }),
            "terminal" => ToggleTerminalAsync(),
            _ => Task.CompletedTask
        };
    }

    private void RenderWorkspace()
    {
        folderItems.Clear();
        allNotes = null;
        var visible = vault is null ? Visibility.Collapsed : Visibility.Visible;
        VaultPane.Visibility = SearchBox.Visibility = SidebarToggle.Visibility = visible;
        WelcomePane.Visibility = vault is null ? Visibility.Visible : Visibility.Collapsed;
        VaultHeading.Text = vault is null ? "" : VaultName(vault.Root);
        VaultSubtitle.Text = VaultHeading.Text;
        ApplyColumnWidths();
        RenderWelcome();
    }

    private void RenderWelcome()
    {
        WelcomeRecents.Children.Clear();
        var paths = preferences.Recents.Where(Directory.Exists).Take(4).ToArray();
        if (paths.Length == 0) return;
        WelcomeRecents.Children.Add(new TextBlock
        {
            Text = "Recent vaults", HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 8, 0, 4)
        });
        foreach (var path in paths)
        {
            var button = new HyperlinkButton
            {
                Content = VaultName(path), HorizontalAlignment = HorizontalAlignment.Center
            };
            ToolTipService.SetToolTip(button, path);
            button.Click += async (_, _) => await RunWorkspaceActionAsync(() => OpenVaultAsync(path));
            WelcomeRecents.Children.Add(button);
        }
    }

    private static string VaultName(string root) =>
        Path.GetFileName(Path.TrimEndingDirectorySeparator(root)) is { Length: > 0 } name ? name : root;

    private async void OpenVaultClicked(object sender, RoutedEventArgs args) =>
        await RunWorkspaceActionAsync(() => PickVaultAsync(create: false));

    private async void CreateVaultClicked(object sender, RoutedEventArgs args) =>
        await RunWorkspaceActionAsync(() => PickVaultAsync(create: true));

    private void UpdateFolderNavigation(IReadOnlyList<string> folders)
    {
        if (allNotes is null || !vaultFolders.SequenceEqual(folders))
        {
            var expanded = folderItems.Where(pair => pair.Value.IsExpanded).Select(pair => pair.Key)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            FolderNavigation.MenuItems.Clear();
            folderItems.Clear();
            allNotes = new NavigationViewItem { Content = "All notes", Icon = new SymbolIcon(Symbol.AllApps) };
            FolderNavigation.MenuItems.Add(allNotes);
            foreach (var path in folders)
            {
                var item = new NavigationViewItem
                {
                    Content = Path.GetFileName(path), Tag = path, Icon = new SymbolIcon(Symbol.Folder)
                };
                ToolTipService.SetToolTip(item, path);
                folderItems.Add(path, item);
                var separator = path.LastIndexOf('/');
                if (separator >= 0 && folderItems.TryGetValue(path[..separator], out var parent))
                    parent.MenuItems.Add(item);
                else
                    FolderNavigation.MenuItems.Add(item);
            }
            foreach (var path in expanded)
                if (folderItems.TryGetValue(path, out var item)) item.IsExpanded = true;
        }
        vaultFolders = folders;
        FolderNavigation.SelectedItem = selectedFolder is not null && folderItems.TryGetValue(selectedFolder, out var selected)
            ? selected : allNotes;
        NotesHeading.Text = selectedFolder is null ? "All notes" : Path.GetFileName(selectedFolder);
    }

    private void FolderChanged(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        if (updatingLists || busy || args.SelectedItem is not NavigationViewItem item) return;
        selectedFolder = item.Tag as string;
        NotesHeading.Text = selectedFolder is null ? "All notes" : Path.GetFileName(selectedFolder);
        vault?.Invalidate();
    }

    private void SidebarSizeChanged(object sender, SizeChangedEventArgs args) =>
        FolderNavigation.OpenPaneLength = Math.Max(0, args.NewSize.Width);

    private void ToggleSidebar(object sender, RoutedEventArgs args)
    {
        preferences.SidebarHidden = Sidebar.Visibility == Visibility.Visible;
        ApplyColumnWidths();
        SavePreferences();
    }

    private void ApplyColumnWidths()
    {
        var width = VaultPane.ActualWidth;
        var sidebarVisible = !preferences.SidebarHidden;
        Sidebar.Visibility = SidebarDivider.Visibility = sidebarVisible ? Visibility.Visible : Visibility.Collapsed;
        var available = width > 0 ? Math.Max(185, width - 320) : 900;
        var sidebar = sidebarVisible ? Math.Clamp(preferences.SidebarWidth, 155, Math.Max(155, available - 185)) : 0;
        SidebarColumn.Width = new GridLength(sidebar);
        NotesColumn.Width = new GridLength(Math.Clamp(preferences.NotesWidth, 185, Math.Max(185, available - sidebar)));
    }

    private void ResizeSidebar(object sender, DragDeltaEventArgs args)
    {
        preferences.SidebarWidth = Math.Clamp(SidebarColumn.ActualWidth + args.HorizontalChange, 155,
            Math.Max(155, VaultPane.ActualWidth - NotesColumn.ActualWidth - 320));
        ApplyColumnWidths();
    }

    private void ResizeNotes(object sender, DragDeltaEventArgs args)
    {
        preferences.NotesWidth = Math.Clamp(NotesColumn.ActualWidth + args.HorizontalChange, 185,
            Math.Max(185, VaultPane.ActualWidth - SidebarColumn.ActualWidth - 320));
        ApplyColumnWidths();
    }

    private void SaveWorkspaceLayout(object sender, DragCompletedEventArgs args) => SavePreferences();

    private void SavePreferences()
    {
        try { preferences.Save(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { ShowError(error); }
    }
}
