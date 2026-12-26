import AppKit
import Shared
import SwiftUI

/// The changed files, with a checkbox per file for staging, and the commit box below.
struct ChangesView: View {
    @ObservedObject var repo: Repository
    @EnvironmentObject private var state: ViewState
    @State private var pendingDiscard: [FileChange] = []
    /// Copies of each file's path, for the "Copied" confirmation on its row.
    @State private var copies: [String: Int] = [:]

    private var files: [FileChange] { repo.status?.files ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            if let operation = repo.operation {
                OperationBanner(repo: repo, operation: operation)
                Divider()
            }

            if files.isEmpty {
                // Left empty: the diff's pane beside it says "No local changes" and offers the editor,
                // and the same words with the same symbol in both panes read as said twice.
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The checkbox for all files and how many are staged (the tab above says how many changed),
                // as tall as History's search line, so the line under it doesn't jump when switching tabs.
                // The checkbox lines up with the rows' checkboxes below it.
                HStack(spacing: 8) {
                    StageCheckbox(staging: overallStaging,
                                  help: overallStaging == .all ? "Unstage all" : "Stage all",
                                  label: "All files staged") {
                        Task { await repo.setStaged(files, overallStaging != .all) }
                    }
                    Text(stagedSummary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, MainLayout.rowContentInset)
                .frame(height: MainLayout.listToolbarHeight)
                Divider()

                List(selection: $state.files) {
                    ForEach(files) { file in
                        FileRow(file: file) {
                            Task {
                                if file.isConflicted {
                                    await repo.markResolved([file])
                                } else {
                                    await repo.setStaged([file], file.staging != .all)
                                }
                            }
                        }
                        .copiedConfirmation(copies[file.id] ?? 0)
                        .panelListRow(isSelected: state.files.contains(file.id))
                        .tag(file.id)
                    }
                }
                .listStyle(.plain)
                .contextMenu(forSelectionType: String.self) { ids in
                    let selected = files.filter { ids.contains($0.id) }
                    if !selected.isEmpty { menu(for: selected) }
                } primaryAction: { ids in
                    // A double-click opens the file in an editor; Rex and Terminal would only open its folder.
                    if let first = ids.first, let editor = Editor.forFiles.first {
                        editor.open(repo.absolutePath(first))
                    }
                }
                // Space stages or unstages the selected files and Delete asks to discard them, as in GitHub Desktop.
                .onKeyPress(.space) {
                    let selected = selectedFiles.filter { !$0.isConflicted }
                    guard !selected.isEmpty else { return .ignored }
                    let anyUnstaged = selected.contains { $0.staging != .all }
                    Task { await repo.setStaged(selected, anyUnstaged) }
                    return .handled
                }
                .onDeleteCommand {
                    pendingDiscard = selectedFiles.filter { !$0.isConflicted }
                }
                // ⌘C copies the selected files' paths, one per line, as Finder and Xcode copy what's selected.
                .onCopyCommand {
                    for file in selectedFiles { copies[file.id, default: 0] += 1 }
                    let paths = selectedFiles.map(\.path)
                    return paths.isEmpty ? [] : [NSItemProvider(object: paths.joined(separator: "\n") as NSString)]
                }
            }

            Divider()
            CommitBox(repo: repo)
        }
        // The first changed file is shown when none is picked (or the picked ones are gone, committed or
        // discarded), so the diff beside the list isn't an empty pane while there are changes to show.
        .onChange(of: files.map(\.id), initial: true) { _, ids in
            let kept = state.files.intersection(ids)
            if kept.isEmpty, let first = ids.first {
                state.files = [first]
            } else if kept != state.files {
                state.files = kept
            }
        }
        .confirmationDialog(
            pendingDiscard.count == 1 ? "Discard changes to \(pendingDiscard[0].fileName)?" : "Discard changes to \(pendingDiscard.count) files?",
            isPresented: Binding(get: { !pendingDiscard.isEmpty }, set: { if !$0 { pendingDiscard = [] } })
        ) {
            Button("Discard changes", role: .destructive) {
                let files = pendingDiscard
                pendingDiscard = []
                Task { await repo.discard(files) }
            }
        } message: {
            Text("The current contents are moved to the Trash, so you can get them back from there.")
        }
    }

