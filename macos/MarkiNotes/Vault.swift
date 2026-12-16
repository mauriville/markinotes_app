import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Note: Identifiable, Hashable {
    let url: URL
    let folder: URL
    let modified: Date
    let excerpt: String
    let aliases: [String]
    var downloading = false
    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
}

@MainActor @Observable
final class Vault {
    private let files = FileManager.default
    private let defaults: UserDefaults
    private(set) var root: URL?
    private(set) var folders: [URL] = []
    private(set) var notes: [Note] = [] {
        didSet { notesRevision &+= 1 }
    }
    private var notesRevision: UInt64 = 0
    private(set) var noteLinkNames: [String] = []
    private var linkAliases: [String: [URL]] = [:]
    private var attachmentURLs: [URL] = []
    private(set) var recents: [URL] = []
    private(set) var selected: URL?
    private(set) var text = ""
    private(set) var editorToken = UUID().uuidString
    private(set) var externalBase: String?
    private(set) var externalPreviousURL: URL?
    private(set) var linkUpdateStatus: String?
    private(set) var isRelocating = false
    private(set) var isCheckingLinks = false
    private var vaultSession = UUID()
    private var watcher: VaultWatcher?
    var needsPolling: Bool { root != nil && initialScan == nil && (watcher == nil || notes.contains(where: \.downloading)) }
    private(set) var pins: Set<String> = []
    var folder: URL?
    var terminalFolder: URL?
    var query = ""
    var error: String?
    var conflict = false
    private var savedData = Data()
    private(set) var dirty = false
    private var saveTask: Task<Void, Never>?
    private var initialScan: Task<Void, Never>?
    #if DEBUG
    private(set) var scansStarted = 0
    #endif
    private var lastSave: (url: URL, path: String, date: Date)?
    private let searchCache = SearchTextCache()
    private let settingsCache = VaultSettingsCache()
    private var isApplyingRelocation = false
    private var terminationReply: ((Bool) -> Void)?
    private(set) var visibleNotes: [Note] = []
    private var displayedSearch: VaultSearch?
    private var isOpeningVault = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        recents = (defaults.stringArray(forKey: "recentVaults") ?? []).map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        // Older versions restored the first recent; an empty string records an explicit close.
        let lastPath = defaults.string(forKey: "openVault") ?? recents.first?.path
        if let lastPath, !lastPath.isEmpty, files.fileExists(atPath: lastPath) {
            open(URL(fileURLWithPath: lastPath, isDirectory: true), background: true)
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
        initialScan?.cancel()
        initialScan = nil
        watcher = nil
        lastSave = nil
        root = nil
        terminalFolder = nil
        vaultSession = UUID()
        folder = nil
        query = ""
        notes = []
        rebuildLinkNames()
        visibleNotes = []
        displayedSearch = nil
        isOpeningVault = false
        attachmentURLs = []
        folders = []
        pins = []
        linkUpdateStatus = nil
        isCheckingLinks = false
        resetEditor()
        defaults.set("", forKey: "openVault")
    }

    var searchRequest: VaultSearch {
        VaultSearch(root: root, notesRevision: notesRevision, folder: folder, query: query, pins: pins,
                    selected: query.isEmpty ? nil : selected,
                    selectedMatches: !query.isEmpty && text.localizedCaseInsensitiveContains(query))
    }

    var showsEmptySearchState: Bool {
        !isOpeningVault && visibleNotes.isEmpty && displayedSearch == searchRequest
    }

