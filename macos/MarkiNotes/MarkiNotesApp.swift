import SwiftUI
import Combine

enum EditorMode: String, CaseIterable, Identifiable {
    case source, livePreview, reading
    var id: Self { self }
    var icon: String {
        switch self {
        case .source: "chevron.left.forwardslash.chevron.right"
        case .livePreview: "pencil.line"
        case .reading: "book"
        }
    }
    var title: String {
        switch self {
        case .source: "Source"
        case .livePreview: "Live Preview"
        case .reading: "Reading"
        }
    }
}

@main
struct MarkiNotesApp: App {
    @State private var vault: Vault
    @State private var showTerminal = false
    @AppStorage("editorMode") private var editorMode = EditorMode.livePreview
    @AppStorage("lastEditingMode") private var lastEditingMode = EditorMode.livePreview
    @AppStorage("colorTheme") private var colorTheme = ColorTheme.blue
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["MARKINOTES_UI_TEST_VAULT"],
           let id = environment["MARKINOTES_UI_TEST_ID"], UUID(uuidString: id) != nil,
           let defaults = UserDefaults(suiteName: "local.markinotes.mac.UITest.\(id)") {
            defaults.set(path, forKey: "openVault")
            _vault = State(initialValue: Vault(defaults: defaults))
            _editorMode = AppStorage(wrappedValue: .livePreview, "editorMode", store: defaults)
            _lastEditingMode = AppStorage(wrappedValue: .livePreview, "lastEditingMode", store: defaults)
            _colorTheme = AppStorage(wrappedValue: .blue, "colorTheme", store: defaults)
            return
        }
        #endif
        _vault = State(initialValue: Vault())
    }

    var body: some Scene {
        Window("MarkiNotes", id: "main") {
            Workspace(vault: vault, showTerminal: $showTerminal, editorMode: $editorMode, colorTheme: colorTheme)
                .tint(colorTheme.color)
                .frame(minWidth: 820, minHeight: 460)
                .onAppear { appDelegate.vault = vault }
                .onChange(of: editorMode) { _, mode in
                    if mode != .reading { lastEditingMode = mode }
                }
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(after: .toolbar) {
                Menu("Theme") {
                    Picker("Color theme", selection: $colorTheme) {
                        ForEach(ColorTheme.allCases) { theme in
                            Text(theme.title).tag(theme)
                        }
                    }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Note", action: vault.newNote).keyboardShortcut("n")
                    .disabled(vault.root == nil)
                Button("New Folder", action: vault.newFolder).keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(vault.root == nil)
                Divider()
                Button("Open Vault…") { vault.chooseVault(create: false) }.keyboardShortcut("o")
                Button("Create Vault…") { vault.chooseVault(create: true) }
                Button("Close Vault", action: vault.close)
                    .keyboardShortcut("w", modifiers: [.command, .option])
                    .disabled(vault.root == nil)
                Menu("Recent Vaults") {
                    ForEach(vault.availableRecents, id: \.self) { url in
                        Button(url.lastPathComponent) { vault.open(url) }.help(url.path)
                    }
                    if !vault.availableRecents.isEmpty { Divider() }
                    Button("Clear Recents", action: vault.clearRecents)
                }.disabled(vault.recents.isEmpty)
            }
            CommandMenu("Workspace") {
                Button("Search Notes") {
                    let item = NSApp.keyWindow?.toolbar?.items.first {
                        $0.itemIdentifier == WorkspaceSplitView.Controller.searchID
                    } as? NSSearchToolbarItem
                    item?.beginSearchInteraction()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(vault.root == nil)
                Button(editorMode == .reading ? "Edit Markdown" : "Read Markdown") {
                    editorMode = editorMode == .reading ? lastEditingMode : .reading
                }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(vault.selected == nil)
                Button(showTerminal ? "Hide Terminal" : "Show Terminal") { showTerminal.toggle() }
                    .keyboardShortcut("`")
                    .disabled(vault.root == nil)
            }
        }
        Settings { AppearanceSettings(theme: $colorTheme) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var vault: Vault?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if vault?.deferTerminationWhileWriting({ shouldTerminate in
            sender.reply(toApplicationShouldTerminate: shouldTerminate)
        }) == true {
            return .terminateLater
        }
        return vault?.flush() == false ? .terminateCancel : .terminateNow
    }
}

struct Workspace: View {
    @Bindable var vault: Vault
    @Binding var showTerminal: Bool
    @Binding var editorMode: EditorMode
    let colorTheme: ColorTheme
    @State private var editorActions = EditorActions()
    @State private var terminalSession = TerminalSession()
    private let refreshTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if let root = vault.root {
                WorkspaceSplitView(
                    vault: vault,
                    sidebar: AnyView(sidebar(root).tint(colorTheme.color)),
                    notes: AnyView(notesRows.tint(colorTheme.color)),
                    editor: AnyView(detail.tint(colorTheme.color)),
                    formatting: AnyView(EditorToolbar(actions: editorActions, accent: colorTheme.color)
                        .tint(colorTheme.color)
                        .disabled(vault.selected == nil || editorMode == .reading)),
                    noteActions: AnyView(noteActionsButton.tint(colorTheme.color))
                )
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "note.text").font(.system(size: 42, weight: .light))
                        .foregroundStyle(colorTheme.color)
                    Text("MarkiNotes").font(.largeTitle.weight(.semibold))
                    Text("Open a folder of Markdown notes or start a new vault.").foregroundStyle(.secondary)
                    HStack {
                        Button("Open Vault…") { vault.chooseVault(create: false) }
                            .buttonStyle(.borderedProminent)
                        Button("Create Vault…") { vault.chooseVault(create: true) }
                    }.padding(.top, 4)
                    if !vault.availableRecents.isEmpty {
                        VStack(spacing: 6) {
                            Text("Recent Vaults").font(.caption).foregroundStyle(.secondary)
                            ForEach(vault.availableRecents.prefix(4), id: \.self) { url in
                                Button(url.lastPathComponent) { vault.open(url) }
                                    .buttonStyle(.link)
                                    .help(url.path)
                            }
                        }.padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: vault.root) { _, root in
            terminalSession.stop()
            if let root, showTerminal { terminalSession.show(root: root, folder: nil) }
            if root == nil { showTerminal = false }
        }
        .onChange(of: showTerminal, initial: true) { _, shown in
            if shown, let root = vault.root {
                terminalSession.show(root: root, folder: vault.terminalFolder)
            } else {
                terminalSession.hide()
                vault.terminalFolder = nil
            }
        }
        .onDisappear { terminalSession.stop() }
        .onReceive(refreshTimer) { _ in if vault.needsPolling { vault.scheduleScan() } }
        .task(id: vault.linkUpdateStatus) {
            guard vault.linkUpdateStatus != nil else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            vault.clearLinkUpdateStatus()
        }
        .alert("MarkiNotes", isPresented: Binding(get: { vault.error != nil }, set: { if !$0 { vault.error = nil } })) {
            Button("OK") { vault.error = nil }
        } message: { Text(vault.error ?? "") }
        .alert("This note changed on disk", isPresented: Binding(get: { vault.conflict }, set: { _ in })) {
            Button("Save Edits as a Copy") { vault.resolveConflict(keepEdits: true) }
            Button("Reload from Disk", role: .destructive) { vault.resolveConflict(keepEdits: false) }
        } message: { Text("Save a recovered copy to keep your edits alongside the external version.") }
    }

    private func sidebar(_ root: URL) -> some View {
        VStack(spacing: 0) {
            List(selection: Binding<URL?>(get: { vault.folder ?? root }, set: { value in
                let next = value == root ? nil : value
                if vault.flush() {
                    vault.folder = next
                    if let next, vault.selected?.deletingLastPathComponent() != next { vault.select(nil) }
                }
            })) {
                Section {
                    sidebarLabel("All Notes", icon: "tray.full")
                        .tag(root)
                        .listRowBackground(vault.folder == nil ? ThemedListSelection(theme: colorTheme) : nil)
                    ForEach(vault.folders, id: \.self) { folder in
                        let path = vault.relative(folder)
                        sidebarLabel(folder.lastPathComponent, icon: "folder")
                            .padding(.leading, CGFloat(path.split(separator: "/").count - 1) * 13)
                            .help(path)
                            .tag(folder)
                            .listRowBackground(vault.folder == folder ? ThemedListSelection(theme: colorTheme) : nil)
                            .contextMenu { folderActions(folder) }
                    }
                } header: { Text(root.lastPathComponent) }
            }
            .listStyle(.sidebar)
            Divider()
            HStack {
                Menu {
                    Button("Open Vault…") { vault.chooseVault(create: false) }
                    Button("Create Vault…") { vault.chooseVault(create: true) }
                    Button("Close Vault", action: vault.close)
                    if !vault.recents.isEmpty { Divider() }
                    ForEach(vault.availableRecents, id: \.self) { recent in
                        Button(recent.lastPathComponent) { vault.open(recent) }
                            .help(recent.path)
                    }
                    if !vault.recents.isEmpty {
                        Button("Clear Recents", action: vault.clearRecents)
                    }
                } label: { Label("Vaults", systemImage: "externaldrive") }
                Spacer()
                Button(action: vault.newFolder) { Image(systemName: "folder.badge.plus") }
                    .accessibilityLabel("New Folder")
            }.padding(10).background(.bar)
        }
    }

    private func sidebarLabel(_ title: String, icon: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(colorTheme.color)
        }
        .listItemTint(colorTheme.color)
    }

    private var noteActionsButton: some View {
        Menu {
            if let note = vault.selected { noteActions(note) }
        } label: {
            Label("Note Actions", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(vault.selected == nil)
        .padding(.horizontal, 6)
    }

    private var notesRows: some View {
        let request = vault.searchRequest
        let notes = vault.visibleNotes
        return List(selection: Binding(get: { vault.selected }, set: vault.select)) {
            ForEach(notes) { note in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(note.title).fontWeight(.semibold).lineLimit(1)
                        if vault.isPinned(note.url) { Image(systemName: "pin.fill").imageScale(.small) }
                    }
                    Text(note.excerpt.isEmpty ? "Empty note" : note.excerpt)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    Text(note.modified, style: .date).font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 5)
                    .tag(note.id)
                    .listRowBackground(vault.selected == note.url ? ThemedListSelection(theme: colorTheme) : nil)
                    .contextMenu { noteActions(note.url) }
            }
        }
        .overlay {
            if vault.showsEmptySearchState {
                Text(vault.query.isEmpty ? "No notes here yet" : "No matching notes")
                    .foregroundStyle(.secondary).allowsHitTesting(false)
            }
        }
        .task(id: request) { await vault.updateSearch(request) }
    }

    @ViewBuilder
    private func noteActions(_ url: URL) -> some View {
        Button("Rename…") { vault.rename(url) }.disabled(vault.isRelocating)
        Button("Duplicate") { vault.duplicate(url) }.disabled(!vault.canDuplicate(url))
        Button(vault.isPinned(url) ? "Unpin" : "Pin") { vault.togglePin(url) }
        Menu("Move to Folder") {
            if let root = vault.root {
                Button("Vault Root") { vault.move(url, into: root) }
            }
            ForEach(vault.folders, id: \.self) { folder in
                Button(vault.relative(folder)) { vault.move(url, into: folder) }
            }
        }
        .disabled(vault.isRelocating)
        Divider()
        pathActions(url)
        Button("Open in Terminal") { openInTerminal(url.deletingLastPathComponent()) }
            .disabled(vault.isRelocating)
        Divider()
        Button("Move to Trash", role: .destructive) { vault.trash(url) }
    }

    @ViewBuilder
    private func folderActions(_ folder: URL) -> some View {
        Button("New Note in Folder") { vault.newNote(in: folder) }
            .disabled(vault.isRelocating)
        Button("New Subfolder…") { vault.newFolder(in: folder) }
            .disabled(vault.isRelocating)
        Divider()
        Button("Rename Folder…") { vault.renameFolder(folder) }
            .disabled(vault.isRelocating)
        Menu("Move to Folder") {
            let parent = folder.deletingLastPathComponent()
            if let root = vault.root, parent.standardizedFileURL != root.standardizedFileURL {
                Button("Vault Root") { vault.moveFolder(folder, into: root) }
            }
            ForEach(vault.folders.filter {
                $0.path != parent.path && !$0.pathComponents.starts(with: folder.pathComponents)
            }, id: \.self) { destination in
                Button(vault.relative(destination)) { vault.moveFolder(folder, into: destination) }
            }
        }
        .disabled(vault.isRelocating)
        Divider()
        pathActions(folder)
        Button("Open in Terminal") { openInTerminal(folder) }
            .disabled(vault.isRelocating)
        Divider()
        Button("Move to Trash…", role: .destructive) { vault.confirmTrashFolder(folder) }
            .disabled(vault.isRelocating)
    }

    @ViewBuilder
    private func pathActions(_ url: URL) -> some View {
        Button("Copy Relative Path") { copyPath(vault.relative(url)) }
        Button("Copy Full Path") { copyPath(url.path) }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    private func openInTerminal(_ folder: URL) {
        guard !vault.isRelocating, let root = vault.root else { return }
        vault.terminalFolder = folder
        terminalSession.restart(root: root, folder: folder)
        showTerminal = true
    }

    private var detail: some View {
        let terminal = showTerminal ? terminalSession.terminal : nil
        return VSplitView {
            if vault.selected != nil {
                MarkdownEditor(vault: vault, token: vault.editorToken, mode: editorMode,
                               actions: editorActions, colorTheme: colorTheme)
                    .frame(minHeight: 190, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No Note Selected", systemImage: "note.text",
                                       description: Text("Choose a note or press ⌘N to start one."))
                    .frame(maxWidth: .infinity, minHeight: 190, maxHeight: terminal == nil ? .infinity : 190)
            }
            if let terminal {
                VStack(alignment: .leading, spacing: 0) {
                    Label("Terminal", systemImage: "terminal")
                        .font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 7)
                    VaultTerminal(terminal: terminal, colorTheme: colorTheme)
                }
                .frame(minHeight: 105, idealHeight: vault.selected == nil ? nil : 215,
                       maxHeight: vault.selected == nil ? .infinity : nil)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
    }

    private var statusBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Toggle(isOn: $showTerminal) {
                    Label("Terminal", systemImage: "terminal")
                }
                .toggleStyle(.button)
                .labelStyle(.iconOnly)
                .help(showTerminal ? "Hide Terminal" : "Show Terminal")

                if let note = vault.selected {
                    Divider().frame(height: 14)
                    notePath(note)
                        .layoutPriority(1)
                    Divider().frame(height: 14)
                    if let summary = vault.isCheckingLinks ? "Checking links…" : vault.linkUpdateStatus {
                        Text(summary).lineLimit(1).help(summary)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                Text(vault.conflict ? "Conflict" : vault.dirty ? "Editing" : "Saved")
                                Text("\(editorActions.words.formatted()) words")
                                Text("\(editorActions.characters.formatted()) chars")
                                editorPosition
                            }.fixedSize()
                            HStack(spacing: 6) {
                                Text(vault.conflict ? "Conflict" : vault.dirty ? "Editing" : "Saved")
                                editorPosition
                            }.fixedSize()
                            Text(vault.conflict ? "Conflict" : vault.dirty ? "Editing" : "Saved")
                                .fixedSize()
                        }
                    }
                }
                Spacer(minLength: 0)
                Divider().frame(height: 14)
                HStack(spacing: 4) {
                    ForEach(EditorMode.allCases) { mode in
                        Toggle(isOn: Binding(
                            get: { editorMode == mode },
                            set: { if $0 { editorMode = mode } }
                        )) {
                            Label(mode.title, systemImage: mode.icon)
                        }
                        .toggleStyle(.button)
                        .labelStyle(.iconOnly)
                        .accessibilityAddTraits(editorMode == mode ? .isSelected : [])
                        .help(mode == .reading ? "Reading (⌘E)" : mode.title)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Editor Mode")
                .fixedSize()
                .disabled(vault.selected == nil)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
        .background(.bar)
    }

    private func notePath(_ note: URL) -> some View {
        Menu {
            pathActions(note)
            Button("Open in Terminal") { openInTerminal(note.deletingLastPathComponent()) }
                .disabled(vault.isRelocating)
        } label: {
            Label {
                Text(vault.relative(note))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(systemName: "doc.text")
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(minWidth: 48, idealWidth: 150, maxWidth: 200)
        .help(note.path)
    }

    private var editorPosition: Text {
        if editorMode == .reading {
            let minutes = max(1, Int(ceil(Double(editorActions.words) / 220)))
            return Text("\(minutes) min read")
        }
        return Text("Ln \(editorActions.line), Col \(editorActions.column)")
    }
}
