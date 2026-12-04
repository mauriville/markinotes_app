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
    @State private var vault = Vault()
    @State private var showTerminal = false
    @AppStorage("editorMode") private var editorMode = EditorMode.livePreview
    @AppStorage("lastEditingMode") private var lastEditingMode = EditorMode.livePreview
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("MarkiNotes", id: "main") {
            Workspace(vault: vault, showTerminal: $showTerminal, editorMode: $editorMode)
                .frame(minWidth: 740, minHeight: 460)
                .onAppear { appDelegate.vault = vault }
                .onChange(of: editorMode) { _, mode in
                    if mode != .reading { lastEditingMode = mode }
                }
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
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
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var vault: Vault?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        vault?.flush() == false ? .terminateCancel : .terminateNow
    }
}

struct Workspace: View {
    @Bindable var vault: Vault
    @Binding var showTerminal: Bool
    @Binding var editorMode: EditorMode
    @FocusState private var searchFocused: Bool
    @State private var editorActions = EditorActions()
    private let refreshTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if let root = vault.root {
                NavigationSplitView {
                    sidebar(root)
                } content: {
                    noteList
                } detail: {
                    detail(root)
                }
                .vaultWindowTitle(root.lastPathComponent)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        EditorToolbar(actions: editorActions)
                            .disabled(vault.selected == nil || editorMode == .reading)
                    }
                    ToolbarItem {
                        if let note = vault.selected {
                            Menu { noteActions(note) } label: {
                                Label("Note Actions", systemImage: "ellipsis.circle")
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "note.text").font(.system(size: 42, weight: .light))
                        .foregroundStyle(Color.accentColor)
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
            if root == nil { showTerminal = false }
        }
        .onReceive(refreshTimer) { _ in if vault.needsPolling { vault.refresh() } }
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
                    Label("All Notes", systemImage: "tray.full").tag(root)
                    ForEach(vault.folders, id: \.self) { folder in
                        let path = vault.relative(folder)
                        Label(folder.lastPathComponent, systemImage: "folder")
                            .padding(.leading, CGFloat(path.split(separator: "/").count - 1) * 13)
                            .help(path)
                            .tag(folder)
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
        .navigationSplitViewColumnWidth(min: 155, ideal: 195)
    }

    private var noteList: some View {
        GeometryReader { geometry in
            let topInset = geometry.safeAreaInsets.top
            // When the sidebar is hidden, leave the title bar to the window controls.
            let canUseTitleBar = topInset > 0 && geometry.frame(in: .global).minX >= 90
            VStack(spacing: 0) {
                noteListHeader
                    .padding(.horizontal, 12)
                    .frame(height: canUseTitleBar ? max(46, topInset) : 60)
                notesRows
            }
            .ignoresSafeArea(.container, edges: canUseTitleBar ? .top : [])
        }
        .background {
            Button("Search Notes") { searchFocused = true }
                .keyboardShortcut("f", modifiers: [.command, .shift]).hidden()
        }
        .navigationSplitViewColumnWidth(min: 185, ideal: 260)
    }

    @ViewBuilder
    private var noteListHeader: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 8) {
                    noteSearch.glassEffect(.regular, in: .capsule)
                    newNoteButton.buttonStyle(.glass)
                }
            }
        } else {
            HStack(spacing: 8) {
                noteSearch.background(.quaternary, in: Capsule())
                newNoteButton.buttonStyle(.bordered)
            }
        }
    }

    private var notesRows: some View {
        List(selection: Binding(get: { vault.selected }, set: vault.select)) {
            ForEach(vault.visibleNotes) { note in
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
                    .contextMenu { noteActions(note.url) }
            }
        }
        .overlay {
            if vault.visibleNotes.isEmpty {
                Text(vault.query.isEmpty ? "No notes here yet" : "No matching notes")
                    .foregroundStyle(.secondary).allowsHitTesting(false)
            }
        }
    }

    private var noteSearch: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search notes", text: $vault.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if !vault.query.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { vault.query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
    }

    private var newNoteButton: some View {
        Button(action: vault.newNote) {
            Label("New Note", systemImage: "square.and.pencil")
                .labelStyle(.iconOnly)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 22, height: 24)
        }
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .fixedSize()
        .help("New Note (⌘N)")
    }

    @ViewBuilder
    private func noteActions(_ url: URL) -> some View {
        Button("Rename…") { vault.rename(url) }
        Button(vault.isPinned(url) ? "Unpin" : "Pin") { vault.togglePin(url) }
        Menu("Move to Folder") {
            if let root = vault.root {
                Button("Vault Root") { vault.move(url, into: root) }
            }
            ForEach(vault.folders, id: \.self) { folder in
                Button(vault.relative(folder)) { vault.move(url, into: folder) }
            }
        }
        Divider()
        Button("Move to Trash", role: .destructive) { vault.trash(url) }
    }

    private func detail(_ root: URL) -> some View {
        let folder = vault.selected?.deletingLastPathComponent() ?? vault.folder ?? root
        return VSplitView {
            Group {
                if vault.selected != nil {
                    MarkdownEditor(vault: vault, token: vault.editorToken, mode: editorMode, actions: editorActions)
                } else {
                    ContentUnavailableView("No Note Selected", systemImage: "note.text",
                                           description: Text("Choose a note or press ⌘N to start one."))
                }
            }.frame(minHeight: 190, maxHeight: .infinity)
            if showTerminal {
                VStack(alignment: .leading, spacing: 0) {
                    Label("Terminal", systemImage: "terminal")
                        .font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 7)
                    VaultTerminal(folder: folder).id(root)
                }.frame(minHeight: 105, idealHeight: 215)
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
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([note]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(note.path, forType: .string)
            }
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

private extension View {
    @ViewBuilder
    func vaultWindowTitle(_ title: String) -> some View {
        if #available(macOS 15.0, *) {
            navigationTitle(title)
                .toolbar(removing: .title)
        } else {
            navigationTitle("")
        }
    }
}
