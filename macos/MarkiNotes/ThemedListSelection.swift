import SwiftUI

/// Replaces the selection fill while leaving the native table in charge of interaction.
struct ThemedListSelection: NSViewRepresentable {
    let theme: ColorTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var activeState

    func makeNSView(context: Context) -> Highlight { Highlight() }

    func updateNSView(_ view: Highlight, context: Context) {
        view.fill = theme.accent(dark: colorScheme == .dark)
            .withAlphaComponent(activeState == .key ? 0.30 : 0.18)
        view.updateSelectionStyle()
    }

    final class Highlight: NSView {
        var fill = NSColor.clear

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateSelectionStyle()
        }

        func updateSelectionStyle() {
            suppressNativeHighlight()
            // SwiftUI can apply its selection style at the end of the update.
            DispatchQueue.main.async { [weak self] in self?.suppressNativeHighlight() }
        }

        private func suppressNativeHighlight() {
            guard window != nil, let table = ancestor(ofType: NSTableView.self) else { return }
            if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
            if let row = ancestor(ofType: NSTableRowView.self), row.selectionHighlightStyle != .none {
                row.selectionHighlightStyle = .none
                row.needsDisplay = true
            }
            needsDisplay = true
        }

        private func ancestor<T: NSView>(ofType type: T.Type) -> T? {
            var ancestor = superview
            while let view = ancestor {
                if let matching = view as? T { return matching }
                ancestor = view.superview
            }
            return nil
        }

        override func draw(_ dirtyRect: NSRect) {
            // Keep the system selection if SwiftUI uses a different list implementation.
            guard let table = ancestor(ofType: NSTableView.self), table.selectionHighlightStyle == .none else { return }
            fill.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: 7, yRadius: 7).fill()
        }
    }
}
