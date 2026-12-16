import SwiftUI
import AppKit

struct WorkspaceSplitView: NSViewControllerRepresentable {
    let vault: Vault
    let sidebar: AnyView
    let notes: AnyView
    let editor: AnyView
    let formatting: AnyView
    let noteActions: AnyView

    func makeNSViewController(context: Context) -> Controller {
        Controller(workspace: self)
    }

    func updateNSViewController(_ controller: Controller, context: Context) {
        controller.update(self)
    }

    static func dismantleNSViewController(_ controller: Controller, coordinator: ()) {
        controller.detachToolbar()
    }

    final class Controller: NSSplitViewController, NSToolbarDelegate, NSSearchFieldDelegate {
        static let searchID = NSToolbarItem.Identifier("MarkiNotes.search")
        private static let composeID = NSToolbarItem.Identifier("MarkiNotes.compose")
        private static let sidebarDividerID = NSToolbarItem.Identifier("MarkiNotes.sidebarDivider")
        private static let notesDividerID = NSToolbarItem.Identifier("MarkiNotes.notesDivider")
        private static let formattingID = NSToolbarItem.Identifier("MarkiNotes.formatting")
        private static let actionsID = NSToolbarItem.Identifier("MarkiNotes.noteActions")

        private var vault: Vault
        private let sidebarHost: NSHostingController<AnyView>
        private let notesHost: NSHostingController<AnyView>
        private let editorHost: NSHostingController<AnyView>
        private let formattingHost: NSHostingView<AnyView>
        private let actionsHost: NSHostingView<AnyView>
        private let toolbar = NSToolbar(identifier: "MarkiNotes.workspace")
        private weak var installedWindow: NSWindow?
        private var previousToolbar: NSToolbar?
        private var previousToolbarStyle: NSWindow.ToolbarStyle?
        private var previousTitle: String?
        private var previousTitleVisibility: NSWindow.TitleVisibility?
        private var hadFullSizeContentView = false
        private weak var searchField: NSSearchField?
        private static let columnsAutosaveName = "MarkiNotes.workspaceColumns.v2"
        private var needsInitialColumnWidths = false

        init(workspace: WorkspaceSplitView) {
            vault = workspace.vault
            sidebarHost = NSHostingController(rootView: workspace.sidebar)
            notesHost = NSHostingController(rootView: workspace.notes)
            editorHost = NSHostingController(rootView: workspace.editor)
            formattingHost = NSHostingView(rootView: workspace.formatting)
            actionsHost = NSHostingView(rootView: workspace.noteActions)
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            splitView.isVertical = true
            needsInitialColumnWidths = UserDefaults.standard.object(
                forKey: "NSSplitView Subview Frames \(Self.columnsAutosaveName)"
            ) == nil

            let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHost)
            sidebarItem.minimumThickness = 200
            sidebarItem.preferredThicknessFraction = 0.21
            let notesItem = NSSplitViewItem(contentListWithViewController: notesHost)
            notesItem.minimumThickness = 260
            notesItem.preferredThicknessFraction = 0.29
            let editorItem = NSSplitViewItem(viewController: editorHost)
            editorItem.minimumThickness = 310
            addSplitViewItem(sidebarItem)
            addSplitViewItem(notesItem)
            addSplitViewItem(editorItem)
            splitView.autosaveName = Self.columnsAutosaveName
        }

        override func viewDidLayout() {
            super.viewDidLayout()
            guard needsInitialColumnWidths, splitView.bounds.width >= 820 else { return }
            needsInitialColumnWidths = false
            let extraWidth = splitView.bounds.width - 820
            let sidebarWidth = min(230, 200 + extraWidth * 0.21)
            let notesWidth = min(320, 260 + extraWidth * 0.29)
            splitView.setPosition(sidebarWidth, ofDividerAt: 0)
            splitView.setPosition(sidebarWidth + splitView.dividerThickness + notesWidth, ofDividerAt: 1)
        }

