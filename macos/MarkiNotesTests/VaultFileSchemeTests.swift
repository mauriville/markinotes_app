import XCTest
import WebKit
@testable import MarkiNotes

final class VaultFileSchemeTests: XCTestCase {
    func testPDFPreviewRendersFirstPage() async throws {
        let buffer = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: buffer as CFMutableData))
        var page = CGRect(x: 0, y: 0, width: 100, height: 100)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &page, nil))
        for _ in 0..<2 {
            context.beginPDFPage(nil)
            context.fill(page)
            context.endPDFPage()
        }
        context.closePDF()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try (buffer as Data).write(to: url)
        let rendered = await PDFPreviewRenderer.shared.firstPage(of: url)
        let preview = try XCTUnwrap(rendered)
        XCTAssertEqual(preview.pages, 2)
        XCTAssertTrue(preview.source.hasPrefix("data:image/jpeg;base64,"))
        XCTAssertGreaterThan(preview.source.count, 100)
    }

    @MainActor
    func testPDFImportUsesConfiguredFolderAndDoesNotCopyVaultFilesAgain() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("Vault", isDirectory: true)
        let config = root.appendingPathComponent(".obsidian")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let suite = "MarkiNotesTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }
        let note = root.appendingPathComponent("Note.md")
        let pdf = base.appendingPathComponent("Report.pdf")
        try Data().write(to: note)
        try Data("%PDF-1.4".utf8).write(to: pdf)
        try Data(#"{"attachmentFolderPath":"Media","useMarkdownLinks":false}"#.utf8)
            .write(to: config.appendingPathComponent("app.json"))
        let vault = Vault(defaults: defaults)
        vault.open(root, background: false)
        vault.select(try XCTUnwrap(vault.notes.first?.url))
        let imported = vault.importAttachments([pdf, pdf], token: vault.editorToken)
        XCTAssertEqual(imported.compactMap { $0["name"] as? String }, ["Report.pdf", "Report 1.pdf"])
        XCTAssertEqual(imported.first?["embed"] as? Bool, true)
        XCTAssertEqual(vault.attachmentFile("note:Report.pdf")?.mime, "application/pdf")
        let existing = root.appendingPathComponent("Media/Report.pdf")
        XCTAssertEqual(vault.importAttachments([existing], token: vault.editorToken).first?["name"] as? String, "Report.pdf")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: existing.deletingLastPathComponent().path).count, 2)
    }

    @MainActor
    func testWebViewLoadsAnImageThroughTheScheme() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("diagram.svg")
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="30" height="20"><rect width="30" height="20"/></svg>"#.utf8)
            .write(to: file)
        let handler = VaultFileScheme()
        let url = try XCTUnwrap(handler.register(file: file, root: root, mime: "image/svg+xml"))
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: VaultFileScheme.name)
        let browser = WKWebView(frame: .zero, configuration: configuration)
        let width = try await browser.callAsyncJavaScript("""
            return await new Promise((resolve, reject) => {
                const image = new Image();
                image.onload = () => resolve(image.naturalWidth);
                image.onerror = () => reject(new Error("Could not load vault image"));
                image.src = source;
            });
            """, arguments: ["source": url.absoluteString], in: nil, contentWorld: .page)
        XCTAssertEqual(width as? Int, 30)
    }

    @MainActor
    func testByteRanges() {
        typealias Range = VaultFileScheme.ByteRange
        XCTAssertEqual(Range.parse("bytes=4-9", size: 8)?.length, 4)
        XCTAssertEqual(Range.parse("bytes=4-", size: 8)?.offset, 4)
        XCTAssertEqual(Range.parse("bytes=-3", size: 8)?.offset, 5)
        XCTAssertNil(Range.parse("bytes=8-", size: 8))
        XCTAssertNil(Range.parse("bytes=3-1", size: 8))
        XCTAssertNil(Range.parse("bytes=0-1,3-4", size: 8))
    }

    @MainActor
    func testRegistrationRejectsFilesOutsideTheVault() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = folder.appendingPathComponent("Vault", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let inside = root.appendingPathComponent("inside.png")
        let outside = folder.appendingPathComponent("outside.png")
        let symlink = root.appendingPathComponent("linked.png")
        try Data([0]).write(to: inside)
        try Data([0]).write(to: outside)
        try files.createSymbolicLink(at: symlink, withDestinationURL: outside)
        let handler = VaultFileScheme()
        let first = try XCTUnwrap(handler.register(file: inside, root: root, mime: "image/png"))
        XCTAssertEqual(first.scheme, VaultFileScheme.name)
        XCTAssertEqual(first, handler.register(file: inside, root: root, mime: "image/png"))
        XCTAssertNil(handler.register(file: outside, root: root, mime: "image/png"))
        XCTAssertNil(handler.register(file: symlink, root: root, mime: "image/png"))
        XCTAssertNil(handler.register(file: root.appendingPathComponent("../outside.png"), root: root, mime: "image/png"))
        XCTAssertNil(handler.register(file: inside, root: root, mime: "text/html"))
        handler.reset()
        XCTAssertNotEqual(first, handler.register(file: inside, root: root, mime: "image/png"))
    }
}
