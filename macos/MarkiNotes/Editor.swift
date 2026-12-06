import SwiftUI
import WebKit
import PDFKit

actor PDFPreviewRenderer {
    static let shared = PDFPreviewRenderer()

    struct Preview: Sendable {
        let source: String
        let pages: Int
    }

    func firstPage(of url: URL) -> Preview? {
        guard let pdf = PDFDocument(url: url), let page = pdf.page(at: 0) else { return nil }
        let thumbnail = page.thumbnail(of: NSSize(width: 900, height: 1_200), for: .cropBox)
        guard let tiff = thumbnail.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return nil }
        return Preview(source: "data:image/jpeg;base64," + jpeg.base64EncodedString(), pages: pdf.pageCount)
    }
}

private final class AttachmentWebView: WKWebView {
    var importFiles: (([URL], NSPoint?) -> Bool)?

    static func fileURLs(from board: NSPasteboard) -> [URL] {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "v", let responder = window?.firstResponder as? NSView,
           responder === self || responder.isDescendant(of: self),
           importFiles?(Self.fileURLs(from: .general), nil) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let location = convert(sender.draggingLocation, from: nil)
        let point = NSPoint(x: location.x, y: isFlipped ? location.y : bounds.height - location.y)
        if importFiles?(Self.fileURLs(from: sender.draggingPasteboard), point) == true { return true }
        return super.performDragOperation(sender)
    }
}

@MainActor @Observable
final class EditorActions {
    var paragraph = "body"
    var active: Set<String> = []
    var inTable = false
    var canDeleteRow = false
    var canDeleteColumn = false
    var words = 0
    var characters = 0
    var line = 1
    var column = 1
    weak var coordinator: MarkdownEditor.Coordinator?

    func perform(_ action: String) { coordinator?.apply(action) }
}

