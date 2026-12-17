using System.Diagnostics;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.Windows.Storage.Pickers;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private void InitializeAttachments()
    {
        editor.AttachmentRequested += async (token, id, target, image) =>
            await ResolveAttachmentAsync(token, id, target, image);
        editor.FilesPasted += async token =>
        {
            if (!CanAttach(token)) return;
            try
            {
                var paths = await ClipboardPathsAsync();
                if (paths.Length != 0) await ImportFilesAsync(token, null, () => Task.FromResult(paths));
            }
            catch (Exception error) { if (!closing) ShowError(error); }
        };
        editor.FilesDropped += async (token, id, paths) => await ImportFilesAsync(token, id, () => Task.FromResult(paths));
        editor.ImagePasted += async (token, id, mime, data) => await SaveImageAsync(token, id, mime, data);
    }

    private async void AttachClicked(object sender, RoutedEventArgs args)
    {
        if (note is not { } opened) return;
        await ImportFilesAsync(opened.Token, null, async () =>
        {
            var picker = new FileOpenPicker(AppWindow.Id);
            picker.FileTypeFilter.Add("*");
            var results = await picker.PickMultipleFilesAsync();
            return results.Select(file => file.Path).ToArray();
        });
    }

    private static async Task<string[]> ClipboardPathsAsync()
    {
        var clipboard = Clipboard.GetContent();
        if (clipboard.Contains(StandardDataFormats.StorageItems))
            return (await clipboard.GetStorageItemsAsync()).OfType<StorageFile>().Select(file => file.Path).ToArray();
        return [];
    }

    private bool CanAttach(string token) =>
        !busy && vault is not null && note?.Token == token && CurrentMode != "reading";

    private async Task ImportFilesAsync(string token, string? dropId, Func<Task<string[]>> choose)
    {
        if (!CanAttach(token) || vault is not { } current || note is not { } opened) return;
        await RunWorkspaceActionAsync(async () =>
        {
            var imported = new List<VaultFolder.ImportedAttachment>();
            var failures = new List<string>();
            try
            {
                var paths = await choose();
                if (paths.Length != 0 && links is null)
                    links = await Task.Run(() => current.Index(current.Scan()));
                foreach (var path in paths)
                {
                    try
                    {
                        var index = links;
                        var file = await Task.Run(() => current.ImportAttachment(path, opened.Path, index));
                        imported.Add(file);
                        links = index?.WithAttachments([file.FullPath]);
                    }
                    catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
                    {
                        failures.Add($"{Path.GetFileName(path)}: {error.Message}");
                    }
                }
                if (dropId is not null && paths.Length == 0)
                    failures.Add("No files could be read from the drop.");
            }
            finally
            {
                if (dropId is not null || imported.Count != 0)
                    await editor.InsertFilesAsync(token, dropId, imported);
            }
            if (imported.Count != 0) current.Invalidate();
            if (failures.Count != 0) ShowError(new IOException(string.Join(Environment.NewLine, failures)));
        });
    }

    private async Task SaveImageAsync(string token, string id, string mime, string data)
    {
        if (!CanAttach(token) || vault is not { } current || note is not { } opened) return;
        await RunWorkspaceActionAsync(async () =>
        {
            string? path = null;
            try
            {
                var index = links ?? await Task.Run(() => current.Index(current.Scan()));
                var file = await Task.Run(() => current.SaveClipboardImage(mime, data, opened.Path, index));
                links = index.WithAttachments([file.FullPath]);
                path = file.Path;
            }
            finally { await editor.InsertImageAsync(token, id, path); }
        });
    }

    private async Task ResolveAttachmentAsync(string token, string id, string target, bool image)
    {
        if (note?.Token != token || vault is not { } current) return;
        JsonNode? details = null;
        try
        {
            var wiki = target.StartsWith("note:", StringComparison.Ordinal);
            var (path, _) = VaultLinks.ParseTarget(target, wiki);
            var filePath = links?.Resolve(path, wiki, Path.GetDirectoryName(note.Path)!);
            if (filePath is not null)
            {
                current.VerifyVaultFile(filePath);
                var file = new FileInfo(filePath);
                var mime = AttachmentMime.Find(filePath);
                if (image && mime.StartsWith("image/", StringComparison.Ordinal))
                    details = editor.MediaUrl(current, file, mime);
                else if (!image)
                {
                    var source = AttachmentMime.IsMedia(mime) ? editor.MediaUrl(current, file, mime) : null;
                    int? pages = null;
                    if (mime == "application/pdf")
                        (source, pages) = await PreviewPdfAsync(filePath);
                    details = new JsonObject
                    {
                        ["name"] = file.Name, ["mime"] = mime, ["size"] = FormatSize(file.Length),
                        ["source"] = source, ["pages"] = pages
                    };
                }
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or System.Runtime.InteropServices.COMException)
        {
            // Missing or unreadable attachments use the editor's built-in placeholder.
        }
        if (!closing && ReferenceEquals(vault, current) && note?.Token == token)
            await editor.ResolveAttachmentAsync(token, id, details, image);
    }

    private static async Task<(string? Source, int? Pages)> PreviewPdfAsync(string path)
    {
        try
        {
            return await Task.Run(() =>
            {
                // PDFium renders on the CPU. Windows.Data.Pdf holds graphics objects that can hang
                // process shutdown on some display drivers, so it is not used here.
                var bytes = File.ReadAllBytes(path);
                var pages = PDFtoImage.Conversion.GetPageCount(bytes);
                if (pages == 0) return ((string?)null, (int?)null);
                using var bitmap = PDFtoImage.Conversion.ToImage(bytes, 0);
                using var image = SkiaSharp.SKImage.FromBitmap(bitmap);
                using var data = image.Encode(SkiaSharp.SKEncodedImageFormat.Png, 90);
                using var png = new MemoryStream();
                data.SaveTo(png);
                return ("data:image/png;base64," + Convert.ToBase64String(png.ToArray()), (int?)pages);
            }).WaitAsync(TimeSpan.FromSeconds(20));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or
            InvalidOperationException or TimeoutException)
        {
            Trace($"pdf preview failed: {error.GetType().Name}: {error.Message}");
            return (null, null);
        }
    }

    private static string FormatSize(long bytes) => bytes switch
    {
        < 1_024 => $"{bytes:N0} B",
        < 1_048_576 => $"{bytes / 1024d:N1} KB",
        < 1_073_741_824 => $"{bytes / 1048576d:N1} MB",
        _ => $"{bytes / 1073741824d:N1} GB"
    };

    private static void OpenAttachment(VaultFolder current, string path, bool reveal)
    {
        current.VerifyVaultFile(path);
        var mime = AttachmentMime.Find(path);
        using var process = reveal || mime == "application/octet-stream"
            ? Process.Start("explorer.exe", $"/select,\"{path}\"")
            : Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
    }
}
