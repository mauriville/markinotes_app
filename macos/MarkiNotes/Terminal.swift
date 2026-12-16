import SwiftUI
import SwiftTerm

@MainActor @Observable
final class TerminalSession {
    private(set) var terminal: LocalProcessTerminalView?
    private var root: URL?
    private var openedFromMenu = false

    func show(root: URL, folder: URL?) {
        guard self.root != root || terminal?.process.running != true else { return }
        start(root: root, folder: folder, openedFromMenu: self.root == root && openedFromMenu)
    }

    func restart(root: URL, folder: URL) {
        start(root: root, folder: folder, openedFromMenu: true)
    }

    func hide() {
        if openedFromMenu { stop() }
    }

    func stop() {
        terminal?.terminate()
        terminal = nil
        root = nil
        openedFromMenu = false
    }

    private func start(root: URL, folder: URL?, openedFromMenu: Bool) {
        stop()
        var directory = root
        var isDirectory: ObjCBool = false
        if let folder, VaultLinks.contains(folder, in: root),
           FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue {
            directory = folder
        }
        let view = LocalProcessTerminalView(frame: .zero)
        view.startProcess(executable: "/bin/zsh", args: ["-l"], currentDirectory: directory.path)
        self.root = root
        self.openedFromMenu = openedFromMenu
        terminal = view
    }
}

struct VaultTerminal: NSViewRepresentable {
    let terminal: LocalProcessTerminalView
    let colorTheme: ColorTheme
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> Container { Container() }

    func updateNSView(_ container: Container, context: Context) {
        let accent = colorTheme.accent(dark: colorScheme == .dark)
        let selection = accent.withAlphaComponent(0.32)
        if terminal.caretColor != accent { terminal.caretColor = accent }
        if terminal.selectedTextBackgroundColor != selection { terminal.selectedTextBackgroundColor = selection }
        let text = colorScheme == .dark ? NSColor.white : NSColor.black
        if terminal.selectedTextForegroundColor != text { terminal.selectedTextForegroundColor = text }
        guard terminal.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        terminal.frame = container.bounds
        terminal.autoresizingMask = [.width, .height]
        container.addSubview(terminal)
        container.focusTerminal()
    }

    final class Container: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusTerminal()
        }

        func focusTerminal() {
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let terminal = self.subviews.first, !self.isHiddenOrHasHiddenAncestor else { return }
                self.window?.makeFirstResponder(terminal)
            }
        }
    }
}