        override func viewDidAppear() {
            super.viewDidAppear()
            // Let the hosting window finish its own toolbar layout before replacing it.
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.installToolbar()
            }
        }

        private func installToolbar() {
            guard let window = view.window, installedWindow !== window else { return }
            detachToolbar()
            installedWindow = window
            previousToolbar = window.toolbar
            previousToolbarStyle = window.toolbarStyle
            previousTitle = window.title
            previousTitleVisibility = window.titleVisibility
            hadFullSizeContentView = window.styleMask.contains(.fullSizeContentView)
            // The hosted AppKit panes need their frames below the window toolbar.
            window.styleMask.remove(.fullSizeContentView)
            toolbar.displayMode = .iconOnly
            toolbar.delegate = self
            window.toolbarStyle = .unified
            window.title = vault.root?.lastPathComponent ?? "MarkiNotes"
            window.titleVisibility = .hidden
            window.toolbar = toolbar
        }

        func detachToolbar() {
            if let window = installedWindow, window.toolbar === toolbar {
                window.toolbar = previousToolbar
                if let previousToolbarStyle { window.toolbarStyle = previousToolbarStyle }
                if let previousTitle { window.title = previousTitle }
                if let previousTitleVisibility { window.titleVisibility = previousTitleVisibility }
                if hadFullSizeContentView { window.styleMask.insert(.fullSizeContentView) }
            }
            installedWindow = nil
            previousToolbar = nil
            previousToolbarStyle = nil
            previousTitle = nil
            previousTitleVisibility = nil
            hadFullSizeContentView = false
        }

        func update(_ workspace: WorkspaceSplitView) {
            vault = workspace.vault
            installedWindow?.title = vault.root?.lastPathComponent ?? "MarkiNotes"
            sidebarHost.rootView = workspace.sidebar
            notesHost.rootView = workspace.notes
            editorHost.rootView = workspace.editor
            formattingHost.rootView = workspace.formatting
            actionsHost.rootView = workspace.noteActions
            if let searchField, searchField.stringValue != vault.query {
                searchField.stringValue = vault.query
            }
        }

        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [.flexibleSpace, .toggleSidebar, Self.sidebarDividerID, Self.searchID, .space, Self.composeID,
             Self.notesDividerID, .flexibleSpace, Self.formattingID, .flexibleSpace, Self.actionsID]
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            toolbarDefaultItemIdentifiers(toolbar)
        }

        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            switch identifier {
            case Self.sidebarDividerID:
                return NSTrackingSeparatorToolbarItem(identifier: identifier, splitView: splitView, dividerIndex: 0)
            case Self.notesDividerID:
                return NSTrackingSeparatorToolbarItem(identifier: identifier, splitView: splitView, dividerIndex: 1)
            case Self.searchID:
                let field = NSSearchField(string: vault.query)
                field.setAccessibilityIdentifier("vault-search")
                field.placeholderString = "Search notes"
                field.delegate = self
                field.target = self
                field.action = #selector(searchChanged(_:))
                field.setAccessibilityLabel("Search Notes")
                let item = NSSearchToolbarItem(itemIdentifier: identifier)
                item.label = "Search Notes"
                item.searchField = field
                item.preferredWidthForSearchField = 190
                item.resignsFirstResponderWithCancel = false
                item.visibilityPriority = .high
                searchField = field
                return item
            case Self.composeID:
                let item = NSToolbarItem(itemIdentifier: identifier)
                item.label = "New Note"
                item.toolTip = "New Note (⌘N)"
                item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "New Note")
                item.target = self
                item.action = #selector(newNote)
                item.isBordered = true
                item.visibilityPriority = .high
                return item
            case Self.formattingID, Self.actionsID:
                let item = NSToolbarItem(itemIdentifier: identifier)
                item.label = identifier == Self.formattingID ? "Formatting" : "Note Actions"
                item.view = identifier == Self.formattingID ? formattingHost : actionsHost
                item.isBordered = true
                return item
            default:
                return nil
            }
        }

        @objc private func newNote() { vault.newNote() }

        @objc private func searchChanged(_ field: NSSearchField) { vault.query = field.stringValue }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { searchChanged(field) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)), !vault.query.isEmpty,
                  let searchField else { return false }
            textView.string = ""
            searchField.stringValue = ""
            vault.query = ""
            return true
        }
    }
}
