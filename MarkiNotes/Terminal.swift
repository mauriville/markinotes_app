import SwiftUI
import SwiftTerm

struct VaultTerminal: NSViewRepresentable {
    let folder: URL

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let terminal = LocalProcessTerminalView(frame: .zero)
        terminal.startProcess(executable: "/bin/zsh", args: ["-l"],
                              currentDirectory: folder.path)
        return terminal
    }

    func updateNSView(_ terminal: LocalProcessTerminalView, context: Context) {}

    static func dismantleNSView(_ terminal: LocalProcessTerminalView, coordinator: ()) {
        terminal.terminate()
    }
}