    private var selectedFiles: [FileChange] { files.filter { state.files.contains($0.id) } }

    /// "2 of 5 staged". What a commit then takes, all of them when none is staged, the commit button says.
    private var stagedSummary: String {
        "\(files.filter { $0.staging != .none }.count) of \(files.count) staged"
    }

    private var overallStaging: FileChange.Staging {
        let staged = files.map(\.staging)
        if staged.allSatisfy({ $0 == .all }) { return .all }
        if staged.allSatisfy({ $0 == .none }) { return .none }
        return .partial
    }

    @ViewBuilder
    private func menu(for selected: [FileChange]) -> some View {
        // A conflicted file is only ever marked resolved: staging or discarding it would settle the
        // conflict one way without saying which.
        let conflicted = selected.filter(\.isConflicted)
        let settled = selected.filter { !$0.isConflicted }
        if !conflicted.isEmpty {
            Button("Mark as resolved") { Task { await repo.markResolved(conflicted) } }
        }
        if !settled.isEmpty {
            let anyUnstaged = settled.contains { $0.staging != .all }
            // The shortcuts are shown for discovery; they work in the list without the menu (see `body`).
            Button(anyUnstaged ? "Stage" : "Unstage") { Task { await repo.setStaged(settled, anyUnstaged) } }
                .keyboardShortcut(.space, modifiers: [])
            Button(settled.count == 1 ? "Discard changes…" : "Discard \(settled.count) changes…") { pendingDiscard = settled }
                .keyboardShortcut(.delete, modifiers: [])
        }
        // New files that shouldn't be committed (build output, a local .env) are the usual reason to
        // right-click one; GitHub Desktop offers the same two.
        if selected.allSatisfy(\.isUntracked) {
            Divider()
            Button(selected.count == 1 ? "Ignore file" : "Ignore \(selected.count) files") {
                ignore(selected.map { "/" + Self.escapedForGitignore($0.path) })
            }
            if selected.count == 1, let ext = selected.first.map({ ($0.fileName as NSString).pathExtension }), !ext.isEmpty {
                Button("Ignore all .\(ext) files") { ignore(["*." + Self.escapedForGitignore(ext)]) }
            }
        }
        Divider()
        if selected.count == 1, let file = selected.first {
            ForEach(Editor.forFiles) { editor in
                AppMenuButton("Open in \(editor.name)", icon: editor.menuIcon) { editor.open(repo.absolutePath(file.path)) }
            }
            Button("Show in Finder") { repo.reveal(file.path) }
            Button("Copy path") {
                Pasteboard.copy(file.path)
                copies[file.id, default: 0] += 1
            }
            .keyboardShortcut("c", modifiers: .command)
        }
    }

    /// Adds patterns to the repository's .gitignore (creating it), on a line each, then looks again.
    private func ignore(_ patterns: [String]) {
        let url = URL(fileURLWithPath: repo.absolutePath(".gitignore"))
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        text += patterns.joined(separator: "\n") + "\n"
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            repo.error = "Couldn't update .gitignore: \(error.localizedDescription)"
        }
        state.files = []
        repo.refresh()
    }

    /// A leading # or ! and the glob characters mean something in .gitignore; a file named with them is escaped.
    private static func escapedForGitignore(_ path: String) -> String {
        var escaped = ""
        for character in path {
            if "*?[]\\".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        if let first = escaped.first, first == "#" || first == "!" { escaped.insert("\\", at: escaped.startIndex) }
        return escaped
    }
}

private struct OperationBanner: View {
    @ObservedObject var repo: Repository
    let operation: RepoOperation
    @State private var confirmsAbort = false

