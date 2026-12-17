using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;

namespace MarkiNotes.Editor;

internal sealed class EditorHost(WebView2 view, string colorTheme)
{
    private const string Host = "editor.markinotes.invalid";
    private const string Page = $"https://{Host}/index.html";
    private TaskCompletionSource? ready;
    private readonly VaultMedia media = new();

    public event Action<string, string>? Changed;
    public event Action<string, string>? ExternalConflict;
    public event Action<string, bool>? LinkFollowed;
    public event Action<string, string, string>? LinkStatusRequested;
    public event Action<string>? ShortcutInvoked;
    public event Action<string, FormatStatus>? FormatChanged;
    public event Action<string, NoteStatus>? StatusChanged;
    public event Action<string, string, string, bool>? AttachmentRequested;
    public event Action<string>? FilesPasted;
    public event Action<string, string, string[]>? FilesDropped;
    public event Action<string, string, string, string>? ImagePasted;

    internal sealed record FormatStatus(string Paragraph, string[] Active, bool Table, bool DeleteRow, bool DeleteColumn);
    internal sealed record NoteStatus(int Words, int Characters, int Line, int Column);

    public async Task InitializeAsync()
    {
        if (view.CoreWebView2 is null)
        {
            view.DefaultBackgroundColor = Microsoft.UI.Colors.Transparent;
            var dataFolder = Path.Combine(AppData.DirectoryPath, "WebView2");
            Directory.CreateDirectory(dataFolder);
            var environment = await CoreWebView2Environment.CreateWithOptionsAsync(null, dataFolder, null);
            Exception? initializationError = null;
            void CaptureError(WebView2 sender, CoreWebView2InitializedEventArgs args) => initializationError = args.Exception;
            view.CoreWebView2Initialized += CaptureError;
            try { await view.EnsureCoreWebView2Async(environment); }
            finally { view.CoreWebView2Initialized -= CaptureError; }
            if (view.CoreWebView2 is null)
                throw new InvalidOperationException("WebView2 did not create an editor browser.", initializationError);
        }

        var browser = view.CoreWebView2;
        ConfigureBrowser(browser);
        ready = new(TaskCreationOptions.RunContinuationsAsynchronously);
        await browser.AddScriptToExecuteOnDocumentCreatedAsync(
            $"window.initialColorTheme = {JsonSerializer.Serialize(colorTheme, BridgeJson.Default.String)};");
        browser.Navigate(Page);
        await ready.Task.WaitAsync(TimeSpan.FromSeconds(15));
        await SetThemeAsync(colorTheme);
        await InstallShortcutsAsync();
    }

    public void ReplaceFailedView(WebView2 next, WebView2 failed)
    {
        ready?.TrySetCanceled();
        ready = null;
        media.Clear();
        view = next;
        failed.Close();
    }

    public void Close()
    {
        ready?.TrySetCanceled();
        ready = null;
        media.Clear();
        view.Close();
    }

    private void ConfigureBrowser(CoreWebView2 browser)
    {
        browser.Settings.AreHostObjectsAllowed = false;
        browser.Settings.AreDefaultContextMenusEnabled = false;
        browser.Settings.AreDevToolsEnabled = false;
        browser.SetVirtualHostNameToFolderMapping(Host, Path.Combine(AppContext.BaseDirectory, "editor"),
            CoreWebView2HostResourceAccessKind.Deny);
        browser.NavigationStarting += (_, args) => args.Cancel = args.Uri != Page;
        browser.FrameNavigationStarting += (_, args) => args.Cancel = true;
        browser.NewWindowRequested += (_, args) => args.Handled = true;
        browser.WebMessageReceived += Receive;
        media.Attach(browser);
        browser.NavigationCompleted += (_, args) =>
        {
            if (!args.IsSuccess && args.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled)
                ready?.TrySetException(new InvalidOperationException($"Could not load the editor: {args.WebErrorStatus}."));
        };
    }

    private Task InstallShortcutsAsync() => view.ExecuteScriptAsync("""
            window.addEventListener("keydown", event => {
              if (!event.ctrlKey || event.altKey || event.metaKey || event.isComposing) return;
              const key = event.key.toLowerCase();
              const action = event.shiftKey
                ? { n: "new-folder", f: "search" }[key]
                : event.code === "Backquote" ? "terminal"
                  : { n: "new-note", o: "open-vault", e: "reading", s: "save" }[key];
              if (!action) return;
              event.preventDefault();
              event.stopImmediatePropagation();
              if (!event.repeat) window.chrome.webview.postMessage({ type: "shortcut", action });
            }, true);
            """).AsTask();

    public Task LoadAsync(string token, string text) =>
        CallAsync("loadNote", new JsonObject { ["token"] = token, ["text"] = text, ["focus"] = true });

    public Task SetThemeAsync(string theme)
    {
        colorTheme = theme;
        return ready?.Task.IsCompletedSuccessfully == true ? CallAsync("setTheme", theme) : Task.CompletedTask;
    }