    func updateSearch(_ request: VaultSearch) async {
        if !request.query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        guard !Task.isCancelled, request == searchRequest else { return }
        let snapshot = notes
        let cache = searchCache
        let worker = Task.detached(priority: .userInitiated) { request.results(in: snapshot, using: cache) }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, request == searchRequest else { return }
        visibleNotes = result
        displayedSearch = request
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

    func open(_ url: URL, background: Bool = true) {
        guard flush() else { return }
        perform {
            var directory: ObjCBool = false
            guard files.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            initialScan?.cancel()
            initialScan = nil
            lastSave = nil
            let url = URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
            root = url
            terminalFolder = nil
            vaultSession = UUID()
            defaults.set(url.path, forKey: "openVault")
            folder = nil
            linkUpdateStatus = nil
            isCheckingLinks = false
            query = ""
            resetEditor()
            notes = []
            rebuildLinkNames()
            visibleNotes = []
            displayedSearch = nil
            isOpeningVault = background
            folders = []
            attachmentURLs = []
            recents.removeAll { $0.path == url.path }
            recents.insert(url, at: 0)
            recents = Array(recents.prefix(10))
            defaults.set(recents.map(\.path), forKey: "recentVaults")
            pins = Set(defaults.stringArray(forKey: pinKey) ?? [])
            watcher = VaultWatcher(root: url) { [weak self] events in
                guard let self, self.root == url else { return }
                if let save = self.lastSave,
                   events.allSatisfy({ event in
                       guard event.ownFileEvent else { return false }
                       if event.path == save.url.path || event.path == save.path { return true }
                       // Foundation's atomic write can report a sibling staging file.
                       return (event.path.hasPrefix(save.url.path + ".sb-") || event.path.hasPrefix(save.path + ".sb-"))
                           && !self.files.fileExists(atPath: event.path)
                   }),
                   (try? URL(fileURLWithPath: save.url.path)
                    .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) == save.date {
                    self.lastSave = nil
                    return
                }
                self.lastSave = nil
                self.scheduleScan(debounce: true)
            }
            if background {
                scheduleScan()
            } else {
                refresh()
            }
        }
    }

    func scheduleScan(debounce: Bool = false) {
        guard let root, !isApplyingRelocation else { return }
        initialScan?.cancel()
        let known = Dictionary(uniqueKeysWithValues: notes.map { ($0.url, $0) })
        initialScan = Task {
            if debounce {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            #if DEBUG
            scansStarted += 1
            #endif
            let cache = settingsCache
            let worker = Task.detached(priority: .utility) { Self.scan(root: root, known: known, settings: cache.read(from: root)) }
            let snapshot = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, self.root == root else { return }
            initialScan = nil
            apply(snapshot)
        }
    }

    func refresh() {
        guard let root else { return }
        initialScan?.cancel()
        initialScan = nil
        apply(Self.scan(root: root, known: Dictionary(uniqueKeysWithValues: notes.map { ($0.url, $0) }),
                        settings: settingsCache.read(from: root)))
    }

    private struct Snapshot: Sendable {
        var folders: [URL] = []
        var notes: [Note] = []
        var attachments: [URL] = []
    }

    nonisolated private static func scan(root: URL, known: [URL: Note], settings: VaultLinkSettings) -> Snapshot? {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
            .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        guard let enumerator = files.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                               options: [.skipsPackageDescendants]) else { return nil }
        var newFolders: [URL] = []
        var newNotes: [Note] = []
        var newAttachments: [URL] = []
        let hasIgnoreFilters = settings.userIgnoreFilters?.isEmpty == false
        let rootComponents = root.pathComponents
        let physicalComponents: [String]
        if let physical = realpath(root.path, nil) {
            physicalComponents = URL(fileURLWithPath: String(cString: physical)).pathComponents
            free(physical)
        } else {
            physicalComponents = rootComponents
        }
        for case let entry as URL in enumerator {
            if Task.isCancelled { return nil }
            guard let values = try? entry.resourceValues(forKeys: keys) else { continue }
            // Foundation can enumerate /var/... as /private/var/.... Keep vault URLs
            // rooted at the same path for new, existing, and not-yet-moved files.
            let components = entry.pathComponents
            guard components.starts(with: rootComponents) || components.starts(with: physicalComponents) else { continue }
            let url = components.starts(with: rootComponents) ? entry
                : root.appendingPathComponent(components.dropFirst(physicalComponents.count).joined(separator: "/"),
                                              isDirectory: values.isDirectory == true)
            let placeholder = url.lastPathComponent.hasPrefix(".") && url.pathExtension == "icloud"
            let item = placeholder
                ? url.deletingLastPathComponent().appendingPathComponent(String(url.deletingPathExtension().lastPathComponent.dropFirst()))
                : url
            if item.lastPathComponent.hasPrefix(".") {
                enumerator.skipDescendants()
                continue
            }
            if hasIgnoreFilters, settings.excludes(item.pathComponents.dropFirst(rootComponents.count).joined(separator: "/")) {
                enumerator.skipDescendants()
                continue
            }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
            } else if values.isDirectory == true {
                newFolders.append(url)
            } else if values.isRegularFile == true && item.pathExtension.lowercased() == "md" {
                let date = values.contentModificationDate ?? .distantPast
                if placeholder || values.ubiquitousItemDownloadingStatus == .notDownloaded {
                    try? files.startDownloadingUbiquitousItem(at: item)
                    newNotes.append(Note(url: item, folder: item.deletingLastPathComponent(),
                                         modified: date, excerpt: "Downloading from iCloud…", aliases: [], downloading: true))
                } else if let old = known[url], old.modified == date, !old.downloading {
                    newNotes.append(old)
                } else {
                    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    newNotes.append(makeNote(url: url, date: date, text: text))
                }
            } else if values.isRegularFile == true {
                newAttachments.append(url)
            }
        }
        let unique = Dictionary(newNotes.map { ($0.url.path, $0) }, uniquingKeysWith: { first, second in
            first.downloading ? second : first
        })
        return Snapshot(folders: newFolders.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                         notes: unique.keys.sorted().compactMap { unique[$0] }, attachments: newAttachments)
    }

