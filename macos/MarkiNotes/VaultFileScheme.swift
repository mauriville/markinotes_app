import Foundation
import WebKit

@MainActor
final class VaultFileScheme: NSObject, WKURLSchemeHandler {
    static let name = "vault-file"

    private struct Asset: Hashable {
        let file: URL
        let root: URL
        let mime: String
        let size: UInt64
        let modified: Date?
    }

    private var urls: [Asset: URL] = [:]
    private var assets: [URL: Asset] = [:]
    private var transfers: [ObjectIdentifier: Task<Void, Never>] = [:]

    func register(file: URL, root: URL, mime: String) -> URL? {
        guard ["image/", "audio/", "video/"].contains(where: { mime.hasPrefix($0) }),
              VaultLinks.contains(file, in: root),
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              info.isRegularFile == true, let size = info.fileSize, size >= 0 else { return nil }
        let asset = Asset(file: file, root: root, mime: mime, size: UInt64(size), modified: info.contentModificationDate)
        if let existing = urls[asset] { return existing }
        let url = URL(string: "\(Self.name)://attachment/\(UUID().uuidString)")!
        urls[asset] = url
        assets[url] = asset
        return url
    }

    func reset() {
        urls.removeAll()
        assets.removeAll()
    }

    struct ByteRange {
        let offset: UInt64
        let length: UInt64

        static func parse(_ header: String, size: UInt64) -> Self? {
            guard size > 0, header.hasPrefix("bytes=") else { return nil }
            let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            if parts[0].isEmpty {
                guard let suffix = UInt64(parts[1]), suffix > 0 else { return nil }
                let length = min(suffix, size)
                return Self(offset: size - length, length: length)
            }
            guard let start = UInt64(parts[0]), start < size else { return nil }
            let end = parts[1].isEmpty ? size - 1 : UInt64(parts[1]).map { min($0, size - 1) }
            guard let end, end >= start else { return nil }
            return Self(offset: start, length: end - start + 1)
        }
    }

    func webView(_ webView: WKWebView, start schemeTask: any WKURLSchemeTask) {
        let request = schemeTask.request
        guard let url = request.url, let asset = assets[url],
              VaultLinks.contains(asset.file, in: asset.root),
              let info = try? asset.file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              info.isRegularFile == true, info.contentModificationDate == asset.modified,
              let size = info.fileSize, size >= 0, UInt64(size) == asset.size else {
            schemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let header = request.value(forHTTPHeaderField: "Range")
        let range = header.flatMap { ByteRange.parse($0, size: asset.size) }
        var headers = ["Content-Type": asset.mime, "Accept-Ranges": "bytes", "Cache-Control": "private, max-age=3600"]
        if header != nil && range == nil {
            headers["Content-Range"] = "bytes */\(asset.size)"
            schemeTask.didReceive(HTTPURLResponse(url: url, statusCode: 416, httpVersion: nil, headerFields: headers)!)
            schemeTask.didFinish()
            return
        }
        if let range {
            headers["Content-Range"] = "bytes \(range.offset)-\(range.offset + range.length - 1)/\(asset.size)"
        }
        let length = range?.length ?? asset.size
        headers["Content-Length"] = String(length)
        let response = HTTPURLResponse(url: url, statusCode: range == nil ? 200 : 206, httpVersion: nil, headerFields: headers)!
        let id = ObjectIdentifier(schemeTask)
        transfers[id] = Task { @MainActor in
            defer { transfers[id] = nil }
            do {
                try Task.checkCancellation()
                let handle = try FileHandle(forReadingFrom: asset.file)
                defer { try? handle.close() }
                try handle.seek(toOffset: range?.offset ?? 0)
                schemeTask.didReceive(response)
                var remaining = length
                while remaining > 0 && request.httpMethod != "HEAD" {
                    try Task.checkCancellation()
                    guard let chunk = try handle.read(upToCount: Int(min(remaining, 256 * 1024))), !chunk.isEmpty
                    else { throw URLError(.cannotDecodeRawData) }
                    schemeTask.didReceive(chunk)
                    remaining -= UInt64(chunk.count)
                    await Task.yield()
                }
                if !Task.isCancelled { schemeTask.didFinish() }
            } catch {
                if !Task.isCancelled { schemeTask.didFailWithError(error) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop schemeTask: any WKURLSchemeTask) {
        transfers.removeValue(forKey: ObjectIdentifier(schemeTask))?.cancel()
    }
}
