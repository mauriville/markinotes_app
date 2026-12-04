import SwiftUI
import WebKit

@MainActor @Observable
final class EditorActions {
    var paragraph = "body"
    var active: Set<String> = []
    var inTable = false
    var canDeleteRow = false
    var canDeleteColumn = false
    weak var coordinator: MarkdownEditor.Coordinator?

    func perform(_ action: String) { coordinator?.apply(action) }
}

struct MarkdownEditor: NSViewRepresentable {
    let vault: Vault
    let token: String
    let preview: Bool
    let actions: EditorActions

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "editor")
        let browser = WKWebView(frame: .zero, configuration: configuration)
        browser.navigationDelegate = context.coordinator
        context.coordinator.browser = browser
        if let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "editor") {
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
        browser.configuration.userContentController.removeScriptMessageHandler(forName: "editor")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var browser: WKWebView?
        var editor: MarkdownEditor?
        private var ready = false
        private var lastToken: String?
        private var lastNote: URL?
        private var lastEditorText: String?
        private var lastPreview: Bool?
        private var lastNames: [String]?

        func apply(_ action: String) {
            guard ready, let browser, let editor, editor.token == lastToken, !editor.preview else { return }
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
            if lastToken != editor.token {
                let externalBase = lastNote == editor.vault.selected ? editor.vault.externalBase : nil
                lastToken = editor.token
                let focus = lastNote != editor.vault.selected && !editor.preview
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
            if lastPreview != editor.preview {
                lastPreview = editor.preview
                browser.callAsyncJavaScript("window.showPreview(visible)",
                    arguments: ["visible": editor.preview], in: nil, in: .page, completionHandler: nil)
            }
            let names = editor.vault.notes.map { editor.vault.relative($0.url.deletingPathExtension()) }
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
            case "link":
                if let target = payload["url"] { editor?.vault.follow(target) }
            case "image":
                if let editor, let target = payload["url"], let id = payload["id"],
                   payload["token"] == editor.token, let source = editor.vault.imageSource(target) {
                    browser?.callAsyncJavaScript("window.resolveImage(token, id, source)",
                        arguments: ["token": editor.token, "id": id, "source": source],
                        in: nil, in: .page, completionHandler: nil)
                }
            case "paste-image":
                if let editor, let token = payload["token"], let data = payload["data"], let mime = payload["mime"],
                   let path = editor.vault.saveAttachment(data, mime: mime, token: token) {
                    browser?.callAsyncJavaScript("window.insertAttachment(token, path)",
                        arguments: ["token": token, "path": path], in: nil, in: .page, completionHandler: nil)
                }
            default: break
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let url = navigationAction.request.url
            decisionHandler(navigationAction.navigationType == .other && url?.isFileURL == true ? .allow : .cancel)
        }
    }
}