    nonisolated private static func makeNote(url: URL, date: Date, text: String) -> Note {
        let excerpt = text.split(maxSplits: 3, whereSeparator: \.isNewline).prefix(3)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# \t")) }
            .joined(separator: " ")
        return Note(url: url, folder: url.deletingLastPathComponent(), modified: date,
                    excerpt: String(excerpt.prefix(100)), aliases: VaultLinks.aliases(in: text))
    }

    private func apply(_ snapshot: Snapshot?) {
        isOpeningVault = false
        guard let snapshot else { return }
        attachmentURLs = snapshot.attachments
        let sortedFolders = snapshot.folders
        let sortedNotes = snapshot.notes
        if folders != sortedFolders { folders = sortedFolders }
        if notes != sortedNotes {
            let linksChanged = notes.count != sortedNotes.count || !zip(notes, sortedNotes).allSatisfy {
                $0.id == $1.id && $0.aliases == $1.aliases
            }
            notes = sortedNotes
            if linksChanged { rebuildLinkNames() }
        }
        if let folder, !folders.contains(folder) { self.folder = nil }
        reconcileSelectedNote()
    }

    private func reconcileSelectedNote() {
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
        if let url, notes.contains(where: { $0.url == url && $0.downloading }) {
            try? files.startDownloadingUbiquitousItem(at: url)
            error = "Downloading from iCloud… Try opening this note again once it’s available."
            return
        }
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
        guard !isApplyingRelocation else { return false }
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
            let file = URL(fileURLWithPath: selected.path)
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            if let physical = realpath(file.path, nil) {
                lastSave = (file, String(cString: physical), date)
                free(physical)
            } else {
                lastSave = (file, file.path, date)
            }
            let index = noteInsertionIndex(for: file.path)
            if index < notes.count, notes[index].url.path == file.path {
                let updated = Self.makeNote(url: notes[index].url, date: date, text: text)
                let aliasesChanged = updated.aliases != notes[index].aliases
                notes[index] = updated
                if aliasesChanged { rebuildLinkNames() }
            }
            // A scan started before this write can contain stale metadata.
            if initialScan != nil { scheduleScan(debounce: true) }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func deferTerminationWhileWriting(_ reply: @escaping (Bool) -> Void) -> Bool {
        guard isApplyingRelocation else { return false }
        if terminationReply == nil { terminationReply = reply }
        return true
    }

    func resolveConflict(keepEdits: Bool) {
        guard !isApplyingRelocation, let selected else { return }
        perform {
            if keepEdits {
                let copy = uniqueNote(in: selected.deletingLastPathComponent(), title: "\(selected.deletingPathExtension().lastPathComponent) (Recovered)")
                let data = Data(text.utf8)
                try data.write(to: copy, options: .withoutOverwriting)
                load(copy, data: data, text: text)
                insertNote(copy, text: text)
                rebuildLinkNames()
            } else {
                resetEditor()
                select(selected)
            }
            scheduleScan(debounce: true)
        }
    }

    func newNote() { newNote(in: nil) }

    func newNote(in target: URL?) {
        guard let root, flush() else { return }
        perform {
            let destination = try target ?? newNoteFolder(root)
            if target != nil {
                guard isManagedFolder(destination, under: root) else { return }
            } else {
                try files.createDirectory(at: destination, withIntermediateDirectories: true)
            }
            let url = uniqueNote(in: destination, title: "Untitled")
            try Data().write(to: url, options: .withoutOverwriting)
            if target != nil { folder = destination }
            else if folder != nil, folder?.path != destination.path { folder = nil }
            query = ""
            insertFolder(destination)
            insertNote(url, text: "")
            rebuildLinkNames()
            select(url)
            scheduleScan(debounce: true)
        }
    }

    func newFolder() { newFolder(in: nil) }

    func newFolder(in target: URL?) {
        guard let root else { return }
        let session = vaultSession
        let destination = target ?? folder ?? root
        guard let name = prompt("New Folder", defaultValue: "Untitled Folder"),
              vaultSession == session, flush(),
              destination == root || isManagedFolder(destination, under: root) else { return }
        perform {
            let url = destination.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: url, withIntermediateDirectories: false)
            if insertFolder(url) { folder = url }
            scheduleScan(debounce: true)
        }
    }