struct MarkdownEditor: NSViewRepresentable {
    let vault: Vault
    let token: String
    let mode: EditorMode
    let actions: EditorActions

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(context.coordinator.files, forURLScheme: VaultFileScheme.name)
        configuration.userContentController.add(context.coordinator, name: "editor")
        let browser = AttachmentWebView(frame: .zero, configuration: configuration)
        browser.importFiles = { [weak coordinator = context.coordinator] urls, point in
            coordinator?.importFiles(urls, at: point) ?? false
        }
        browser.navigationDelegate = context.coordinator
        context.coordinator.browser = browser
        if let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "editor") {
            context.coordinator.page = page.standardizedFileURL
            browser.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            vault.error = "The Markdown editor is missing. Rebuild the app with make build."
        }
        return browser
    }

    func updateNSView(_ browser: WKWebView, context: Context) {
        context.coordinator.editor = self
        actions.coordinator = context.coordinator
        context.coordinator.sync()
    }

    static func dismantleNSView(_ browser: WKWebView, coordinator: Coordinator) {
        coordinator.files.reset()
        browser.configuration.userContentController.removeScriptMessageHandler(forName: "editor")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let files = VaultFileScheme()
        private var fileVault: URL?
        weak var browser: WKWebView?
        var page: URL?
        var editor: MarkdownEditor?
        private var ready = false
        private var lastToken: String?
        private var lastNote: URL?
        private var lastEditorText: String?
        private var lastMode: EditorMode?
        private var lastNames: [String]?
        private var pendingAnchor: (note: URL, fragment: String)?

        func apply(_ action: String) {
            guard ready, let browser, let editor, editor.token == lastToken, editor.mode != .reading else { return }
            var arguments: [String: Any] = ["token": editor.token, "action": action, "attachment": NSNull()]
            if action == "attach" {
                guard let attachment = editor.vault.chooseAttachment() else { return }
                arguments["attachment"] = attachment
            }
            browser.window?.makeFirstResponder(browser)
            browser.callAsyncJavaScript("window.applyFormat(token, action, attachment)",
                arguments: arguments, in: nil, in: .page, completionHandler: nil)
        }

        func sync() {
            guard ready, let browser, let editor else { return }
            if fileVault != editor.vault.root {
                files.reset()
                fileVault = editor.vault.root
            }
            if lastToken != editor.token {
                let sameNote = lastNote == editor.vault.selected ||
                    (lastNote != nil && lastNote == editor.vault.externalPreviousURL)
                let externalBase = sameNote ? editor.vault.externalBase : nil
                lastToken = editor.token
                let focus = !sameNote && editor.mode != .reading
                lastNote = editor.vault.selected
                if focus { browser.window?.makeFirstResponder(browser) }
                if let externalBase {
                    browser.callAsyncJavaScript("window.updateNote(note)",
                        arguments: ["note": ["token": editor.token, "text": editor.vault.text,
                                             "expected": lastEditorText ?? externalBase]],
                        in: nil, in: .page, completionHandler: nil)
                } else {
                    browser.callAsyncJavaScript("window.loadNote(note)",
                        arguments: ["note": ["token": editor.token, "text": editor.vault.text, "focus": focus]],
                        in: nil, in: .page, completionHandler: nil)
                }
                lastEditorText = editor.vault.text
            }
            if lastMode != editor.mode {
                lastMode = editor.mode
                browser.callAsyncJavaScript("window.setMode(mode)",
                    arguments: ["mode": editor.mode.rawValue], in: nil, in: .page, completionHandler: nil)
            }
            if let anchor = pendingAnchor {
                pendingAnchor = nil
                if anchor.note == editor.vault.selected { reveal(anchor.fragment) }
            }
            let names = editor.vault.noteLinkNames
            if lastNames != names {
                lastNames = names
                browser.callAsyncJavaScript("window.setNoteNames(names)", arguments: ["names": names],
                    in: nil, in: .page, completionHandler: nil)
            }
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let payload = message.body as? [String: String] else { return }
            switch payload["type"] {
            case "ready":
                ready = true
                sync()
            case "change":
                if let editor, let token = payload["token"], token == editor.token, let text = payload["text"] {
                    lastEditorText = text
                    editor.vault.edit(text, token: token)
                }
            case "external-conflict":
                if let token = payload["token"], let text = payload["text"] {
                    editor?.vault.recoverPendingEdit(text, token: token)
                }
            case "format":
                if let editor, payload["token"] == editor.token {
                    editor.actions.paragraph = payload["paragraph"] ?? "body"
                    editor.actions.active = Set((payload["active"] ?? "").split(separator: ",").map(String.init))
                    editor.actions.inTable = payload["table"] == "yes"
                    editor.actions.canDeleteRow = payload["deleteRow"] == "yes"
                    editor.actions.canDeleteColumn = payload["deleteColumn"] == "yes"
                }
            case "status":
                if let editor, payload["token"] == editor.token {
                    editor.actions.words = Int(payload["words"] ?? "") ?? 0
                    editor.actions.characters = Int(payload["characters"] ?? "") ?? 0
                    editor.actions.line = Int(payload["line"] ?? "") ?? 1
                    editor.actions.column = Int(payload["column"] ?? "") ?? 1
                }
            case "link":
                if let editor, let target = payload["url"], let note = editor.vault.follow(target, revealAttachment: payload["reveal"] == "true"),
                   target.hasPrefix("note:"), let address = target.removingPercentEncoding,
                   let hash = address.firstIndex(of: "#") {
                    let fragment = String(address[address.index(after: hash)...])
                    if note == lastNote && lastToken == editor.vault.editorToken {
                        reveal(fragment)
                    } else {
                        pendingAnchor = (note, fragment)
                    }
                }
            case "link-status":
                if let editor, payload["token"] == editor.token, let id = payload["id"],
                   let target = payload["url"] {
                    browser?.callAsyncJavaScript("window.resolveLinkStatus(token, id, missing)",
                        arguments: ["token": editor.token, "id": id, "missing": editor.vault.isMissingWikiLink(target)],
                        in: nil, in: .page, completionHandler: nil)
                }
            case "image":
                if let editor, let target = payload["url"], let id = payload["id"],
                   payload["token"] == editor.token, let root = editor.vault.root {
                    let source = editor.vault.imageFile(target).flatMap {
                        files.register(file: $0.url, root: root, mime: $0.mime)?.absoluteString
                    }
                    browser?.callAsyncJavaScript("window.resolveImage(token, id, source)",
                        arguments: ["token": editor.token, "id": id, "source": source as Any? ?? NSNull()],
                        in: nil, in: .page, completionHandler: nil)
                }
            case "attachment":
                if let editor, let target = payload["url"], let id = payload["id"],
                   let token = payload["token"], token == editor.token, let root = editor.vault.root {
                    var details: [String: Any]?
                    if let file = editor.vault.attachmentFile(target) {
                        let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                        details = ["name": file.url.lastPathComponent, "mime": file.mime,
                                   "size": ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)]
                        if file.mime == "application/pdf" {
                            let metadata = details
                            Task { [weak self] in
                                let preview = await PDFPreviewRenderer.shared.firstPage(of: file.url)
                                guard let self, self.editor?.vault.editorToken == token,
                                      self.editor?.vault.root == root else { return }
                                var details = metadata
                                if let preview {
                                    details?["source"] = preview.source
                                    details?["pages"] = preview.pages
                                }
                                self.resolveAttachment(token: token, id: id, details: details)
                            }
                            return
                        } else if let url = files.register(file: file.url, root: root, mime: file.mime) {
                            details?["source"] = url.absoluteString
                        }
                    }
                    resolveAttachment(token: token, id: id, details: details)
                }
            case "paste-files":
                if payload["token"] == editor?.token,
                   !importFiles(AttachmentWebView.fileURLs(from: .general)) {
                    editor?.vault.error = "Could not read the copied files. Try dropping them from Finder."
                }
            case "paste-image":
                if let editor, let token = payload["token"], let id = payload["id"],
                   let data = payload["data"], let mime = payload["mime"] {
                    let path = editor.vault.saveAttachment(data, mime: mime, token: token)
                    browser?.callAsyncJavaScript("window.insertAttachment(token, id, path)",
                        arguments: ["token": token, "id": id, "path": path as Any? ?? NSNull()],
                        in: nil, in: .page, completionHandler: nil)
                }
            default: break
            }
        }

        private func resolveAttachment(token: String, id: String, details: [String: Any]?) {
            browser?.callAsyncJavaScript("window.resolveAttachment(token, id, details)",
                arguments: ["token": token, "id": id, "details": details as Any? ?? NSNull()],
                in: nil, in: .page, completionHandler: nil)
        }

        private func reveal(_ fragment: String) {
            browser?.callAsyncJavaScript("window.revealAnchor(fragment)",
                arguments: ["fragment": fragment], in: nil, in: .page, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let url = navigationAction.request.url?.standardizedFileURL
            decisionHandler(navigationAction.navigationType == .other && page != nil && url == page ? .allow : .cancel)
        }
        fileprivate func importFiles(_ urls: [URL], at point: NSPoint? = nil) -> Bool {
            guard ready, !urls.isEmpty, let editor, editor.mode != .reading,
                  editor.token == editor.vault.editorToken else { return false }
            let imported = editor.vault.importAttachments(urls, token: editor.token)
            if !imported.isEmpty {
                browser?.callAsyncJavaScript("window.insertFiles(token, files, position)",
                    arguments: ["token": editor.token, "files": imported,
                                "position": point.map { ["x": $0.x, "y": $0.y] } as Any? ?? NSNull()],
                    in: nil, in: .page, completionHandler: nil)
            }
            return true
        }
    }
}
