import SwiftUI

struct EditorToolbar: View {
    let actions: EditorActions
    let accent: Color
    @State private var showFormatting = false

    var body: some View {
        HStack(spacing: 3) {
            Button { showFormatting.toggle() } label: {
                Text("Aa").font(.system(size: 15, weight: .medium)).frame(width: 29, height: 25)
            }
            .accessibilityLabel("Text Formatting")
            .help("Text Formatting")
            .popover(isPresented: $showFormatting, arrowEdge: .bottom) { formatting }

            tool("Checklist", icon: "checklist", action: "checklist")
            if actions.inTable {
                Menu {
                    Button("Add Row") { actions.perform("add-row") }
                    Button("Add Column") { actions.perform("add-column") }
                    Divider()
                    Button("Delete Row") { actions.perform("delete-row") }
                        .disabled(!actions.canDeleteRow)
                    Button("Delete Column") { actions.perform("delete-column") }
                        .disabled(!actions.canDeleteColumn)
                } label: {
                    Image(systemName: "tablecells").frame(width: 26, height: 25)
                }
                .menuIndicator(.hidden)
                .accessibilityLabel("Table Actions")
                .help("Table Actions")
            } else {
                tool("Insert Table", icon: "tablecells", action: "table")
            }
            Menu {
                ForEach(["Flowchart", "Sequence", "Mind Map", "Gantt", "Class"], id: \.self) { diagram in
                    Button(diagram) { actions.perform("diagram:\(diagram)") }
                }
            } label: {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .frame(width: 26, height: 25)
            }
            .menuIndicator(.hidden)
            .accessibilityLabel("Insert Mermaid Diagram")
            .help("Insert Mermaid Diagram")
            tool("Attach File…", icon: "paperclip", action: "attach")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 5)
    }

    private var formatting: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                inline("Bold", icon: "bold", action: "bold")
                inline("Italic", icon: "italic", action: "italic")
                inline("Underline", icon: "underline", action: "underline")
                inline("Strikethrough", icon: "strikethrough", action: "strike")
                Divider().frame(height: 22)
                inline("Highlight", icon: "highlighter", action: "highlight")
            }
            Divider()
            paragraph("Title", action: "title", font: .title2.bold())
            paragraph("Heading", action: "heading", font: .title3.bold())
            paragraph("Subheading", action: "subheading", font: .headline)
            paragraph("Body", action: "body")
            paragraph("Monostyled", action: "mono", font: .system(.body, design: .monospaced))
            paragraph("–  Bulleted List", action: "bullet")
            paragraph("1.  Numbered List", action: "numbered")
            Divider()
            paragraph("│ Block Quote", action: "quote")
        }
        .padding(12)
        .frame(width: 253)
    }

    private func tool(_ label: String, icon: String, action: String) -> some View {
        Button { actions.perform(action) } label: {
            Image(systemName: icon).frame(width: 26, height: 25)
        }
        .accessibilityLabel(label)
        .help(label)
    }

    private func inline(_ label: String, icon: String, action: String) -> some View {
        tool(label, icon: icon, action: action)
            .foregroundStyle(actions.active.contains(action) ? accent : Color.primary)
            .accessibilityAddTraits(actions.active.contains(action) ? .isSelected : [])
    }

    private func paragraph(_ label: String, action: String, font: Font = .body) -> some View {
        Button {
            actions.perform(action)
            showFormatting = false
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .opacity(actions.paragraph == action ? 1 : 0)
                    .accessibilityHidden(true)
                Text(label).font(font)
                Spacer()
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(actions.paragraph == action ? .isSelected : [])
    }
}