    func rename(_ url: URL) {
        guard !isRelocating else { return }
        guard let name = prompt("Rename Note", defaultValue: url.deletingPathExtension().lastPathComponent) else { return }
        let filename = name.lowercased().hasSuffix(".md") ? name : "\(name).md"
        Task { await relocate(url, to: url.deletingLastPathComponent().appendingPathComponent(filename)) }
    }

    func canDuplicate(_ url: URL) -> Bool {
        !isRelocating && notes.contains { $0.url == url && !$0.downloading }
    }

    func duplicate(_ url: URL) {
        guard let root, canDuplicate(url), isIndexable(url, under: root), flush() else { return }
        perform {
            let data = try Data(contentsOf: url)
            guard let content = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            let directory = url.deletingLastPathComponent()
            let copy = uniqueNote(in: directory, title: "\(url.deletingPathExtension().lastPathComponent) copy")
            try data.write(to: copy, options: .withoutOverwriting)
            if folder != nil { folder = directory == root ? nil : directory }
            query = ""
            insertNote(copy, text: content)
            rebuildLinkNames()
            load(copy, data: data, text: content)
            scheduleScan(debounce: true)
        }
    }

    func move(_ url: URL, into destination: URL) {
        Task { await relocate(url, to: destination.appendingPathComponent(url.lastPathComponent)) }
    }

    func renameFolder(_ url: URL) {
        guard !isRelocating, let root, isManagedFolder(url, under: root) else { return }
        let session = vaultSession
        guard let name = prompt("Rename Folder", defaultValue: url.lastPathComponent),
              vaultSession == session else { return }
        let destination = url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        Task {
            guard vaultSession == session else { return }
            await relocate(url, to: destination, directory: true)
        }
    }

    func moveFolder(_ url: URL, into parent: URL) {
        guard let root, parent == root || isManagedFolder(parent, under: root) else { return }
        let session = vaultSession
        Task {
            guard vaultSession == session else { return }
            await relocate(url, to: parent.appendingPathComponent(url.lastPathComponent, isDirectory: true), directory: true)
        }
    }

    private func isManagedFolder(_ url: URL, under root: URL) -> Bool {
        guard isIndexable(url, under: root),
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true, values.isPackage != true else { return false }
        return folders.contains { $0.path == url.path }
    }

