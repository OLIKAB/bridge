import SwiftUI

/// A scratch pad per repository, shown as a pane beside changes and history.
struct NotesView: View {
    @ObservedObject var repo: Repository

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Empty, but as tall as the other panes' top lines (`MainLayout.paneHeaderHeight`), so the line
            // under it continues the one under the file's name beside it. A "Notes" heading only said what
            // the button that opened the pane and the placeholder already say.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: MainLayout.paneHeaderHeight)
            Divider()
            TextEditor(text: $repo.notes)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .overlay(alignment: .topLeading) {
                    // TextEditor has no placeholder of its own.
                    if repo.notes.isEmpty {
                        Text("To-dos, ideas, how to run it…")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}
