import AppKit
import SwiftUI

public extension View {
    /// A row of a `List` in a window, highlighted as the panel's rows are: inset from the list's edge and
    /// rounded (`panelHighlight`), tinted in the accent color while selected, as the panel's row picked
    /// with the arrow keys, and faint under the pointer. The list's own selection (a full-width blue bar
    /// in a plain list, a grey one in a sidebar) is turned off, so the window's lists look like the
    /// panel's while keeping what `List` does: the arrow keys, ⌘- and ⇧-clicks, menus for the selection.
    func panelListRow(isSelected: Bool) -> some View {
        modifier(PanelListRow(isSelected: isSelected))
    }
}

private struct PanelListRow: ViewModifier {
    let isSelected: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            // The row's text keeps its colors: with the system's selection gone, the white text it
            // uses on its blue bar would stand on the pale tint.
            .environment(\.backgroundProminence, .standard)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panelHighlight(isSelected || hovering,
                            isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(.quinary))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .background(SystemSelectionHider())
            .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
            .listRowSeparator(.hidden)
    }
}

/// Turns off the selection the list's table draws, from inside one of its rows, the only place that
/// reaches the table: SwiftUI has no setting for it.
private struct SystemSelectionHider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view = superview
            while let current = view {
                if let table = current as? NSTableView {
                    if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                    return
                }
                view = current.superview
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
