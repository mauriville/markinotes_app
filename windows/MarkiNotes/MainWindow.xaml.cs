using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using MarkiNotes.Editor;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace MarkiNotes;

public sealed partial class MainWindow : Window
{
    private readonly EditorHost editor;
    private MarkdownFile? note;
    private bool busy;
    private bool editorReady;
    private bool closing;

    public MainWindow()
    {
        InitializeComponent();
        editor = new EditorHost(EditorView);
        editor.Changed += (token, text) =>
        {
            if (note?.Token != token) return;
            note.Text = text;
            UpdateControls();
        };
        editor.LinkFollowed += async target => await RunWorkspaceActionAsync(() => FollowLinkAsync(target));
        editor.LinkStatusRequested += LinkStatusRequested;
        AppWindow.Closing += WindowClosing;
        InitializeVaultWorkspace();
    }

    private async void WorkspaceLoaded(object sender, RoutedEventArgs args)
    {
        Workspace.Loaded -= WorkspaceLoaded;
        try
        {
            await editor.InitializeAsync();
            editorReady = true;
            UpdateControls();
        }
        catch (Exception error)
        {
            Status.Text = "Editor unavailable";
            ShowError(error);
        }
    }

    private async void OpenClicked(object sender, RoutedEventArgs args)
    {
        busy = true;
        UpdateControls();
        try
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".md");
            picker.FileTypeFilter.Add(".markdown");
            InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
            var file = await picker.PickSingleFileAsync();
            if (file is null || !await ConfirmChangesAsync()) return;

            var next = MarkdownFile.Open(file.Path);
            await LoadNoteAsync(next);
            SetVault(null);
        }
        catch (Exception error)
        {
            ShowError(error);
        }
        finally
        {
            busy = false;
            UpdateControls();
        }
    }

    private async void SaveClicked(object sender, RoutedEventArgs args)
    {
        if (!Save() && note is not null && DiskChanged(note))
            await RunWorkspaceActionAsync(ResolveConflictAsync);
    }

    private bool Save()
    {
        try
        {
            note?.Save();
            Notice.IsOpen = false;
            UpdateControls();
            return true;
        }
        catch (Exception error)
        {
            ShowError(error);
            diskConflict = note is not null && DiskChanged(note);
            UpdateControls();
            return false;
        }
    }

    private async void ModeChanged(object sender, SelectionChangedEventArgs args)
    {
        if (editorReady) await editor.SetModeAsync(CurrentMode);
    }

    private string CurrentMode => (string)((ComboBoxItem)ModePicker.SelectedItem).Tag;

    private async void WindowClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (closing) return;
        args.Cancel = busy || note?.Dirty == true;
        if (busy || !args.Cancel) return;

        busy = true;
        UpdateControls();
        try
        {
            if (await ConfirmChangesAsync())
            {
                closing = true;
                Close();
            }
        }
        finally
        {
            busy = false;
            if (!closing) UpdateControls();
        }
    }

    private async Task<bool> ConfirmChangesAsync()
    {
        if (note?.Dirty != true) return true;
        var dialog = new ContentDialog
        {
            XamlRoot = Workspace.XamlRoot,
            Title = "Save changes?",
            Content = Path.GetFileName(note.Path),
            PrimaryButtonText = "Save",
            SecondaryButtonText = "Discard changes",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary
        };
        return await dialog.ShowAsync() switch
        {
            ContentDialogResult.Primary => Save(),
            ContentDialogResult.Secondary => true,
            _ => false
        };
    }

    private void UpdateControls()
    {
        OpenButton.IsEnabled = editorReady && !busy;
        VaultButton.IsEnabled = editorReady && !busy;
        VaultPane.IsHitTestVisible = !busy;
        SaveButton.IsEnabled = !busy && note?.Dirty == true;
        ConflictButton.Visibility = diskConflict ? Visibility.Visible : Visibility.Collapsed;
        ConflictButton.IsEnabled = !busy;
        ModePicker.IsEnabled = !busy && note is not null;
        Status.Text = note is null ? vault?.Root ?? "No file open" :
            $"{note.Path}  ·  {(diskConflict ? "Changed on disk" : note.Dirty ? "Unsaved" : "Saved")}";
    }

    private void ShowError(Exception error)
    {
        Notice.Severity = InfoBarSeverity.Error;
        Notice.Message = error.Message;
        Notice.IsOpen = true;
    }
}
