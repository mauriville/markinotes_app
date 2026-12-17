using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Windows.ApplicationModel.DataTransfer;

namespace MarkiNotes.Terminal;

internal sealed class TerminalHost(WebView2 view)
{
    private const string Host = "terminal.markinotes.invalid";
    private const string Page = $"https://{Host}/index.html";
    private Task? initialization;
    private readonly TaskCompletionSource ready = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private Session? session;
    private string? directory;
    private short columns = 80;
    private short rows = 24;
    private bool closed;
    private ThemePalette.Theme theme = ThemePalette.Options[0];

    public event Action? ToggleRequested;

    public Task InitializeAsync() => initialization ??= InitializeViewAsync();

    private async Task InitializeViewAsync()
    {
        var folder = Path.Combine(AppData.DirectoryPath, "WebView2");
        var environment = await CoreWebView2Environment.CreateWithOptionsAsync(null, folder, null);
        if (closed) return;
        await view.EnsureCoreWebView2Async(environment);
        if (closed) return;
        var browser = view.CoreWebView2 ?? throw new InvalidOperationException("The terminal browser could not start.");
        browser.Settings.AreDefaultContextMenusEnabled = false;
        browser.Settings.AreDevToolsEnabled = false;
        browser.Settings.AreHostObjectsAllowed = false;
        browser.SetVirtualHostNameToFolderMapping(Host, Path.Combine(AppContext.BaseDirectory, "terminal"),
            CoreWebView2HostResourceAccessKind.Deny);
        browser.NavigationStarting += (_, args) => args.Cancel = args.Uri != Page;
        browser.FrameNavigationStarting += (_, args) => args.Cancel = true;
        browser.NewWindowRequested += (_, args) => args.Handled = true;
        browser.WebMessageReceived += Receive;
        browser.NavigationCompleted += (_, args) =>
        {
            if (!args.IsSuccess) ready.TrySetException(new InvalidOperationException($"Terminal load failed: {args.WebErrorStatus}."));
        };
        browser.Navigate(Page);
        await ready.Task.WaitAsync(TimeSpan.FromSeconds(15));
        SendTheme();
    }

    internal void SetTheme(ThemePalette.Theme next)
    {
        theme = next;
        if (ready.Task.IsCompletedSuccessfully) SendTheme();
    }

    private void SendTheme() => Send(new JsonObject
    {
        ["type"] = "theme",
        ["light"] = $"#{theme.Light:x6}",
        ["dark"] = $"#{theme.Dark:x6}"
    });

    public void Show(string initialDirectory)
    {
        if (directory is null) Start(initialDirectory);
        Send(new JsonObject { ["type"] = "focus" });
    }

    public void Restart(string initialDirectory) => Start(initialDirectory);

    private void Start(string initialDirectory)
    {
        Stop();
        directory = initialDirectory;
        Send(new JsonObject { ["type"] = "clear" });
        try
        {
            var console = PseudoConsole.Start(PowerShellPath(), "-NoLogo", initialDirectory, columns, rows);
            var current = new Session(console);
            session = current;
            _ = PumpInputAsync(current);
            _ = ReadSessionAsync(current);
        }
        catch (Exception error) { WriteLine($"Could not start PowerShell: {error.Message}. Press Enter to retry."); }
    }

    public void Stop()
    {
        directory = null;
        if (session is not { } previous) return;
        session = null;
        previous.Input.Writer.TryComplete();
        previous.Console.Dispose();
    }

    public void Close()
    {
        closed = true;
        ready.TrySetCanceled();
        Stop();
        view.Close();
    }

    private static string PowerShellPath()
    {
        var installed = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "PowerShell", "7", "pwsh.exe");
        if (File.Exists(installed)) return installed;
        foreach (var folder in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
        {
            var path = folder.Trim().Trim('"');
            if (!Path.IsPathFullyQualified(path)) continue;
            var candidate = Path.Combine(path, "pwsh.exe");
            if (File.Exists(candidate)) return candidate;
        }
        return Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
    }

    private static async Task PumpInputAsync(Session current)
    {
        await Task.Run(async () =>
        {
            try
            {
                await foreach (var input in current.Input.Reader.ReadAllAsync()) current.Console.Write(input);
            }
            catch (Exception error) when (error is IOException or ObjectDisposedException) { }
        });
    }

    private async Task ReadSessionAsync(Session current)
    {
        try
        {
            var exitCode = await current.Console.ReadToExitAsync(text =>
            {
                var posted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                if (!view.DispatcherQueue.TryEnqueue(() =>
                    {
                        try
                        {
                            if (ReferenceEquals(session, current)) Send(new JsonObject { ["type"] = "output", ["text"] = text });
                            posted.TrySetResult();
                        }
                        catch (Exception error) { posted.TrySetException(error); }
                    })) posted.TrySetResult();
                return posted.Task;
            });
            if (!ReferenceEquals(session, current)) return;
            session = null;
            WriteLine($"Process exited with code {exitCode}. Press Enter to restart.");
        }
        catch (Exception error)
        {
            if (!ReferenceEquals(session, current)) return;
            session = null;
            WriteLine($"The terminal stopped: {error.Message}. Press Enter to restart.");
        }
        finally { current.Input.Writer.TryComplete(); }
    }

    private void Send(JsonObject message)
    {
        if (!closed) view.CoreWebView2?.PostWebMessageAsJson(message.ToJsonString());
    }

    private void WriteLine(string text) => Send(new JsonObject { ["type"] = "output", ["text"] = $"\r\n{text}\r\n" });

    private async void Receive(CoreWebView2 sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        if (closed || args.Source != Page) return;
        try
        {
            using var document = JsonDocument.Parse(args.WebMessageAsJson);
            var message = document.RootElement;
            var type = message.GetProperty("type").GetString();
            switch (type)
            {
                case "ready":
                case "resize":
                    columns = (short)Math.Clamp(message.GetProperty("cols").GetInt32(), 2, 500);
                    rows = (short)Math.Clamp(message.GetProperty("rows").GetInt32(), 1, 300);
                    if (type == "ready") ready.TrySetResult();
                    else session?.Console.Resize(columns, rows);
                    break;
                case "input" when message.GetProperty("text").GetString() is { Length: > 0 and <= 1_000_000 } input:
                    if (session is { } current) current.Input.Writer.TryWrite(input);
                    else if (input == "\r" && directory is { } folder) Start(folder);
                    break;
                case "toggle":
                    ToggleRequested?.Invoke();
                    break;
                case "copy" when message.GetProperty("text").GetString() is { } selected:
                    var copy = new DataPackage();
                    copy.SetText(selected);
                    Clipboard.SetContent(copy);
                    Clipboard.Flush();
                    break;
                case "paste":
                    var clipboard = Clipboard.GetContent();
                    if (!clipboard.Contains(StandardDataFormats.Text)) break;
                    var text = await clipboard.GetTextAsync();
                    if (text.Length <= 1_000_000) Send(new JsonObject { ["type"] = "paste", ["text"] = text });
                    break;
                case "link" when Uri.TryCreate(message.GetProperty("uri").GetString(), UriKind.Absolute, out var uri) &&
                                 uri.Scheme is "http" or "https":
                    using (Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true })) { }
                    break;
            }
        }
        catch (Exception error) { if (!closed) WriteLine(error.Message); }
    }

    private sealed record Session(PseudoConsole Console)
    {
        public Channel<string> Input { get; } = Channel.CreateUnbounded<string>(
            new UnboundedChannelOptions { SingleReader = true, SingleWriter = true });
    }
}