    var body: some View {
        let conflicts = repo.status?.conflictCount ?? 0
        VStack(alignment: .leading, spacing: 8) {
            Label("\(operation.rawValue) in progress", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            Text(conflicts > 0
                 ? "Resolve \(conflicts == 1 ? "1 conflicted file" : "\(conflicts) conflicted files") in your editor, then tick \(conflicts == 1 ? "it" : "them") as resolved."
                 : "All conflicts are resolved.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Abort \(operation.rawValue.lowercased())…") { confirmsAbort = true }
                Button("Continue") { Task { await repo.continueOperation() } }
                    .disabled(conflicts > 0)
            }
            .controlSize(.small)
            .disabled(repo.activity != nil)
            .confirmationDialog("Abort the \(operation.rawValue.lowercased())?", isPresented: $confirmsAbort) {
                Button("Abort \(operation.rawValue.lowercased())", role: .destructive) { Task { await repo.abortOperation() } }
            } message: {
                Text("The branch goes back to how it was before. Copies of the files you resolved or edited are put in the Trash.")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.quinary)
    }
}

struct StageCheckbox: View {
    let staging: FileChange.Staging
    /// The tooltip for the checkbox over all files, instead of Stage/Unstage.
    var help: String? = nil
    var label = "Staged"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: staging == .all ? "checkmark.square.fill" : staging == .partial ? "minus.square.fill" : "square")
                .font(.system(size: 14))
                .foregroundStyle(staging == .none ? Color.secondary : Color.accentColor)
        }
        .buttonStyle(.plain)
        .panelTooltip(help ?? (staging == .all ? "Unstage (Space)" : "Stage (Space)"))
        // A checkbox to VoiceOver too, with the partly staged state the symbol shows.
        .accessibilityLabel(label)
        .accessibilityValue(staging == .all ? "On" : staging == .partial ? "Partly" : "Off")
    }
}

private struct FileRow: View {
    let file: FileChange
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            StageCheckbox(staging: file.staging, help: file.isConflicted ? "Mark as resolved" : nil,
                          label: file.isConflicted ? "Resolved" : "Staged", action: toggle)
            PathLabel(directory: file.directory, fileName: file.fileName)
            Spacer(minLength: 4)
            KindBadge(kind: file.kind)
        }
        .padding(.vertical, 1)
    }
}

/// "src/components/" dimmed, then "Button.tsx", truncating the folder first.
struct PathLabel: View {
    let directory: String
    let fileName: String

    var body: some View {
        // The folder truncates from the front, but only while there's room for "…/" and a bit of it:
        // squeezed further it showed a clipped first letter before the name, so then it's left out.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                // Roughly the folder's own width when that's less, so a short one ("ui/") leaves no gap.
                let least = min(24, CGFloat(directory.count) * 5)
                folder.frame(minWidth: least, idealWidth: least, alignment: .trailing)
                name
            }
            name
        }
        .font(.callout)
    }

    private var folder: some View {
        Text(verbatim: directory).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
    }

    private var name: some View {
        Text(verbatim: fileName).lineLimit(1).truncationMode(.middle).layoutPriority(1)
    }
}

struct KindBadge: View {
    let kind: FileChange.Kind

    var body: some View {
        let (symbol, color, help): (String, Color, String) = switch kind {
        case .added: ("plus.square.fill", .green, "Added")
        case .untracked: ("plus.square.fill", .green, "New file")
        case .modified: ("pencil.circle.fill", .orange, "Modified")
        case .deleted: ("minus.square.fill", .red, "Deleted")
        case .renamed: ("arrow.right.square.fill", .blue, "Renamed")
        case .copied: ("doc.on.doc.fill", .blue, "Copied")
        case .typeChanged: ("t.square.fill", .purple, "Type changed")
        case .conflicted: ("exclamationmark.triangle.fill", .red, "Conflicted")
        }
        Image(systemName: symbol)
            .foregroundStyle(color)
            .font(.system(size: 12))
            .accessibilityLabel(help)
    }
}

/// The main window's commit box: the panel's quick commit with room for a description. The same draft
/// (`CommitDraft`), so a message started in either is there in the other.
private struct CommitBox: View {
    @ObservedObject var repo: Repository
    @ObservedObject var draft: CommitDraft
    @FocusState private var descriptionFocused: Bool

    init(repo: Repository) {
        self.repo = repo
        draft = repo.draft
    }

    /// " 3 files to main", after Commit or Commit & Push (`CommitLabel`, which alone follows ⌥).
    private var detail: String {
        let status = repo.status
        let staged = status?.stagedCount ?? 0
        let branch = status?.branch ?? "HEAD"
        if staged == 0 {
            let all = status?.files.count ?? 0
            return all == 1 ? " 1 file to \(branch)" : " all \(all) files to \(branch)"
        }
        return staged == 1 ? " 1 file to \(branch)" : " \(staged) files to \(branch)"
    }

