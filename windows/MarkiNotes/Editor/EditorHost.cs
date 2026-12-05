using System.Text.Json;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;

namespace MarkiNotes.Editor;

internal sealed class EditorHost(WebView2 view)
{
    private const string Host = "editor.markinotes.invalid";
    private const string Page = $"https://{Host}/index.html";
    private readonly TaskCompletionSource ready = new(TaskCreationOptions.RunContinuationsAsynchronously);

    public event Action<string, string>? Changed;
    public event Action<string>? LinkFollowed;
    public event Action<string, string, string>? LinkStatusRequested;
    public event Action<string>? ShortcutInvoked;
    public event Action<string, FormatStatus>? FormatChanged;
    public event Action<string, NoteStatus>? StatusChanged;

    internal sealed record FormatStatus(string Paragraph, string[] Active, bool Table, bool DeleteRow, bool DeleteColumn);
    internal sealed record NoteStatus(int Words, int Characters, int Line, int Column);

    public async Task InitializeAsync()
    {
        var dataFolder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "MarkiNotes", "WebView2");
        var environment = await CoreWebView2Environment.CreateWithOptionsAsync(null, dataFolder, null);
        await view.EnsureCoreWebView2Async(environment);
        var browser = view.CoreWebView2;
        browser.Settings.AreHostObjectsAllowed = false;
        browser.Settings.AreDefaultContextMenusEnabled = false;
        browser.Settings.AreDevToolsEnabled = false;
        browser.SetVirtualHostNameToFolderMapping(Host, Path.Combine(AppContext.BaseDirectory, "editor"),
            CoreWebView2HostResourceAccessKind.Deny);
        browser.NavigationStarting += (_, args) => args.Cancel = args.Uri != Page;
        browser.FrameNavigationStarting += (_, args) => args.Cancel = true;
        browser.NewWindowRequested += (_, args) => args.Handled = true;
        browser.WebMessageReceived += Receive;
        browser.NavigationCompleted += (_, args) =>
        {
            if (!args.IsSuccess && args.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled)
                ready.TrySetException(new InvalidOperationException($"Could not load the editor: {args.WebErrorStatus}."));
        };
        browser.Navigate(Page);
        await ready.Task.WaitAsync(TimeSpan.FromSeconds(15));
        await view.ExecuteScriptAsync("""
            window.addEventListener("keydown", event => {
              if (!event.ctrlKey || event.altKey || event.metaKey || event.isComposing) return;
              const key = event.key.toLowerCase();
              const action = event.shiftKey
                ? { n: "new-folder", f: "search" }[key]
                : { n: "new-note", o: "open-vault", e: "reading", s: "save" }[key];
              if (!action) return;
              event.preventDefault();
              event.stopImmediatePropagation();
              if (!event.repeat) window.chrome.webview.postMessage({ type: "shortcut", action });
            }, true);
            """);
    }

    public Task LoadAsync(string token, string text) =>
        view.ExecuteScriptAsync($"window.loadNote({JsonSerializer.Serialize(new { token, text, focus = true })})").AsTask();

    public Task SetModeAsync(string mode) =>
        view.ExecuteScriptAsync($"window.setMode({JsonSerializer.Serialize(mode)})").AsTask();

    public Task SetNoteNamesAsync(string[] names) => CallAsync("setNoteNames", (object)names);
    public Task RevealAnchorAsync(string fragment) => CallAsync("revealAnchor", fragment);
    public Task SetInteractionEnabledAsync(bool enabled) =>
        view.ExecuteScriptAsync($"document.body.inert = {(enabled ? "false" : "true")}").AsTask();
    public async Task<string?> PauseAndReadAsync(string token)
    {
        var result = await view.ExecuteScriptAsync(
            $"document.body.inert = true; window.noteSnapshot({JsonSerializer.Serialize(token)})");
        return JsonSerializer.Deserialize<string>(result);
    }
    public Task FocusNoteAsync(bool reading) => view.ExecuteScriptAsync(reading
        ? "document.querySelector('#preview').focus({ preventScroll: true })"
        : "document.querySelector('.cm-content')?.focus({ preventScroll: true })").AsTask();
    public Task ResolveLinkStatusAsync(string token, string id, bool missing) =>
        CallAsync("resolveLinkStatus", token, id, missing);
    public Task ApplyFormatAsync(string token, string action) => CallAsync("applyFormat", token, action);

    private Task CallAsync(string function, params object[] arguments) =>
        view.ExecuteScriptAsync($"window.{function}(...{JsonSerializer.Serialize(arguments)})").AsTask();

    private void Receive(CoreWebView2 sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        if (args.Source != Page) return;

        using var document = JsonDocument.Parse(args.WebMessageAsJson);
        var message = document.RootElement;
        switch (ReadString(message, "type"))
        {
            case "ready":
                ready.TrySetResult();
                break;
            case "change" when ReadString(message, "token") is { } token &&
                               ReadString(message, "text") is { } text:
                Changed?.Invoke(token, text);
                break;
            case "link" when ReadString(message, "url") is { } target:
                LinkFollowed?.Invoke(target);
                break;
            case "link-status" when ReadString(message, "token") is { } linkToken &&
                                    ReadString(message, "id") is { } id &&
                                    ReadString(message, "url") is { } link:
                LinkStatusRequested?.Invoke(linkToken, id, link);
                break;
            case "format" when ReadString(message, "token") is { } formatToken:
                FormatChanged?.Invoke(formatToken, new(ReadString(message, "paragraph") ?? "body",
                    (ReadString(message, "active") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries),
                    ReadString(message, "table") == "yes", ReadString(message, "deleteRow") == "yes",
                    ReadString(message, "deleteColumn") == "yes"));
                break;
            case "status" when ReadString(message, "token") is { } statusToken:
                StatusChanged?.Invoke(statusToken, new(Number("words"), Number("characters"), Number("line"), Number("column")));
                break;
            case "shortcut" when ReadString(message, "action") is { } action:
                ShortcutInvoked?.Invoke(action);
                break;
        }

        int Number(string property) => int.TryParse(ReadString(message, property), out var value) ? value : 0;
    }

    private static string? ReadString(JsonElement message, string name) =>
        message.ValueKind == JsonValueKind.Object && message.TryGetProperty(name, out var value) &&
        value.ValueKind == JsonValueKind.String ? value.GetString() : null;
}
