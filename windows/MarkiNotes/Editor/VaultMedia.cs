using Microsoft.Web.WebView2.Core;
using System.Globalization;
using System.Runtime.InteropServices.WindowsRuntime;

namespace MarkiNotes.Editor;

internal sealed class VaultMedia
{
    private const string Prefix = "https://media.markinotes.invalid/";
    private readonly Dictionary<Asset, string> urls = [];
    private readonly Dictionary<string, Asset> assets = new(StringComparer.Ordinal);

    private sealed record Asset(VaultFolder Vault, string Path, string Mime, long Size, DateTime Modified);

    public void Attach(CoreWebView2 browser)
    {
        browser.AddWebResourceRequestedFilter(Prefix + "*", CoreWebView2WebResourceContext.All);
        browser.WebResourceRequested += Serve;
    }

    public void Clear()
    {
        urls.Clear();
        assets.Clear();
    }

    public string Register(VaultFolder vault, FileInfo file, string mime)
    {
        var asset = new Asset(vault, file.FullName, mime, file.Length, file.LastWriteTimeUtc);
        if (urls.TryGetValue(asset, out var existing)) return existing;
        var url = Prefix + Guid.NewGuid().ToString("N");
        urls[asset] = url;
        assets[url] = asset;
        return url;
    }

    private async void Serve(CoreWebView2 browser, CoreWebView2WebResourceRequestedEventArgs args)
    {
        var request = args.Request;
        if (!assets.TryGetValue(request.Uri, out var asset) || request.Method is not ("GET" or "HEAD"))
        {
            args.Response = browser.Environment.CreateWebResourceResponse(null, 404, "Not Found", "");
            return;
        }

        var method = request.Method;
        var header = request.Headers.Contains("Range") ? request.Headers.GetHeader("Range") : null;
        var range = header is null ? new MediaRange(0, asset.Size) : MediaRange.Parse(header, asset.Size);
        if (range is not { } selection)
        {
            args.Response = browser.Environment.CreateWebResourceResponse(null, 416, "Range Not Satisfiable",
                FormattableString.Invariant($"Accept-Ranges: bytes\r\nContent-Range: bytes */{asset.Size}"));
            return;
        }

        var url = request.Uri;
        var deferral = args.GetDeferral();
        Stream? content = null;
        try
        {
            content = await Task.Run(() =>
            {
                asset.Vault.VerifyVaultFile(asset.Path);
                var file = new FileInfo(asset.Path);
                if (file.Length != asset.Size || file.LastWriteTimeUtc != asset.Modified)
                    throw new IOException("Vault media changed.");
                return method == "HEAD" ? null : new MediaStream(
                    new FileStream(asset.Path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete), selection);
            });
            if (!assets.ContainsKey(url))
            {
                args.Response = browser.Environment.CreateWebResourceResponse(null, 404, "Not Found", "");
                return;
            }
            var headers = $"Content-Type: {asset.Mime}\r\nAccept-Ranges: bytes\r\n" +
                $"Content-Length: {selection.Length.ToString(CultureInfo.InvariantCulture)}\r\n" +
                "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff";
            if (header is not null)
                headers += FormattableString.Invariant($"\r\nContent-Range: bytes {selection.Offset}-{selection.Offset + selection.Length - 1}/{asset.Size}");
            args.Response = browser.Environment.CreateWebResourceResponse(content?.AsRandomAccessStream(),
                header is null ? 200 : 206, header is null ? "OK" : "Partial Content", headers);
            content = null; // The WebView response owns the stream.
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            args.Response = browser.Environment.CreateWebResourceResponse(null, 404, "Not Found", "");
        }
        finally
        {
            content?.Dispose();
            deferral.Complete();
        }
    }
}
