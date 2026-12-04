import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Note: Identifiable, Hashable {
    let url: URL
    let folder: URL
    let modified: Date
    let excerpt: String
    let aliases: [String]
    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
}

@MainActor @Observable
final class Vault {
    private let files = FileManager.default
    private let defaults: UserDefaults
    private(set) var root: URL?
    private(set) var folders: [URL] = []
    private(set) var notes: [Note] = []
    private var attachmentURLs: [URL] = []
    private(set) var recents: [URL] = []
    private(set) var selected: URL?
    private(set) var text = ""
    private(set) var editorToken = UUID().uuidString
    private(set) var externalBase: String?
    private(set) var externalPreviousURL: URL?
    private(set) var linkUpdateStatus: String?
    private var watcher: VaultWatcher?
    var needsPolling: Bool { root != nil && watcher == nil }
    private(set) var pins: Set<String> = []
    var folder: URL?
    var query = ""
    var error: String?
    var conflict = false
    private var savedData = Data()
    private(set) var dirty = false
    private var saveTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        recents = (defaults.stringArray(forKey: "recentVaults") ?? []).map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        // Older versions restored the first recent; an empty string records an explicit close.
        let lastPath = defaults.string(forKey: "openVault") ?? recents.first?.path
        if let lastPath, !lastPath.isEmpty, files.fileExists(atPath: lastPath) {
            open(URL(fileURLWithPath: lastPath, isDirectory: true))
        }
    }

    var availableRecents: [URL] {
        recents.filter { url in
            var directory: ObjCBool = false
            return files.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
        }
    }

    func clearRecents() {
        recents = []
        defaults.removeObject(forKey: "recentVaults")
    }

    func close() {
        guard root != nil, flush() else { return }
        saveTask?.cancel()
        saveTask = nil
        watcher = nil
        root = nil
        folder = nil
        query = ""
        notes = []
        attachmentURLs = []
        folders = []
        pins = []
        linkUpdateStatus = nil
        resetEditor()
        defaults.set("", forKey: "openVault")
    }

    var visibleNotes: [Note] {
        notes.filter { note in
            guard folder == nil || note.folder == folder else { return false }
            guard !query.isEmpty else { return true }
            return note.title.localizedCaseInsensitiveContains(query)
                || (note.url == selected ? text : (try? String(contentsOf: note.url, encoding: .utf8)) ?? "")
                    .localizedCaseInsensitiveContains(query)
        }.sorted {
            if isPinned($0.url) != isPinned($1.url) { return isPinned($0.url) }
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    func chooseVault(create: Bool) {
        if create {
            let panel = NSSavePanel()
            panel.title = "Create Vault"
            panel.nameFieldStringValue = "My Vault"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            perform {
                try files.createDirectory(at: url, withIntermediateDirectories: false)
                open(url)
            }
        } else {
            let panel = NSOpenPanel()
            panel.title = "Open Vault"
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            open(url)
        }
    }

    func open(_ url: URL) {
        guard flush() else { return }
        perform {
            _ = try files.contentsOfDirectory(atPath: url.path)
            let url = URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
            root = url
            defaults.set(url.path, forKey: "openVault")
            folder = nil
            linkUpdateStatus = nil
            query = ""
            resetEditor()
            recents.removeAll { $0.path == url.path }
            recents.insert(url, at: 0)
            recents = Array(recents.prefix(10))
            defaults.set(recents.map(\.path), forKey: "recentVaults")
            pins = Set(defaults.stringArray(forKey: pinKey) ?? [])
            watcher = VaultWatcher(root: url) { [weak self] in self?.refresh() }
            refresh()
        }
    }

    func refresh() {
        guard let root else { return }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let enumerator = files.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        let known = Dictionary(uniqueKeysWithValues: notes.map { ($0.url, $0) })
        var newFolders: [URL] = []
        var newNotes: [Note] = []
        var newAttachments: [URL] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
            } else if values.isDirectory == true {
                newFolders.append(url)
            } else if values.isRegularFile == true && url.pathExtension.lowercased() == "md" {
                let date = values.contentModificationDate ?? .distantPast
                if let old = known[url], old.modified == date {
                    newNotes.append(old)
                } else {
                    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    let excerpt = text
                        .split(whereSeparator: \.isNewline).prefix(3)
                        .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# \t")) }
                        .joined(separator: " ")
                    newNotes.append(Note(url: url, folder: url.deletingLastPathComponent(),
                                         modified: date, excerpt: String(excerpt.prefix(100)),
                                         aliases: VaultLinks.aliases(in: text)))
                }
            } else if values.isRegularFile == true {
                newAttachments.append(url)
            }
        }
        attachmentURLs = newAttachments
        let sortedFolders = newFolders.sorted { relative($0).localizedStandardCompare(relative($1)) == .orderedAscending }
        let sortedNotes = newNotes.sorted { $0.url.path < $1.url.path }
        if folders != sortedFolders { folders = sortedFolders }
        if notes != sortedNotes { notes = sortedNotes }
        if let folder, !folders.contains(folder) { self.folder = nil }
        guard let selected else { return }
        if let data = try? Data(contentsOf: selected) {
            guard data != savedData else { return }
            if dirty { conflict = true }
            else if let current = String(data: data, encoding: .utf8) {
                let previous = text
                load(selected, data: data, text: current)
                externalBase = previous
            }
        } else if !files.fileExists(atPath: selected.path) {
            if dirty { conflict = true } else { resetEditor() }
        }
    }

    func select(_ url: URL?) {
        guard url != selected, flush() else { return }
        guard let url else { resetEditor(); return }
        perform {
            let data = try Data(contentsOf: url)
            guard let content = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            load(url, data: data, text: content)
        }
    }

    func edit(_ content: String, token: String) {
        guard selected != nil, token == editorToken else { return }
        text = content
        dirty = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            _ = self?.flush()
        }
    }

    func recoverPendingEdit(_ content: String, token: String) {
        guard selected != nil, token == editorToken else { return }
        text = content
        dirty = true
        conflict = true
    }

    @discardableResult
    func flush() -> Bool {
        guard dirty, let selected else { return true }
        if conflict { return false }
        if (try? Data(contentsOf: selected)) != savedData {
            conflict = true
            return false
        }
        do {
            let data = Data(text.utf8)
            try data.write(to: selected, options: .atomic)
            savedData = data
            dirty = false
            refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func resolveConflict(keepEdits: Bool) {
        guard let selected else { return }
        perform {
            if keepEdits {
                let copy = uniqueNote(in: selected.deletingLastPathComponent(), title: "\(selected.deletingPathExtension().lastPathComponent) (Recovered)")
                let data = Data(text.utf8)
                try data.write(to: copy, options: .withoutOverwriting)
                load(copy, data: data, text: text)
            } else {
                resetEditor()
                select(selected)
            }
            refresh()
        }
    }

    func newNote() {
        guard let destination = folder ?? root, flush() else { return }
        perform {
            let url = uniqueNote(in: destination, title: "Untitled")
            try Data().write(to: url, options: .withoutOverwriting)
            query = ""
            refresh()
            select(url)
        }
    }

    func newFolder() {
        guard let destination = folder ?? root, let name = prompt("New Folder", defaultValue: "Untitled Folder") else { return }
        perform {
            let url = destination.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: url, withIntermediateDirectories: false)
            refresh()
            folder = url
        }
    }

    func rename(_ url: URL) {
        guard let name = prompt("Rename Note", defaultValue: url.deletingPathExtension().lastPathComponent) else { return }
        let filename = name.lowercased().hasSuffix(".md") ? name : "\(name).md"
        relocate(url, to: url.deletingLastPathComponent().appendingPathComponent(filename))
    }

    func move(_ url: URL, into destination: URL) {
        relocate(url, to: destination.appendingPathComponent(url.lastPathComponent))
    }

    func trash(_ url: URL) {
        guard flush() else { return }
        perform {
            try files.trashItem(at: url, resultingItemURL: nil)
            if isPinned(url) { togglePin(url) }
            if selected == url { resetEditor() }
            refresh()
        }
    }

    func relative(_ url: URL) -> String {
        guard let root else { return url.lastPathComponent }
        return url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
    }

    func isPinned(_ url: URL) -> Bool { pins.contains(relative(url)) }

    func imageFile(_ target: String) -> (url: URL, mime: String)? {
        guard let file = attachmentFile(target), file.mime.hasPrefix("image/") else { return nil }
        return file
    }

    func attachmentFile(_ target: String) -> (url: URL, mime: String)? {
        let wiki = target.hasPrefix("note:")
        let address = wiki ? String(target.dropFirst(5)) : String(target.prefix { $0 != "#" })
        guard let root, let path = address.removingPercentEncoding,
              URLComponents(string: address)?.scheme == nil,
              let url = VaultLinks.resolve(wiki ? String(path.prefix { $0 != "#" }) : path, root: root,
                                           folder: selected?.deletingLastPathComponent() ?? root,
                                           candidates: attachmentURLs, wiki: wiki),
              VaultLinks.contains(url, in: root),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return (url, mime)
    }

    func saveAttachment(_ base64: String, mime: String, token: String) -> String? {
        let extensions = ["image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp"]
        guard token == editorToken, let selected, let root, let ext = extensions[mime],
              base64.count < 20_000_000, let data = Data(base64Encoded: base64) else { return nil }
        do {
            let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
                .dateSeparator(.omitted).timeSeparator(.omitted)).filter(\.isNumber)
            let name = "Pasted image \(stamp).\(ext)"
            let settings = VaultLinkSettings.read(from: root)
            let destination = availableAttachment(name, in: try attachmentFolder(root, note: selected, settings: settings))
            try data.write(to: destination, options: .withoutOverwriting)
            attachmentURLs.append(destination)
            return attachmentPath(destination, note: selected, settings: settings)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func chooseAttachment() -> [String: Any]? {
        guard selected != nil else { return nil }
        let token = editorToken
        let panel = NSOpenPanel()
        panel.title = "Attach File"
        guard panel.runModal() == .OK, let source = panel.url, token == editorToken else { return nil }
        return importAttachments([source], token: token).first
    }

    func importAttachments(_ sources: [URL], token: String) -> [[String: Any]] {
        guard token == editorToken, let selected, let root else { return [] }
        let settings = VaultLinkSettings.read(from: root)
        return sources.compactMap { source in
          do {
            let resolved = source.resolvingSymlinksInPath()
            guard source.isFileURL, try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw CocoaError(.fileReadUnsupportedScheme) }
            let destination: URL
            if VaultLinks.contains(resolved, in: root) {
                destination = root.appendingPathComponent(VaultLinks.relativePath(to: resolved, from: root.resolvingSymlinksInPath()))
            } else {
                let folder = try attachmentFolder(root, note: selected, settings: settings)
                destination = availableAttachment(source.lastPathComponent, in: folder)
                try files.copyItem(at: resolved, to: destination)
            }
            let mime = UTType(filenameExtension: source.pathExtension)?.preferredMIMEType ?? ""
            if destination.pathExtension.lowercased() != "md", !attachmentURLs.contains(destination) {
                attachmentURLs.append(destination)
            }
            return ["name": destination.lastPathComponent,
                    "path": attachmentPath(destination, note: selected, settings: settings),
                    "embed": mime == "application/pdf" || ["image/", "audio/", "video/"].contains(where: { mime.hasPrefix($0) })]
          } catch {
            self.error = error.localizedDescription
            return nil
          }
        }
    }

    private func availableAttachment(_ name: String, in folder: URL) -> URL {
        let original = folder.appendingPathComponent(name)
        let stem = original.deletingPathExtension().lastPathComponent
        let suffix = original.pathExtension.isEmpty ? "" : "." + original.pathExtension
        var file = original
        var index = 1
        while files.fileExists(atPath: file.path) {
            file = folder.appendingPathComponent("\(stem) \(index)\(suffix)")
            index += 1
        }
        return file
    }

    private func attachmentFolder(_ root: URL, note: URL, settings: VaultLinkSettings) throws -> URL {
        let preference = settings.attachmentFolderPath ?? "attachments"
        let folder: URL
        if preference == "." || preference.hasPrefix("./") {
            folder = note.deletingLastPathComponent().appendingPathComponent(preference, isDirectory: true)
        } else if preference == "/" || preference.isEmpty {
            folder = root
        } else {
            folder = root.appendingPathComponent(preference, isDirectory: true)
        }
        guard VaultLinks.contains(folder, in: root)
        else { throw CocoaError(.fileWriteNoPermission) }
        let destination = folder.standardizedFileURL
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        return destination
    }

    private func attachmentPath(_ file: URL, note: URL, settings: VaultLinkSettings) -> String {
        let wiki = settings.useMarkdownLinks == false && !file.lastPathComponent.contains(where: { "#|[]%".contains($0) || $0.isNewline })
        let path: String
        switch settings.newLinkFormat {
        case "absolute": path = wiki ? relative(file) : "/" + relative(file)
        case "shortest":
            let unique = attachmentURLs.filter { $0.lastPathComponent.caseInsensitiveCompare(file.lastPathComponent) == .orderedSame }.count == 1
            path = wiki ? (unique ? file.lastPathComponent : relative(file)) : "/" + relative(file)
        default:
            let local = VaultLinks.relativePath(to: file, from: note.deletingLastPathComponent())
            path = wiki && !local.hasPrefix("../") ? "./" + local : local
        }
        if wiki { return "[[\(path)]]" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/-._~"))
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    func follow(_ target: String, revealAttachment: Bool = false) -> URL? {
        let address = target.removingPercentEncoding ?? target
        if let url = URL(string: target), let scheme = url.scheme?.lowercased() {
            if ["https", "http", "mailto"].contains(scheme) { NSWorkspace.shared.open(url) }
            if scheme != "note" { return nil }
        }
        guard let root else { return nil }
        let wiki = target.hasPrefix("note:")
        let path = wiki
            ? String(address.dropFirst(5).prefix(while: { $0 != "#" }))
            : (String(target.prefix(while: { $0 != "#" })).removingPercentEncoding ?? "")
        guard !path.isEmpty else { return nil }
        let currentFolder = selected?.deletingLastPathComponent() ?? root
        if let attachment = attachmentFile(target) {
            if revealAttachment {
                NSWorkspace.shared.activateFileViewerSelecting([attachment.url])
            } else {
                NSWorkspace.shared.open(attachment.url)
            }
            return nil
        }
        let name = path.lowercased().hasSuffix(".md") ? path : path + ".md"
        let destination = VaultLinks.resolve(name, root: root, folder: currentFolder,
                                             candidates: notes.map(\.url), wiki: wiki, aliases: linkAliases)
        guard let destination else {
            error = "No note named “\(name)” was found in this vault."
            return nil
        }
        guard flush() else { return nil }
        folder = nil
        query = ""
        select(destination)
        return selected == destination ? destination : nil
    }

    private var linkAliases: [String: [URL]] {
        Dictionary(grouping: notes.flatMap { note in
            Set(note.aliases.map { "\($0.lowercased()).md" }).map { ($0, note.url) }
        }, by: { $0.0 }).mapValues { $0.map(\.1) }
    }

    var noteLinkNames: [String] {
        let paths = notes.map { relative($0.url.deletingPathExtension()) }
        let index = linkAliases
        let aliases = notes.flatMap(\.aliases).filter {
            !$0.contains(where: { "#|[]/".contains($0) }) && index["\($0.lowercased()).md"]?.count == 1
        }
        return Array(Set(paths + aliases)).sorted()
    }

    func togglePin(_ url: URL) {
        let path = relative(url)
        if pins.remove(path) == nil { pins.insert(path) }
        defaults.set(pins.sorted(), forKey: pinKey)
    }

    private var pinKey: String { "pins:\(root?.path ?? "")" }

    enum LinkUpdateChoice { case update, skip, cancel }

    private struct LinkUpdate {
        let note: URL
        let original: Data
        let rewritten: String
        let count: Int
    }

    func relocate(_ url: URL, to destination: URL,
                  choose: ((Int, Int) -> LinkUpdateChoice)? = nil) {
        guard let root, url.path != destination.path, flush(),
              VaultLinks.contains(url, in: root), VaultLinks.contains(destination, in: root) else { return }
        perform {
            refresh()
            guard notes.contains(where: { $0.url == url }) else { return }
            let rewriter = LinkRewriter(root: root, source: url, destination: destination,
                                        notes: notes.map(\.url), attachments: attachmentURLs, aliases: linkAliases)
            var updates: [LinkUpdate] = []
            var skipped: [URL] = []
            for note in notes {
                guard let data = try? Data(contentsOf: note.url), let text = String(data: data, encoding: .utf8) else {
                    skipped.append(note.url)
                    continue
                }
                let result = rewriter.rewrite(text, in: note.url)
                if result.count > 0 {
                    updates.append(LinkUpdate(note: note.url, original: data, rewritten: result.text, count: result.count))
                }
            }
            if !updates.isEmpty, VaultLinkSettings.read(from: root).alwaysUpdateLinks != true {
                let count = updates.reduce(0) { $0 + $1.count }
                switch choose?(count, updates.count) ?? confirmLinkUpdates(count, notes: updates.count) {
                case .update: break
                case .skip: updates = []; skipped = []
                case .cancel: return
                }
            }
            // The prompt runs a nested event loop; the workspace can change while it is open.
            guard self.root == root, flush() else { return }
            guard VaultLinks.contains(url, in: root), VaultLinks.contains(destination, in: root) else { return }
            try files.moveItem(at: url, to: destination)
            linkUpdateStatus = nil
            if isPinned(url) { togglePin(url); togglePin(destination) }
            let movedSelection = selected == url
            if movedSelection { selected = destination; folder = nil }
            var updatedLinks = 0
            var updatedNotes = 0
            for update in updates {
                let target = update.note == url ? destination : update.note
                do {
                    guard VaultLinks.contains(target, in: root),
                          try Data(contentsOf: target) == update.original else {
                        skipped.append(target)
                        continue
                    }
                    try Data(update.rewritten.utf8).write(to: target, options: .atomic)
                    updatedLinks += update.count
                    updatedNotes += 1
                } catch {
                    skipped.append(target)
                }
            }
            refresh()
            if movedSelection, externalBase != nil { externalPreviousURL = url }
            if updatedLinks > 0 {
                linkUpdateStatus = "Updated \(updatedLinks) \(updatedLinks == 1 ? "link" : "links") in \(updatedNotes) \(updatedNotes == 1 ? "note" : "notes")"
            }
            if !skipped.isEmpty {
                error = "The note was moved or renamed, but these notes could not be checked or updated:\n" +
                    skipped.map { relative($0) }.joined(separator: "\n")
            }
        }
    }

    private func confirmLinkUpdates(_ count: Int, notes: Int) -> LinkUpdateChoice {
        let alert = NSAlert()
        alert.messageText = "Update \(count) \(count == 1 ? "link" : "links") in \(notes) \(notes == 1 ? "note" : "notes")?"
        alert.addButton(withTitle: "Update Links")
        alert.addButton(withTitle: "Don’t Update")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[2].keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .update
        case .alertSecondButtonReturn: return .skip
        default: return .cancel
        }
    }

    func clearLinkUpdateStatus() { linkUpdateStatus = nil }

    private func uniqueNote(in folder: URL, title: String) -> URL {
        var url = folder.appendingPathComponent("\(title).md")
        var suffix = 2
        while files.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(title) \(suffix).md")
            suffix += 1
        }
        return url
    }

    private func prompt(_ title: String, defaultValue: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: defaultValue)
        field.frame.size = NSSize(width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else {
            error = "Enter a name that doesn't start with a dot or contain a slash or colon."
            return nil
        }
        return name
    }

    private func load(_ url: URL, data: Data, text: String) {
        selected = url
        savedData = data
        self.text = text
        dirty = false
        conflict = false
        externalBase = nil
        externalPreviousURL = nil
        editorToken = UUID().uuidString
    }

    private func resetEditor() {
        selected = nil
        text = ""
        savedData = Data()
        dirty = false
        conflict = false
        externalBase = nil
        externalPreviousURL = nil
        editorToken = UUID().uuidString
    }

    private func perform(_ work: () throws -> Void) {
        do { try work() } catch { self.error = error.localizedDescription }
    }
}
