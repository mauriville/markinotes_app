using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;
using WinRT.Interop;

namespace MarkiNotes;

public partial class App : Application
{
    private Window? window;
    private AppInstance? instance;

    public App() => InitializeComponent();

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        var identity = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(AppData.DirectoryPath.ToUpperInvariant())));
        var current = AppInstance.GetCurrent();
        var primary = AppInstance.FindOrRegisterForKey("MarkiNotes-" + identity);
        if (!primary.IsCurrent)
        {
            AllowSetForegroundWindow(primary.ProcessId);
            try { await primary.RedirectActivationToAsync(current.GetActivatedEventArgs()); }
            finally { Exit(); }
            return;
        }

        window = new MainWindow();
        instance = primary;
        instance.Activated += ForwardActivation;
        window.Closed += (_, _) => instance.Activated -= ForwardActivation;
        ShowWindow();
    }

    private void ForwardActivation(object? sender, AppActivationArguments args) =>
        window?.DispatcherQueue.TryEnqueue(ShowWindow);

    private void ShowWindow()
    {
        if (window is null) return;
        if (window.AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter)
            presenter.Restore();
        window.Activate();
        SetForegroundWindow(WindowNative.GetWindowHandle(window));
    }

    [DllImport("user32.dll")]
    private static extern bool AllowSetForegroundWindow(uint processId);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(nint windowHandle);
}
