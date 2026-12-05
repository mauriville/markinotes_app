using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using MarkiNotes.Editor;
using Microsoft.UI.Dispatching;

namespace MarkiNotes;

public sealed partial class MainWindow : Window
{
    private readonly EditorHost editor;
    private MarkdownFile? note;
    private bool busy;
    private bool editorReady;
    private bool closing;
    private readonly DispatcherQueueTimer autosave;

    public MainWindow()
    {
        InitializeComponent();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(WindowTitleBar);
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Standard;
        WindowTitleBar.LayoutUpdated += (_, _) => UpdateTitleBarRegions();
        editor = new EditorHost(EditorView);
        autosave = DispatcherQueue.CreateTimer();
        autosave.Interval = TimeSpan.FromMilliseconds(450);
        autosave.IsRepeating = false;
        autosave.Tick += (_, _) =>
        {
            if (!busy && !closing && !diskConflict && note?.Dirty == true) Save();
        };
        editor.Changed += (token, text) =>
        {
            if (note?.Token != token) return;
            note.Text = text;
            ScheduleAutosave();
            UpdateControls();
        };
        editor.LinkFollowed += async (target, reveal) => await RunWorkspaceActionAsync(() => FollowLinkAsync(target, reveal));
        editor.LinkStatusRequested += LinkStatusRequested;
        InitializeAttachments();
        InitializeEditorControls();
        InitializeWorkspaceLayout();
        AppWindow.Closing += WindowClosing;
        InitializeVaultWorkspace();
    }

    private async void WorkspaceLoaded(object sender, RoutedEventArgs args)
    {
        Workspace.Loaded -= WorkspaceLoaded;
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            var scale = Workspace.XamlRoot.RasterizationScale;
            presenter.PreferredMinimumWidth = (int)Math.Ceiling(660 * scale);
            presenter.PreferredMinimumHeight = (int)Math.Ceiling(420 * scale);
        }
        await StartEditorAsync();
    }

    private async void RetryEditorClicked(object sender, RoutedEventArgs args)
    {
        RetryEditorButton.IsEnabled = false;
        try
        {
            var parent = (Grid)EditorView.Parent;
            var slot = parent.Children.IndexOf(EditorView);
            var next = new WebView2 { Visibility = Visibility.Collapsed };
            Grid.SetRow(next, Grid.GetRow(EditorView));
            editor.ReplaceFailedView(next);
            parent.Children.RemoveAt(slot);
            parent.Children.Insert(slot, next);
            EditorView = next;
            await StartEditorAsync();
        }
        catch (Exception error) { ShowEditorStartupError(error); }
    }

    private async Task StartEditorAsync()
    {
        try
        {
            await editor.InitializeAsync();
        }
        catch (Exception error)
        {
            if (!closing) ShowEditorStartupError(error);
            return;
        }
        if (closing) return;
        RetryEditorButton.Visibility = Visibility.Collapsed;
        WelcomeNotice.IsOpen = false;
        editorReady = true;
        RenderWelcome();
        if (!string.IsNullOrEmpty(preferences.OpenVault) && Directory.Exists(preferences.OpenVault))
            await RunWorkspaceActionAsync(() => OpenVaultAsync(preferences.OpenVault));
        UpdateControls();
    }

    private void ShowEditorStartupError(Exception error)
    {
        System.Diagnostics.Debug.WriteLine(error);
        RetryEditorButton.Visibility = Visibility.Visible;
        RetryEditorButton.IsEnabled = true;
        ShowError(new InvalidOperationException(
            "The editor couldn’t start. Close any other MarkiNotes windows, then select Retry. If it still fails, check that the WebView2 Runtime is installed."));
    }

    private bool Save()
    {
        autosave.Stop();
        if (note?.Dirty != true) return true;
        if (diskConflict) return false;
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

    private async void WindowClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (closing) return;
        args.Cancel = busy || note is not null;
        if (busy || !args.Cancel) return;

        busy = true;
        UpdateControls();
        try
        {
            if (note is { } opened) opened.Text = await editor.PauseAndReadAsync(opened.Token) ?? opened.Text;
            if (await ConfirmChangesAsync())
            {
                closing = true;
                Close();
            }
        }
        catch (Exception error) { ShowError(error); }
        finally
        {
            if (!closing)
            {
                try { await editor.SetInteractionEnabledAsync(true); }
                catch (Exception error) { ShowError(error); }
            }
            busy = false;
            if (!closing)
            {
                ScheduleAutosave();
                UpdateControls();
            }
        }
    }

    private async Task<bool> ConfirmChangesAsync()
    {
        if (Save() && !diskConflict) return true;
        if (!diskConflict) return false;
        await ResolveConflictAsync();
        return !diskConflict && note?.Dirty != true;
    }

    private void ScheduleAutosave()
    {
        autosave.Stop();
        if (!busy && !diskConflict && note?.Dirty == true) autosave.Start();
    }

    private void UpdateControls()
    {
        if (!editorReady)
        {
            WelcomeOpen.IsEnabled = false;
            WelcomeCreate.IsEnabled = false;
            return;
        }
        WelcomeOpen.IsEnabled = !busy;
        WelcomeCreate.IsEnabled = !busy;
        VaultButton.IsEnabled = editorReady && !busy;
        VaultPane.IsHitTestVisible = !busy;
        SearchBox.IsEnabled = !busy;
        UpdateEditorControls();
    }

    private void ShowError(Exception error)
    {
        var bar = vault is null ? WelcomeNotice : Notice;
        bar.Severity = InfoBarSeverity.Error;
        bar.Message = error.Message;
        bar.IsOpen = true;
    }
}
