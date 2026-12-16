using System.Diagnostics;
using System.Globalization;
using MarkiNotes.Editor;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Windows.ApplicationModel.DataTransfer;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private EditorHost.FormatStatus formatting = new("body", [], false, false, false);
    private EditorHost.NoteStatus metrics = new(0, 0, 1, 1);
    private DispatcherQueueTimer? linkSummaryTimer;
    private string? shownConflictToken;
    private string? displayedPath;
    private double pathBudget;
    private string CurrentMode => preferences.EditorMode;

    private void InitializeEditorControls()
    {
        if (preferences.EditorMode is not ("source" or "livePreview" or "reading"))
            preferences.EditorMode = "livePreview";
        if (preferences.EditingMode is not ("source" or "livePreview"))
            preferences.EditingMode = "livePreview";
        CheckEditorMode();
        editor.ShortcutInvoked += async action => await HandleShortcutAsync(action);
        editor.FormatChanged += (token, value) =>
        {
            if (note?.Token != token) return;
            formatting = value;
            UpdateEditorControls();
        };
        editor.StatusChanged += (token, value) =>
        {
            if (note?.Token != token) return;
            metrics = value;
            UpdateEditorControls();
        };
        EditorStatus.SizeChanged += (_, _) => UpdateStatusPath();
        StatusItems.SizeChanged += (_, _) => UpdateStatusCounts();
        linkSummaryTimer = DispatcherQueue.CreateTimer();
        linkSummaryTimer.IsRepeating = false;
        linkSummaryTimer.Interval = TimeSpan.FromSeconds(5);
        linkSummaryTimer.Tick += (_, _) => ClearLinkSummary();
        Closed += (_, _) => linkSummaryTimer.Stop();
        ResetEditorStatus();
    }

    private void ResetEditorStatus()
    {
        formatting = new("body", [], false, false, false);
        metrics = new(0, 0, 1, 1);
        ClearLinkSummary();
    }

    private async void ModeChanged(object sender, RoutedEventArgs args)
    {
        if (sender is ToggleButton { Tag: string mode }) await ChangeModeAsync(mode);
    }

    private async Task ChangeModeAsync(string mode)
    {
        if (!editorReady || note is null || busy) return;
        preferences.EditorMode = mode;
        if (mode != "reading") preferences.EditingMode = mode;
        CheckEditorMode();
        try
        {
            await editor.SetModeAsync(mode);
            SavePreferences();
        }
        catch (Exception error) { ShowError(error); }
        UpdateEditorControls();
    }

    private void CheckEditorMode()
    {
        foreach (var button in ModePicker.Children.OfType<ToggleButton>())
            button.IsChecked = Equals(button.Tag, CurrentMode);
    }

    private void UpdateEditorControls()
    {
        var hasNote = note is not null;
        FormatButton.IsEnabled = ChecklistButton.IsEnabled = InsertTable.IsEnabled =
            TableActions.IsEnabled = DiagramButton.IsEnabled = AttachButton.IsEnabled = !busy && hasNote && CurrentMode != "reading";
        NoteActionsButton.IsEnabled = !busy && hasNote;
        foreach (var button in ModePicker.Children.OfType<ToggleButton>()) button.IsEnabled = !busy;
        NewFolderButton.IsEnabled = !busy && vault is not null;
        ComposeButton.IsEnabled = editorReady && NewFolderButton.IsEnabled;
        EditorStatus.Visibility = vault is not null ? Visibility.Visible : Visibility.Collapsed;
        PathButton.Visibility = StatusItems.Visibility = ModePicker.Visibility =
            PathStatusDivider.Visibility = ModeStatusDivider.Visibility = hasNote ? Visibility.Visible : Visibility.Collapsed;
        ConflictButton.Visibility = diskConflict ? Visibility.Visible : Visibility.Collapsed;
        Status.Visibility = diskConflict ? Visibility.Collapsed : Visibility.Visible;
        Status.Text = note?.Dirty == true ? "Editing" : "Saved";
        if (diskConflict)
        {
            ClearLinkSummary();
            if (!busy && !closing && note is { } opened && shownConflictToken != opened.Token)
            {
                shownConflictToken = opened.Token;
                DispatcherQueue.TryEnqueue(async () =>
                {
                    if (busy) shownConflictToken = null;
                    else if (diskConflict && !closing && ReferenceEquals(note, opened))
                        await RunWorkspaceActionAsync(ResolveConflictAsync);
                });
            }
        }
        else shownConflictToken = null;
        UpdateStatusPath();
        InsertTable.Visibility = formatting.Table ? Visibility.Collapsed : Visibility.Visible;
        TableActions.Visibility = formatting.Table ? Visibility.Visible : Visibility.Collapsed;
        UpdateStatusCounts();
    }

    private void UpdateStatusCounts()
    {
        var position = CurrentMode == "reading" ? $"{Math.Max(1, (metrics.Words + 219) / 220)} min read"
            : $"Ln {metrics.Line}, Col {metrics.Column}";
        EditorCounts.Text = $"{metrics.Words:N0} words  {metrics.Characters:N0} chars";
        EditorPosition.Text = position;
        EditorCounts.Visibility = !diskConflict && StatusItems.ActualWidth >= 290 ? Visibility.Visible : Visibility.Collapsed;
        EditorPosition.Visibility = !diskConflict && StatusItems.ActualWidth >= 150 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateStatusPath()
    {
        if (note is null || vault is null || EditorStatus.ActualWidth == 0) return;
        var path = Relative(vault, note.Path);
        var width = Math.Clamp(Math.Floor(EditorStatus.ActualWidth * 0.32), 48, 200);
        if (displayedPath == path && pathBudget == width) return;
        displayedPath = path;
        pathBudget = width;
        ToolTipService.SetToolTip(PathButton, path);

        if (Fits(path)) return;
        var name = Path.GetFileName(path);
        var firstSlash = path.IndexOf('/');
        if (firstSlash >= 0 && (Fits($"{path[..firstSlash]}/…/{name}") || Fits($"…/{name}"))) return;
        if (Fits(name)) return;

        var elements = StringInfo.ParseCombiningCharacters(name);
        for (var count = elements.Length - 1; count > 1; count--)
        {
            var front = count / 2;
            if (Fits($"{name[..elements[front]]}…{name[elements[elements.Length - count + front]..]}")) return;
        }
        NotePath.Text = "…";
        PathButton.Width = 48;

        bool Fits(string candidate)
        {
            NotePath.Text = candidate;
            NotePath.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
            var needed = Math.Ceiling(NotePath.DesiredSize.Width) + 24;
            if (needed > width) return false;
            PathButton.Width = Math.Max(48, needed);
            return true;
        }
    }

    private void ShowLinkSummary(int links, int notes)
    {
        LinkSummary.Text = $"Updated {links} {(links == 1 ? "link" : "links")} in {notes} {(notes == 1 ? "note" : "notes")}";
        ToolTipService.SetToolTip(LinkSummary, LinkSummary.Text);
        LinkSummary.Visibility = Visibility.Visible;
        SaveStatus.Visibility = Visibility.Collapsed;
        linkSummaryTimer?.Stop();
        linkSummaryTimer?.Start();
    }

    private void ClearLinkSummary()
    {
        linkSummaryTimer?.Stop();
        LinkSummary.Visibility = Visibility.Collapsed;
        SaveStatus.Visibility = Visibility.Visible;
    }

    private void FormatMenuOpening(object sender, object args)
    {
        FormatMenu.Items.Clear();
        foreach (var (label, action, shortcut) in new[] { ("Bold", "bold", "Ctrl+B"), ("Italic", "italic", "Ctrl+I"),
                     ("Underline", "underline", "Ctrl+U"), ("Strikethrough", "strike", "Ctrl+Shift+S"),
                     ("Highlight", "highlight", "") })
            AddFormatItem(FormatMenu, label, action, formatting.Active.Contains(action), shortcut: shortcut);
        FormatMenu.Items.Add(new MenuFlyoutSeparator());
        foreach (var (label, action) in new[] { ("Title", "title"), ("Heading", "heading"),
                     ("Subheading", "subheading"), ("Body", "body"), ("Monostyled", "mono"),
                     ("Bulleted list", "bullet"), ("Numbered list", "numbered"), ("Block quote", "quote") })
            AddFormatItem(FormatMenu, label, action, formatting.Paragraph == action);
    }

    private void TableMenuOpening(object sender, object args)
    {
        TableMenu.Items.Clear();
        AddFormatItem(TableMenu, "Add row", "add-row");
        AddFormatItem(TableMenu, "Add column", "add-column");
        TableMenu.Items.Add(new MenuFlyoutSeparator());
        AddFormatItem(TableMenu, "Delete row", "delete-row", enabled: formatting.DeleteRow);
        AddFormatItem(TableMenu, "Delete column", "delete-column", enabled: formatting.DeleteColumn);
    }

    private void DiagramMenuOpening(object sender, object args)
    {
        DiagramMenu.Items.Clear();
        foreach (var diagram in new[] { "Flowchart", "Sequence", "Mind Map", "Gantt", "Class" })
            AddFormatItem(DiagramMenu, diagram, $"diagram:{diagram}");
    }

    private void AddFormatItem(MenuFlyout menu, string label, string action, bool? selected = null, bool enabled = true,
        string shortcut = "")
    {
        MenuFlyoutItem item = selected is bool active ? new ToggleMenuFlyoutItem { IsChecked = active } : new MenuFlyoutItem();
        item.Text = label;
        item.KeyboardAcceleratorTextOverride = shortcut;
        item.Tag = action;
        item.IsEnabled = enabled;
        item.Click += FormatClicked;
        menu.Items.Add(item);
    }

    private async void FormatClicked(object sender, RoutedEventArgs args)
    {
        if (busy || CurrentMode == "reading" || note is not { } opened ||
            sender is not FrameworkElement { Tag: string action }) return;
        try { await editor.ApplyFormatAsync(opened.Token, action); }
        catch (Exception error) { ShowError(error); }
    }

    private void PathMenuOpening(object sender, object args)
    {
        var menu = (MenuFlyout)sender;
        menu.Items.Clear();
        if (vault is not { } current || note is not { } opened) return;
        AddPathActions(menu.Items, current, opened.Path);
        AddTerminalAction(menu.Items, current, RelativeFolder(current, opened.Path));
    }

    private void AddPathActions(IList<MenuFlyoutItemBase> items, VaultFolder current, string path)
    {
        AddMenuAction(items, "Copy relative path", () => CopyText(Relative(current, path)));
        AddMenuAction(items, "Copy full path", () => CopyText(path));
        AddMenuAction(items, "Reveal in Explorer", () =>
        {
            using var process = Process.Start("explorer.exe", $"/select,\"{path}\"");
            return Task.CompletedTask;
        });
    }

    private static Task CopyText(string text)
    {
        var data = new DataPackage();
        data.SetText(text);
        Clipboard.SetContent(data);
        return Task.CompletedTask;
    }
}
