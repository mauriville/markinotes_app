using MarkiNotes.Terminal;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private TerminalHost terminal = null!;

    private void InitializeTerminal()
    {
        terminal = new TerminalHost(TerminalView);
        terminal.ToggleRequested += async () => await ToggleTerminalAsync();
    }

    private async void ToggleTerminalClicked(object sender, RoutedEventArgs args) => await ToggleTerminalAsync();

    private async Task ToggleTerminalAsync()
    {
        if (vault is not { } current || closing) return;
        var visible = TerminalPane.Visibility != Visibility.Visible;
        if (!visible)
        {
            // Move focus off the terminal before it is hidden: WinUI's WebView2 focus handler
            // throws when it tries to move focus into a collapsed view, which kills the process.
            if (note is not null)
            {
                if (CanFocus(EditorView)) EditorView.Focus(FocusState.Programmatic);
                await editor.FocusNoteAsync(CurrentMode == "reading");
            }
            else NoteList.Focus(FocusState.Programmatic);
            SetTerminalVisible(false);
            return;
        }

        SetTerminalVisible(true);
        RestartTerminalButton.IsEnabled = false;
        try
        {
            await terminal.InitializeAsync();
            if (closing || !ReferenceEquals(vault, current) || TerminalPane.Visibility != Visibility.Visible) return;
            if (CanFocus(TerminalView)) TerminalView.Focus(FocusState.Programmatic);
            terminal.Show(TerminalDirectory(current));
            RestartTerminalButton.IsEnabled = true;
        }
        catch (Exception error)
        {
            if (closing || !ReferenceEquals(vault, current)) return;
            SetTerminalVisible(false);
            ShowError(error);
        }
    }

    private void RestartTerminalClicked(object sender, RoutedEventArgs args)
    {
        if (vault is not { } current) return;
        var directory = TerminalDirectory(current);
        terminal.Restart(directory);
        if (CanFocus(TerminalView)) TerminalView.Focus(FocusState.Programmatic);
        terminal.Show(directory);
    }

    private string TerminalDirectory(VaultFolder current)
    {
        var folder = note is not null ? Path.GetDirectoryName(note.Path) :
            selectedFolder is not null ? Path.Combine(current.Root, selectedFolder) : current.Root;
        return Directory.Exists(folder) ? folder! : current.Root;
    }

    private void SetTerminalVisible(bool visible)
    {
        TerminalToggle.IsChecked = visible;
        TerminalPane.Visibility = TerminalDivider.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
        TerminalRow.Height = new GridLength(visible ? TerminalHeight(preferences.TerminalHeight) : 0);
    }

    private double TerminalHeight(double requested) => Math.Clamp(requested, 105, Math.Max(105, EditorArea.ActualHeight - 165));

    private void EditorAreaSizeChanged(object sender, SizeChangedEventArgs args)
    {
        if (TerminalPane.Visibility == Visibility.Visible)
            TerminalRow.Height = new GridLength(TerminalHeight(preferences.TerminalHeight));
    }

    private void ResizeTerminal(object sender, DragDeltaEventArgs args)
    {
        preferences.TerminalHeight = TerminalHeight(TerminalRow.ActualHeight - args.VerticalChange);
        TerminalRow.Height = new GridLength(preferences.TerminalHeight);
    }
}
