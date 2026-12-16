using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using MarkiNotes.Editor;
using Microsoft.UI.Dispatching;

namespace MarkiNotes;

public sealed partial class MainWindow : Window
{
    private readonly EditorHost editor;
    private readonly ColorThemes colors;
    private MarkdownFile? note;
    private bool busy;
    private bool editorReady;
    private bool closing;
    private bool pendingClose;
    private readonly DispatcherQueueTimer autosave;

    public MainWindow()
    {
        var theme = ThemePalette.Find(preferences.ColorTheme);
        colors = new ColorThemes(theme);
        InitializeComponent();
        Activated += (_, args) => colors.SetWindowActive(args.WindowActivationState != WindowActivationState.Deactivated);
        AppWindow.SetIcon(System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "MarkiNotes.ico"));
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(WindowTitleBar);
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Standard;
        WindowTitleBar.LayoutUpdated += (_, _) => UpdateTitleBarRegions();
        InitializeTerminal();
        terminal.SetTheme(theme);
        editor = new EditorHost(EditorView, theme.Id);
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
        editor.ExternalConflict += ExternalEditConflict;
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
            presenter.PreferredMinimumWidth = (int)Math.Ceiling(760 * scale);
            presenter.PreferredMinimumHeight = (int)Math.Ceiling(420 * scale);
        }
        if (!string.IsNullOrEmpty(preferences.OpenVault) && Directory.Exists(preferences.OpenVault))
            await RunWorkspaceActionAsync(() => OpenVaultAsync(preferences.OpenVault));
        await StartEditorAsync();
    }

    private async void RetryEditorClicked(object sender, RoutedEventArgs args)
    {
        RetryEditorButton.IsEnabled = RetryInVaultButton.IsEnabled = false;
        try
        {
            var parent = (Grid)EditorView.Parent;
            var slot = parent.Children.IndexOf(EditorView);
            var failed = EditorView;
            // Never close a WebView2 while XAML focus could still move into it; that throws inside
            // WinUI's focus handler and terminates the process.
            if (failed.FocusState != FocusState.Unfocused) FocusAwayFromWebView();
            var next = new WebView2 { Visibility = Visibility.Collapsed };
            Grid.SetRow(next, Grid.GetRow(failed));
            // Take the failed browser out of the tree before closing it: a closed WebView2 that still
            // receives focus makes WinUI throw from inside its focus handler and terminate the app.
            parent.Children.RemoveAt(slot);
            parent.Children.Insert(slot, next);
            EditorView = next;
            editor.ReplaceFailedView(next, failed);
            await StartEditorAsync();
        }
        catch (Exception error) { ShowEditorStartupError(error); }
    }

    private async Task StartEditorAsync()
    {
        EditorLoading.Visibility = Visibility.Visible;
        EditorLoading.IsActive = true;
        EmptyState.Visibility = Visibility.Collapsed;
        try
        {
            await editor.InitializeAsync();
        }
        catch (Exception error)
        {
            if (!closing) ShowEditorStartupError(error);
            return;
        }
        finally
        {
            EditorLoading.IsActive = false;
            EditorLoading.Visibility = Visibility.Collapsed;
            EmptyState.Visibility = note is null ? Visibility.Visible : Visibility.Collapsed;
        }
        if (closing) return;
        WelcomeStartupNotice.IsOpen = EditorStartupNotice.IsOpen = false;
        editorReady = true;
        UpdateControls();
        try
        {
            if (links is { } index) await editor.SetNoteNamesAsync(index.Completions);
            if (NoteList.SelectedItem is NoteItem selected)
                await RunWorkspaceActionAsync(async () => { await SelectNoteAsync(selected.Entry); });
        }
        catch (Exception error) { if (!closing) ShowError(error); }
    }

    private void ShowEditorStartupError(Exception error)
    {
        System.Diagnostics.Debug.WriteLine(error);
        RetryEditorButton.IsEnabled = RetryInVaultButton.IsEnabled = true;
        WelcomeStartupNotice.Message = EditorStartupNotice.Message =
            "The editor couldn’t start. You can still browse vaults. Close any other MarkiNotes windows and select Retry to edit notes.";
        WelcomeStartupNotice.IsOpen = EditorStartupNotice.IsOpen = true;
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
        Trace($"close requested busy={busy} note={(note is null ? "none" : note.Path)} dirty={note?.Dirty} conflict={diskConflict}");
        if (busy)
        {
            // A workspace action is running; close once it finishes instead of ignoring the request.
            args.Cancel = true;
            pendingClose = true;
            return;
        }
        args.Cancel = note is not null;
        if (!args.Cancel) return;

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
        WelcomeOpen.IsEnabled = !busy;
        WelcomeCreate.IsEnabled = !busy;
        VaultButton.IsEnabled = !busy;
        VaultPane.IsHitTestVisible = !busy;
        SearchBox.IsEnabled = !busy;
        UpdateEditorControls();
    }

    private void ShowError(Exception error, string? context = null)
    {
        Trace($"error {context}: {error}");
        var bar = vault is null ? WelcomeNotice : Notice;
        bar.Severity = InfoBarSeverity.Error;
        var detail = string.IsNullOrWhiteSpace(error.Message)
            ? $"{error.GetType().Name} (0x{error.HResult:X8})"
            : error.Message;
        bar.Message = context is null ? detail : $"{context}: {detail}";
        bar.IsOpen = true;
    }

    /// <summary>Parks keyboard focus somewhere that cannot upset WinUI's WebView2 focus handling.</summary>
    private void FocusAwayFromWebView()
    {
        if (NoteList.Visibility == Visibility.Visible && NoteList.Items.Count > 0) NoteList.Focus(FocusState.Programmatic);
        else if (WelcomeOpen.IsLoaded) WelcomeOpen.Focus(FocusState.Programmatic);
        else SidebarToggle.Focus(FocusState.Programmatic);
    }

    /// <summary>A WebView2 can only take focus once its controller exists and it is visible.</summary>
    private static bool CanFocus(WebView2 view) =>
        view.IsLoaded && view.Visibility == Visibility.Visible && view.ActualHeight > 0 && view.CoreWebView2 is not null;

    private static void Trace(string message)
    {
        if (Environment.GetEnvironmentVariable("MARKINOTES_TRACE") != "1") return;
        try
        {
            File.AppendAllText(Path.Combine(AppData.DirectoryPath, "session.log"),
                $"{DateTime.Now:HH:mm:ss.fff} {message}{Environment.NewLine}");
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