    func confirmTrashFolder(_ url: URL) {
        guard !isRelocating, let root, isManagedFolder(url, under: root) else { return }
        let session = vaultSession
        let count = notes.count { $0.url.pathComponents.starts(with: url.pathComponents) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move “\(url.lastPathComponent)” to Trash?"
        alert.informativeText = "The folder and all its contents will be moved to Trash, including \(count) \(count == 1 ? "note" : "notes")."
        alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn, vaultSession == session else { return }
        trashFolder(url)
    }

    func trashFolder(_ url: URL) {
        guard !isRelocating, let root, isManagedFolder(url, under: root), flush() else { return }
        perform {
            try sendToTrash(url, under: root)
            let components = url.pathComponents
            if selected?.pathComponents.starts(with: components) == true { resetEditor() }
            if folder?.pathComponents.starts(with: components) == true { folder = nil }
            if terminalFolder?.pathComponents.starts(with: components) == true { terminalFolder = nil }
            folders.removeAll { $0.pathComponents.starts(with: components) }
            notes.removeAll { $0.url.pathComponents.starts(with: components) }
            attachmentURLs.removeAll { $0.pathComponents.starts(with: components) }
            let prefix = relative(url) + "/"
            pins = pins.filter { !$0.hasPrefix(prefix) }
            defaults.set(pins.sorted(), forKey: pinKey)
            rebuildLinkNames()
            scheduleScan(debounce: true)
        }
    }

    func trash(_ url: URL) {
        guard let root, VaultLinks.contains(url, in: root), flush() else { return }
        perform {
            try sendToTrash(url, under: root)
            if isPinned(url) { togglePin(url) }
            if selected == url { resetEditor() }
            if let index = notes.firstIndex(where: { $0.url.path == url.path }) {
                notes.remove(at: index)
                rebuildLinkNames()
            }
            scheduleScan(debounce: true)
        }
    }

    private func sendToTrash(_ url: URL, under root: URL) throws {
        if settingsCache.read(from: root).trashOption == "local" {
            let trash = root.appendingPathComponent(".trash", isDirectory: true)
            guard VaultLinks.contains(trash, in: root) else { throw CocoaError(.fileWriteNoPermission) }
            try files.createDirectory(at: trash, withIntermediateDirectories: true)
            try files.moveItem(at: url, to: availableAttachment(url.lastPathComponent, in: trash))
        } else {
            try files.trashItem(at: url, resultingItemURL: nil)
        }
    }

    private func insertNote(_ url: URL, text: String) {
        guard let root, isIndexable(url, under: root) else { return }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
        let note = Self.makeNote(url: url, date: date, text: text)
        let index = noteInsertionIndex(for: url.path)
        if index < notes.count, notes[index].url.path == url.path {
            notes[index] = note
        } else {
            notes.insert(note, at: index)
        }
    }

    // Vault snapshots and local inserts keep notes in path order.
    private func noteInsertionIndex(for path: String) -> Int {
        var low = 0
        var high = notes.count
        while low < high {
            let middle = low + (high - low) / 2
            if notes[middle].url.path < path { low = middle + 1 }
            else { high = middle }
        }
        return low
    }

    @discardableResult
    private func insertFolder(_ url: URL) -> Bool {
        guard let root, isIndexable(url, under: root) else { return false }
        var pending: [URL] = []
        var directory = url.standardizedFileURL
        while directory.path != root.path, !folders.contains(where: { $0.path == directory.path }) {
            pending.append(directory)
            directory.deleteLastPathComponent()
        }
        if !pending.isEmpty {
            folders = (folders + pending).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return true
    }

    private func isIndexable(_ url: URL, under root: URL) -> Bool {
        let file = url.standardizedFileURL
        guard file.pathComponents.starts(with: root.pathComponents), VaultLinks.contains(file, in: root) else { return false }
        let settings = settingsCache.read(from: root)
        var directory = file
        while directory.path != root.path {
            let values = try? directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isPackageKey])
            if directory.lastPathComponent.hasPrefix(".") || settings.excludes(relative(directory))
                || values?.isSymbolicLink == true || (directory != file && values?.isPackage == true) { return false }
            directory.deleteLastPathComponent()
        }
        return true
    }