    private var canCommit: Bool {
        guard let status = repo.status else { return false }
        if status.files.isEmpty && repo.operation == nil { return false }
        return status.conflictCount == 0 && draft.hasSummary
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField(draft.isWriting ? "" : "Summary", text: $draft.summary)
                // Return goes on to the description, the next thing to write; ⌘↩ commits from either.
                .onSubmit { descriptionFocused = true }
                .claudeWrites(isEmpty: draft.summary.isEmpty, isWriting: draft.isWriting,
                              enabled: repo.status?.files.isEmpty == false, action: draft.write)
                .panelField()
            // A native multi-line field, the same look as the summary above it, growing with the text up
            // to a limit; it replaced a TextEditor with a drawn border and a placeholder laid over it.
            // In a multi-line TextField ⌥↩ makes a new line (Return ends editing).
            TextField("Description", text: $draft.description, axis: .vertical)
                .lineLimit(3...8)
                .focused($descriptionFocused)
                .panelField()

            Button(action: commit) {
                if repo.activity == .committing || repo.activity == .pushing {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else {
                    CommitLabel(canPush: repo.remote != nil, detail: detail).frame(maxWidth: .infinity)
                }
            }
            // The regular size, like the fields above it, so its corners match theirs.
            .prominentButton()
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canCommit || repo.activity != nil)
        }
        .padding(12)
    }

    private func commit() {
        guard canCommit else { return }
        draft.commit(andPush: CommitLabel.pushes(canPush: repo.remote != nil), showsDescription: true)
    }
}

/// The diff of the selected changed file, or a summary when nothing is selected.
struct ChangesDetail: View {
    @ObservedObject var repo: Repository
    @EnvironmentObject private var state: ViewState
    /// The diff and the file it's of. Shown only beside that file: the previous file's diff stood under
    /// the new file's name until git answered.
    @State private var diff: (file: String, diff: FileDiff)?

    private var selected: FileChange? {
        guard state.files.count == 1, let id = state.files.first else { return nil }
        return repo.status?.files.first { $0.id == id }
    }

    var body: some View {
        if let file = selected {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    KindBadge(kind: file.kind)
                    Text(verbatim: file.originalPath.map { "\($0) → \(file.path)" } ?? file.path)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .textSelection(.enabled)
                    Spacer()
                    // A menu, so the panel's icon menu with its chevron (`PanelMenu`).
                    PanelMenu("chevron.left.forwardslash.chevron.right", help: "Open in") {
                        OpenInMenuItems(path: repo.absolutePath(file.path), isFile: true)
                    }
                    IconButton(systemName: "folder", help: "Show in Finder") { repo.reveal(file.path) }
                }
                .padding(.horizontal, MainLayout.paneInset)
                .frame(height: MainLayout.paneHeaderHeight)
                Divider()
                DiffView(diff: diff?.file == file.id ? diff?.diff : nil)
            }
            // Reload when the file is changed on disk, too.
            .task(id: "\(file.id)|\(repo.revision)") {
                let new = await repo.diff(for: file)
                // A slow diff of the previously selected file mustn't replace the one now selected.
                guard !Task.isCancelled, selected?.id == file.id else { return }
                diff = (file.id, new)
            }
        } else {
            NoSelection(repo: repo, count: state.files.count)
        }
    }
}

private struct NoSelection: View {
    @ObservedObject var repo: Repository
    let count: Int

    var body: some View {
        if count > 1 {
            Placeholder(title: "\(count) files selected", detail: "Press Space to stage or unstage them, Delete to discard them, or right-click for more.", systemImage: "doc.on.doc") { EmptyView() }
        } else if repo.hasChanges {
            Placeholder(title: "Select a file", systemImage: "doc.text.magnifyingglass") { EmptyView() }
        } else {
            // Publish, push and pull request are in the top bar already, so only the editor is offered here.
            Placeholder(title: "No local changes", systemImage: "checkmark.circle") {
                // One button for the first editor and a menu for the rest, rather than a button per app.
                if let first = Editor.installed.first(where: { $0.name != "Finder" }) {
                    Menu("Open in \(first.name)") {
                        OpenInMenuItems(path: repo.path)
                    } primaryAction: {
                        first.open(repo.path)
                    }
                    .fixedSize()
                }
            }
        }
    }
}