    /// <summary>Applies an outside edit as a minimal change so the caret and undo history survive.</summary>
    public Task UpdateAsync(string token, string text, string expected) =>
        CallAsync("updateNote", new JsonObject { ["token"] = token, ["text"] = text, ["expected"] = expected });

    public Task SetModeAsync(string mode) =>
        CallAsync("setMode", mode);

    public Task SetNoteNamesAsync(string[] names) =>
        CallAsync("setNoteNames", new JsonArray(names.Select(name => (JsonNode?)JsonValue.Create(name)).ToArray()));
    public Task RevealAnchorAsync(string fragment) => CallAsync("revealAnchor", fragment);
    public Task SetInteractionEnabledAsync(bool enabled) =>
        enabled ? CallAsync("resumeForHost") : view.ExecuteScriptAsync("document.body.inert = true").AsTask();
    public async Task<string?> PauseAndReadAsync(string token) =>
        JsonSerializer.Deserialize(await view.ExecuteScriptAsync(
            $"window.pauseForHost({JsonSerializer.Serialize(token, BridgeJson.Default.String)})").AsTask(),
            BridgeJson.Default.String);
    public Task FocusNoteAsync(bool reading) => view.ExecuteScriptAsync(reading
        ? "document.querySelector('#preview').focus({ preventScroll: true })"
        : "document.querySelector('.cm-content')?.focus({ preventScroll: true })").AsTask();
    public Task ResolveLinkStatusAsync(string token, string id, bool missing) =>
        CallAsync("resolveLinkStatus", token, id, missing);
    public Task ApplyFormatAsync(string token, string action) => CallAsync("applyFormat", token, action);
    public void ClearMedia() => media.Clear();
    public string MediaUrl(VaultFolder vault, FileInfo file, string mime) => media.Register(vault, file, mime);
    public Task ResolveAttachmentAsync(string token, string id, JsonNode? details, bool image) =>
        CallAsync(image ? "resolveImage" : "resolveAttachment", token, id, details);
    public Task InsertImageAsync(string token, string id, string? path) => CallAsync("insertAttachment", token, id, path);
    public Task InsertFilesAsync(string token, string? dropId, IEnumerable<VaultFolder.ImportedAttachment> files)
    {
        var items = new JsonArray(files.Select(file => (JsonNode)new JsonObject
        {
            ["name"] = file.Name, ["path"] = file.Path, ["embed"] = file.Embed
        }).ToArray());
        return dropId is null ? CallAsync("insertFiles", token, items, null) :
            CallAsync("insertDroppedFiles", token, dropId, items);
    }

    private Task CallAsync(string function, params JsonNode?[] arguments) =>
        view.ExecuteScriptAsync($"window.{function}(...{new JsonArray(arguments).ToJsonString()})").AsTask();

    private void Receive(CoreWebView2 sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        if (args.Source != Page) return;

        using var document = JsonDocument.Parse(args.WebMessageAsJson);
        var message = document.RootElement;
        switch (ReadString(message, "type"))
        {
            case "ready":
                ready?.TrySetResult();
                break;
            case "change" when ReadString(message, "token") is { } token &&
                               ReadString(message, "text") is { } text:
                Changed?.Invoke(token, text);
                break;
            case "external-conflict" when ReadString(message, "token") is { } conflictToken &&
                                          ReadString(message, "text") is { } conflictText:
                ExternalConflict?.Invoke(conflictToken, conflictText);
                break;
            case "link" when ReadString(message, "url") is { } target:
                LinkFollowed?.Invoke(target, ReadString(message, "reveal") == "true");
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
            case "image" or "attachment" when ReadString(message, "token") is { } attachmentToken &&
                                               ReadString(message, "id") is { } attachmentId &&
                                               ReadString(message, "url") is { } attachmentPath:
                AttachmentRequested?.Invoke(attachmentToken, attachmentId, attachmentPath, ReadString(message, "type") == "image");
                break;
            case "paste-files" when ReadString(message, "token") is { } pasteToken:
                FilesPasted?.Invoke(pasteToken);
                break;
            case "drop-files" when ReadString(message, "token") is { } dropToken &&
                                   ReadString(message, "id") is { } dropId:
                FilesDropped?.Invoke(dropToken, dropId,
                    args.AdditionalObjects.OfType<Windows.Storage.StorageFile>().Select(file => file.Path).ToArray());
                break;
            case "paste-image" when ReadString(message, "token") is { } imageToken &&
                                    ReadString(message, "id") is { } imageId &&
                                    ReadString(message, "mime") is { } mime &&
                                    ReadString(message, "data") is { } data:
                ImagePasted?.Invoke(imageToken, imageId, mime, data);
                break;
        }

        int Number(string property) => int.TryParse(ReadString(message, property), out var value) ? value : 0;
    }

    private static string? ReadString(JsonElement message, string name) =>
        message.ValueKind == JsonValueKind.Object && message.TryGetProperty(name, out var value) &&
        value.ValueKind == JsonValueKind.String ? value.GetString() : null;
}