    private func newNoteFolder(_ root: URL) throws -> URL {
        let settings = settingsCache.read(from: root)
        let destination: URL
        switch settings.newFileLocation {
        case "root": destination = root
        case "current": destination = selected?.deletingLastPathComponent() ?? folder ?? root
        case "folder": destination = root.appendingPathComponent(settings.newFileFolderPath ?? "", isDirectory: true)
        default: destination = folder ?? root
        }
        guard VaultLinks.contains(destination, in: root) else { throw CocoaError(.fileWriteNoPermission) }
        return destination.standardizedFileURL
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
            let settings = settingsCache.read(from: root)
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
        let settings = settingsCache.read(from: root)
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
            if wiki { return createLinkedNote(name, root: root, currentFolder: currentFolder) }
            error = "No note named “\(name)” was found in this vault."
            return nil
        }
        guard flush() else { return nil }
        folder = nil
        query = ""
        select(destination)
        return selected == destination ? destination : nil
    }

    func isMissingWikiLink(_ target: String) -> Bool {
        guard let root, target.hasPrefix("note:"), let decoded = target.dropFirst(5).removingPercentEncoding else { return false }
        let path = String(decoded.prefix { $0 != "#" })
        guard !path.isEmpty, attachmentFile(target) == nil else { return false }
        let name = path.lowercased().hasSuffix(".md") ? path : path + ".md"
        return VaultLinks.resolve(name, root: root, folder: selected?.deletingLastPathComponent() ?? root,
                                  candidates: notes.map(\.url), wiki: true, aliases: linkAliases) == nil
    }

    private func createLinkedNote(_ name: String, root: URL, currentFolder: URL) -> URL? {
        guard flush() else { return nil }
        do {
            let path = name.hasPrefix("/") ? String(name.dropFirst()) : name
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            let explicitRelative = path.hasPrefix("./") || path.hasPrefix("../")
            guard let last = parts.last, !last.hasPrefix("."), !last.isEmpty,
                  parts.allSatisfy({ !$0.isEmpty && !$0.contains(where: { $0 == ":" || $0 == "\\" || $0.isNewline || $0 == "\0" }) }),
                  !parts.contains(where: { $0.hasPrefix(".") && $0 != "." && $0 != ".." }),
                  explicitRelative || !parts.contains(where: { $0 == "." || $0 == ".." }) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            if !path.contains("/"), !name.hasPrefix("/"),
               notes.contains(where: { $0.url.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }) ||
               linkAliases[name.lowercased()] != nil {
                error = "More than one note matches “\(name)”. Use the full vault path."
                return nil
            }
            let base = explicitRelative ? currentFolder : (path.contains("/") || name.hasPrefix("/") ? root : try newNoteFolder(root))
            let destination = base.appendingPathComponent(path).standardizedFileURL
            guard VaultLinks.contains(destination, in: root),
                  !settingsCache.read(from: root).excludes(relative(destination)) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: destination, options: .withoutOverwriting)
            folder = nil
            query = ""
            select(destination)
            scheduleScan()
            return selected == destination ? destination : nil
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    private func rebuildLinkNames() {
        let index = Self.aliasIndex(notes)
        linkAliases = index
        let paths = notes.map { relative($0.url.deletingPathExtension()) }
        let aliases = notes.flatMap(\.aliases).filter {
            !$0.contains(where: { "#|[]/".contains($0) }) && index["\($0.lowercased()).md"]?.count == 1
        }
        noteLinkNames = Array(Set(paths + aliases)).sorted()
    }

    nonisolated private static func aliasIndex(_ notes: [Note]) -> [String: [URL]] {
        Dictionary(grouping: notes.flatMap { note in
            Set(note.aliases.map { "\($0.lowercased()).md" }).map { ($0, note.url) }
        }, by: { $0.0 }).mapValues { $0.map(\.1) }
    }

    func togglePin(_ url: URL) {
        let path = relative(url)
        if pins.remove(path) == nil { pins.insert(path) }
        defaults.set(pins.sorted(), forKey: pinKey)
    }

    private var pinKey: String { "pins:\(root?.path ?? "")" }

    enum LinkUpdateChoice { case update, skip, cancel }

    private struct LinkUpdate: Sendable {
        let note: URL
        let original: Data
        let rewritten: String
        let count: Int
    }

    private struct RelocationPlan: Sendable {
        let source: URL
        let moved: [URL: URL]
        var updates: [LinkUpdate]
        var skipped: [URL]
        let alwaysUpdate: Bool
    }

    private struct AppliedLinks: Sendable {
        var rewritten: [String: Note] = [:]
        var skipped: [URL] = []
        var linkCount = 0
        var movedText: String?
    }

    nonisolated private static func relocatedURL(_ url: URL, from source: URL, to destination: URL,
                                                 directory: Bool) -> URL? {
        if url.path == source.path { return destination }
        let components = source.pathComponents
        guard directory, url.pathComponents.starts(with: components) else { return nil }
        let suffix = url.pathComponents.dropFirst(components.count).joined(separator: "/")
        return destination.appendingPathComponent(suffix, isDirectory: url.hasDirectoryPath)
    }

    nonisolated private static func writeRelocatedLinks(_ updates: [LinkUpdate], moved: [URL: URL], destination: URL,
                                                        directory: Bool, root: URL) -> AppliedLinks {
        var result = AppliedLinks()
        for update in updates {
            let target = moved[update.note] ?? update.note
            do {
                guard VaultLinks.contains(target, in: root), try Data(contentsOf: target) == update.original else {
                    result.skipped.append(target)
                    continue
                }
                try Data(update.rewritten.utf8).write(to: target, options: .atomic)
                let file = URL(fileURLWithPath: target.path)
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast
                result.rewritten[target.path] = makeNote(url: target, date: date, text: update.rewritten)
                result.linkCount += update.count
                if target == destination { result.movedText = update.rewritten }
            } catch {
                result.skipped.append(target)
            }
        }
        if !directory, result.movedText == nil {
            result.movedText = try? String(contentsOf: destination, encoding: .utf8)
        }
        return result
    }

    nonisolated private static func prepareRelocation(_ url: URL, to destination: URL, root: URL,
                                                      directory: Bool, known: [URL: Note],
                                                      settings: VaultLinkSettings) -> RelocationPlan? {
        guard let snapshot = scan(root: root, known: known, settings: settings) else { return nil }
        let sourcePath = url.resolvingSymlinksInPath().path
        let source = directory ? snapshot.folders.first { $0.path == url.path }
            : snapshot.notes.first { $0.url.path == url.path }?.url
                ?? snapshot.notes.first { $0.url.resolvingSymlinksInPath().path == sourcePath }?.url
        guard let source else { return nil }
        let noteURLs = snapshot.notes.map(\.url)
        let moved = Dictionary(uniqueKeysWithValues: Set(noteURLs + snapshot.attachments).compactMap { file in
            relocatedURL(file, from: source, to: destination, directory: directory).map { (file, $0) }
        })
        let rewriter = LinkRewriter(root: root, moved: moved, notes: noteURLs, attachments: snapshot.attachments,
                                    aliases: aliasIndex(snapshot.notes))
        var updates: [LinkUpdate] = []
        var skipped: [URL] = []
        for note in snapshot.notes {
            if Task.isCancelled { return nil }
            guard let data = try? Data(contentsOf: note.url), let text = String(data: data, encoding: .utf8) else {
                skipped.append(note.url)
                continue
            }
            let result = rewriter.rewrite(text, in: note.url)
            if result.count > 0 {
                updates.append(LinkUpdate(note: note.url, original: data, rewritten: result.text, count: result.count))
            }
        }
        return RelocationPlan(source: source, moved: moved, updates: updates, skipped: skipped,
                              alwaysUpdate: settings.alwaysUpdateLinks == true)
    }

    func relocate(_ url: URL, to destination: URL, directory: Bool = false,
                  choose: ((Int, Int) -> LinkUpdateChoice)? = nil) async {
        guard !isRelocating, let root, url.path != destination.path,
              VaultLinks.contains(url, in: root), VaultLinks.contains(destination, in: root) else { return }
        if directory {
            guard isManagedFolder(url, under: root),
                  !destination.pathComponents.starts(with: url.pathComponents),
                  !destination.standardizedFileURL.pathComponents.starts(with: url.standardizedFileURL.pathComponents) else { return }
        }
        guard flush() else { return }
        isRelocating = true
        let session = vaultSession
        let progress = Task {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            if vaultSession == session { isCheckingLinks = true }
        }
        defer {
            progress.cancel()
            isCheckingLinks = false
            isRelocating = false
            if let reply = terminationReply {
                terminationReply = nil
                reply(flush())
            }
        }
        let known = Dictionary(uniqueKeysWithValues: notes.map { ($0.url, $0) })
        let cache = settingsCache
        let worker = Task.detached(priority: .userInitiated) {
            Self.prepareRelocation(url, to: destination, root: root, directory: directory,
                                   known: known, settings: cache.read(from: root))
        }
        let prepared = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        progress.cancel()
        guard !Task.isCancelled, vaultSession == session, let prepared else { return }
        isCheckingLinks = false
        do {
            let url = prepared.source
            var updates = prepared.updates
            var skipped = prepared.skipped
            if !updates.isEmpty, !prepared.alwaysUpdate {
                let count = updates.reduce(0) { $0 + $1.count }
                switch choose?(count, updates.count) ?? confirmLinkUpdates(count, notes: updates.count) {
                case .update: break
                case .skip: updates = []; skipped = []
                case .cancel: return
                }
            }
            // The prompt runs a nested event loop; the workspace can change while it is open.
            guard !Task.isCancelled, vaultSession == session, flush(), files.fileExists(atPath: url.path) else { return }
            guard VaultLinks.contains(url, in: root), VaultLinks.contains(destination, in: root) else { return }
            if directory, !isManagedFolder(url, under: root) { return }
            func relocated(_ file: URL) -> URL? {
                Self.relocatedURL(file, from: url, to: destination, directory: directory)
            }
            let movedFrom = selected
            let newSelection = selected.flatMap { file in
                if directory { return relocated(file) }
                return file.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path ? destination : nil
            }
            try files.moveItem(at: url, to: destination)
            linkUpdateStatus = nil
            if directory {
                let prefix = relative(url) + "/"
                let replacement = relative(destination) + "/"
                pins = Set(pins.map { $0.hasPrefix(prefix) ? replacement + $0.dropFirst(prefix.count) : $0 })
                defaults.set(pins.sorted(), forKey: pinKey)
                if let renamedFolder = folder.flatMap(relocated) { folder = renamedFolder }
                if let renamedFolder = terminalFolder.flatMap(relocated) { terminalFolder = renamedFolder }
            } else if isPinned(url) {
                togglePin(url)
                if !isPinned(destination) { togglePin(destination) }
            }
            if let newSelection {
                selected = newSelection
                if !directory { folder = nil }
            }
            // Finish writes once the move has happened. Autosave and vault switching
            // must wait, but the editor can still accept keystrokes.
            isApplyingRelocation = true
            initialScan?.cancel()
            initialScan = nil
            let pendingUpdates = updates
            let applied = await Task.detached(priority: .userInitiated) {
                Self.writeRelocatedLinks(pendingUpdates, moved: prepared.moved, destination: destination,
                                         directory: directory, root: root)
            }.value
            isApplyingRelocation = false
            skipped = skipped.map { relocated($0) ?? $0 } + applied.skipped
            notes = notes.compactMap { note in
                guard let newURL = relocated(note.url) else { return applied.rewritten[note.url.path] ?? note }
                guard directory, isIndexable(newURL, under: root) else { return nil }
                return applied.rewritten[newURL.path] ?? Note(url: newURL, folder: newURL.deletingLastPathComponent(),
                    modified: note.modified, excerpt: note.excerpt, aliases: note.aliases, downloading: note.downloading)
            }.sorted { $0.url.path < $1.url.path }
            if directory {
                folders = folders.compactMap { old in
                    guard let new = relocated(old) else { return old }
                    return isIndexable(new, under: root) ? new : nil
                }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                attachmentURLs = attachmentURLs.compactMap { old in
                    guard let new = relocated(old) else { return old }
                    return isIndexable(new, under: root) ? new : nil
                }
                if let folder, !folders.contains(folder) { self.folder = nil }
            }
            if let contents = applied.movedText {
                insertNote(destination, text: contents)
            }
            rebuildLinkNames()
            reconcileSelectedNote()
            if newSelection != nil, externalBase != nil { externalPreviousURL = movedFrom }
            if dirty, !conflict { _ = flush() }
            scheduleScan(debounce: true)
            let updatedLinks = applied.linkCount
            let updatedNotes = applied.rewritten.count
            if updatedLinks > 0 {
                linkUpdateStatus = "Updated \(updatedLinks) \(updatedLinks == 1 ? "link" : "links") in \(updatedNotes) \(updatedNotes == 1 ? "note" : "notes")"
            }
            if !skipped.isEmpty {
                error = "The \(directory ? "folder" : "note") was moved or renamed, but these notes could not be checked or updated:\n" +
                    skipped.map { relative($0) }.joined(separator: "\n")
            }
        } catch {
            self.error = error.localizedDescription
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
