import Shared
import SwiftUI

/// A repository's commit message while it's being written, shared by the panel's quick commit and the
/// main window's commit box, so a message started in one is there in the other. Each kept a draft of
/// its own before, and a message written (or generated) in the panel was missing in the window.
///
/// An object of its own rather than published properties of `Repository`: the store forwards every
/// repository's changes (for sorting and the menu bar badge), so a draft there would have redrawn the
/// whole list on every key. Only the views showing the draft observe this.
///
/// Claude's message is written in here too, not in the view that asked for it, so it lands even when
/// that view is folded away or rebuilt meanwhile (opening another row rebuilt the one that asked).
@MainActor
final class CommitDraft: ObservableObject {
    @Published var summary = ""
    @Published var description = ""
    /// While Claude writes the message.
    @Published private(set) var isWriting = false
    /// Claude's last message: ⌘Z in the emptied field brings it back, and the panel, which has no
    /// description field, only sends its description along while the summary is left as Claude wrote it.
    private(set) var suggestion: (summary: String, description: String)?
    private weak var repo: Repository?

    init(repo: Repository) {
        self.repo = repo
    }

    /// Has Claude write the message, unless something is typed meanwhile. The shimmer's light finishes
    /// its pass first, and the message is written in on the beat after it, a few words at a time, so
    /// the rhythm carries on into the text instead of being cut off.
    func write() {
        guard !isWriting, let repo else { return }
        isWriting = true
        Task {
            if let message = await repo.suggestCommitMessage(), summary.isEmpty {
                suggestion = message
                try? await Task.sleep(for: .seconds(ShimmerText.untilPassEnds()))
                isWriting = false
                // Someone who started typing meanwhile keeps their own message.
                guard summary.isEmpty else { return }
                description = ""
                await PanelMotion.typeOut(message.summary, current: { summary }, set: { summary = $0 })
                await PanelMotion.typeOut(message.description, current: { description }, set: { description = $0 })
            }
            isWriting = false
        }
    }

    /// Whether ⌘Z in the emptied field would bring Claude's message back. The field's own undo doesn't
    /// know about text set from code, so clearing Claude's message lost it for good.
    var canRestore: Bool { summary.isEmpty && !isWriting && suggestion != nil }

    func restore() {
        guard let suggestion else { return }
        Task {
            await PanelMotion.typeOut(suggestion.summary, current: { summary }, set: { summary = $0 })
            if description.isEmpty { description = suggestion.description }
        }
    }

    var hasSummary: Bool { !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Commits the message and, with `andPush`, pushes. `showsDescription` is false in the panel, which
    /// has no field for it: Claude's description then goes along only while its summary is left as it
    /// was, since an edited summary may no longer be what it describes. One typed in the window goes along.
    func commit(andPush: Bool, showsDescription: Bool) {
        guard let repo else { return }
        let summary = self.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { return }
        var description = self.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !showsDescription, let suggestion, self.description == suggestion.description, summary != suggestion.summary {
            description = ""
        }
        Task {
            guard await repo.commit(summary: summary, description: description) else { return }
            self.summary = ""
            self.description = ""
            suggestion = nil
            if andPush { await repo.push() }
        }
    }
}

/// "Commit & Push", crossfading to "Commit" while ⌥ is held, with an optional `detail` after it
/// ("3 files to main"). Both are laid out, so the button keeps the wider one's width and nothing beside
/// it moves; only the words fade. Only this observes ⌥, so the row or box around it isn't redrawn on
/// every modifier key.
struct CommitLabel: View {
    let canPush: Bool
    var detail = ""
    @ObservedObject private var keys = ModifierKeys.shared

    var body: some View {
        let pushes = canPush && !keys.option
        if !canPush {
            Text(verbatim: "Commit" + detail)
        } else {
            ZStack {
                Text(verbatim: "Commit & Push" + detail).opacity(pushes ? 1 : 0)
                Text(verbatim: "Commit" + detail).opacity(pushes ? 0 : 1)
            }
            .animation(.easeInOut(duration: 0.18), value: pushes)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pushes ? "Commit & Push" + detail : "Commit" + detail)
        }
    }

    /// Commit & Push unless ⌥ is held or there's nowhere to push. Read when committing.
    static func pushes(canPush: Bool) -> Bool { canPush && !ModifierKeys.shared.option }
}

/// The next step to bring a repository in step with its remote, worked out once for the panel's row
/// (which shows each as a button) and the main window's sync button (which shows the first, or Fetch).
@MainActor
enum SyncStep: Equatable {
    case pull, push, publishBranch, publishRepository

    /// Pull before Push, as a branch behind has to take the remote's commits first. Without an upstream
    /// there's nothing to pull, so a branch to publish never comes with a pull.
    static func steps(for repo: Repository) -> [SyncStep] {
        guard let status = repo.status else { return [] }
        var steps: [SyncStep] = status.behind > 0 ? [.pull] : []
        if repo.remote == nil {
            steps.append(.publishRepository)
        } else if repo.canPublish {
            steps.append(.publishBranch)
        } else if status.ahead > 0 {
            steps.append(.push)
        }
        return steps
    }

    /// Runs the step, except publishing a repository, which needs its form first.
    func perform(on repo: Repository) {
        switch self {
        case .pull: Task { await repo.pull() }
        case .push, .publishBranch: Task { await repo.push() }
        case .publishRepository: break
        }
    }
}

extension Repository {
    var syncSteps: [SyncStep] { SyncStep.steps(for: self) }
}
