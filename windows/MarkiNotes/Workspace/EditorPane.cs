using System.Diagnostics;
using MarkiNotes.Editor;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Windows.ApplicationModel.DataTransfer;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private EditorHost.FormatStatus formatting = new("body", [], false, false, false);
    private EditorHost.NoteStatus metrics = new(0, 0, 1, 1);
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
        EditorStatus.SizeChanged += (_, _) => UpdateStatusCounts();
        ResetEditorStatus();
    }

    private void ResetEditorStatus()
    {
        formatting = new("body", [], false, false, false);
        metrics = new(0, 0, 1, 1);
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
            TableActions.IsEnabled = DiagramButton.IsEnabled = !busy && hasNote && CurrentMode != "reading";
        NoteActionsButton.IsEnabled = !busy && hasNote;
        ComposeButton.IsEnabled = NewFolderButton.IsEnabled = !busy && vault is not null;
        EditorStatus.Visibility = hasNote ? Visibility.Visible : Visibility.Collapsed;
        ConflictButton.Visibility = diskConflict ? Visibility.Visible : Visibility.Collapsed;
        Status.Text = diskConflict ? "Conflict" : note?.Dirty == true ? "Editing" : "Saved";
        NotePath.Text = note is null || vault is null ? "" : Relative(vault, note.Path);
        ToolTipService.SetToolTip(PathButton, NotePath.Text);
        InsertTable.Visibility = formatting.Table ? Visibility.Collapsed : Visibility.Visible;
        TableActions.Visibility = formatting.Table ? Visibility.Visible : Visibility.Collapsed;
        UpdateStatusCounts();
    }

    private void UpdateStatusCounts()
    {
        var position = CurrentMode == "reading" ? $"{Math.Max(1, (metrics.Words + 219) / 220)} min read"
            : $"Ln {metrics.Line}, Col {metrics.Column}";
        EditorCounts.Text = EditorStatus.ActualWidth >= 610
            ? $"{metrics.Words:N0} words · {metrics.Characters:N0} chars · {position}"
            : position;
        EditorCounts.Visibility = diskConflict || EditorStatus.ActualWidth < 375
            ? Visibility.Collapsed : Visibility.Visible;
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

    private void CopyPathClicked(object sender, RoutedEventArgs args)
    {
        if (note is null) return;
        var data = new DataPackage();
        data.SetText(note.Path);
        Clipboard.SetContent(data);
    }

    private void RevealNoteClicked(object sender, RoutedEventArgs args)
    {
        if (note is null) return;
        try
        {
            using var process = Process.Start("explorer.exe", $"/select,\"{note.Path}\"");
        }
        catch (Exception error) { ShowError(error); }
    }
}
