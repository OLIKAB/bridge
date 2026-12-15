import AppKit
import Shared
import SwiftUI

/// Every Claude Code conversation in a repository, open or finished, newest first: a page of the panel
/// (`PanelPage.sessions(path:)`), as the list can be long and is searched. The open row only lists the
/// sessions going on now; this is where an earlier one is found and picked up again (`claude --resume`).
struct SessionHistoryPage: View {
    let repoPath: String
    @ObservedObject private var claude = BackgroundClaude.shared
    /// What was read last time, at once (`SessionHistoryStore`), brought up to date behind it.
    @State private var sessions: [PastSession]?
    /// The time the ages are counted from, set with each read: a clock in every row redrew them all.
    @State private var now = Date.now
    @State private var filter = ""
    @FocusState private var filterFocused: Bool

    init(repoPath: String) {
        self.repoPath = repoPath
        _sessions = State(initialValue: SessionHistoryStore.shared.cached[repoPath])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Search", text: $filter)
                .focused($filterFocused)
                .panelField()
                .padding(12)
            PanelDivider()
            // Lazy, so a month of conversations doesn't build every row while the page slides in.
            MenuPanelList(maxHeight: 420) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    content
                }
                .padding(.vertical, 6)
            }
            PanelDivider()
            Text(verbatim: footer)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusesWhenShown { filterFocused = true }
        .task(id: repoPath) {
            let fresh = await SessionHistoryStore.shared.load(repoPath)
            now = .now
            // Only a real change redraws the list.
            if fresh != sessions { sessions = fresh }
        }
    }

    @ViewBuilder private var content: some View {
        if let sessions {
            let shown = Self.filtered(sessions, by: filter)
            if shown.isEmpty {
                Text(sessions.isEmpty ? "No conversations here yet." : "No conversations match.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            } else {
                let live = Dictionary(claude.sessions(in: repoPath).map { ($0.sessionId, $0) }, uniquingKeysWith: { first, _ in first })
                let sections = SessionHistoryDay.sections(of: shown, now: now)
                ForEach(sections, id: \.day) { section in
                    // A sidebar's section heading, like a group's (`GroupHeader`): room above, no line.
                    Text(verbatim: section.day.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, section.day == sections.first?.day ? 4 : 14)
                        .padding(.bottom, 4)
                    ForEach(section.sessions) { session in
                        PastSessionRow(session: session, live: live[session.sessionId],
                                       place: ClaudeSession.place(of: session.cwd, in: repoPath),
                                       age: ClaudeSession.shortAge(now.timeIntervalSince(session.modified)))
                    }
                }
                .padding(.horizontal, 6)
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }

    /// How long Claude Code keeps them: its `cleanupPeriodDays`, 30 unless the user changed it.
    private var footer: String {
        let days = Self.keptDays
        let count = sessions.map { $0.count == 1 ? "1 conversation" : "\($0.count) conversations" }
        let kept = "Claude Code keeps conversations for \(days) days."
        return count.map { "\($0). \(kept)" } ?? kept
    }

    private static var keptDays: Int {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/settings.json")
        guard let data = FileManager.default.contents(atPath: path),
              let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let days = settings["cleanupPeriodDays"] as? Int, days > 0 else { return 30 }
        return days
    }

    static func filtered(_ sessions: [PastSession], by filter: String) -> [PastSession] {
        let words = filter.lowercased().split(separator: " ")
        guard !words.isEmpty else { return sessions }
        return sessions.filter { session in
            let text = [session.title, session.lastPrompt, session.branch, session.cwd].compactMap { $0 }.joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }
}

/// The headings the list is cut into, by when a conversation was last written to.
enum SessionHistoryDay: Int, Comparable {
    case today, yesterday, thisWeek, earlier

    var title: String {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .thisWeek: "This week"
        case .earlier: "Earlier"
        }
    }

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    static func of(_ date: Date, now: Date, calendar: Calendar = .current) -> Self {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return .yesterday }
        if now.timeIntervalSince(date) < 7 * 86400 { return .thisWeek }
        return .earlier
    }

    /// The sessions (newest first) under their headings, in order, leaving out empty ones.
    static func sections(of sessions: [PastSession], now: Date) -> [(day: Self, sessions: [PastSession])] {
        let grouped = Dictionary(grouping: sessions) { of($0.modified, now: now) }
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }
}

/// One conversation, built like a session's line under a repository: the agent's logo (lit while it's
/// open now), its title and age, and under it where it ran and what was last asked. A click picks it up:
/// one still open goes to where it is, an earlier one resumes in the terminal.
private struct PastSessionRow: View {
    let session: PastSession
    /// The same conversation while it's open now, from `claude agents`.
    let live: ClaudeSession?
    let place: String?
    let age: String
    @State private var hovering = false

    /// The agent's logo in grey as one bitmap for every finished conversation: `SessionAgentMark`, with its
    /// state animation and accessibility, in each of dozens of rows was most of what the page took to build.
    @MainActor private static let restingLogo = CodingAgents.claudeCode.logo.rasterized(15)
    @State private var copied = 0

    private var canResume: Bool { live != nil || session.folderExists }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if let live {
                    SessionAgentMark(session: live, isBusy: false)
                } else {
                    Image(nsImage: Self.restingLogo)
                        .renderingMode(.template)
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: session.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                    ZStack(alignment: .trailing) {
                        Text(verbatim: live == nil ? age : "open")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fadesIn(!hovering || !canResume)
                        if canResume {
                            IconButton(systemName: "apple.terminal", help: actionName, action: open)
                                .controlSize(.small)
                                .fadesIn(hovering)
                        }
                    }
                    .fixedSize()
                }
                .frame(height: 18)
                if let detail {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .font(.callout)
        .opacity(canResume ? 1 : 0.6)
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .panelHighlight(hovering && canResume, .quaternary)
        .onTapGesture { if canResume { open() } }
        .onHover { hovering = $0 }
        .copiedConfirmation(copied)
        .contextMenu {
            if canResume {
                Button(actionName, action: open)
            }
            Button("Copy session ID") {
                Pasteboard.copy(session.sessionId)
                copied += 1
            }
            Button("Show transcript in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.transcript)])
            }
        }
    }

    /// Where it ran (a worktree or subfolder, or a folder no longer there), the branch, and the last prompt.
    private var detail: String? {
        var parts: [String] = []
        if !session.folderExists && live == nil {
            parts.append("\(place ?? "Folder") was removed")
        } else if let place {
            parts.append(place)
        }
        // The usual branch on every line was only noise; another one says something.
        if let branch = session.branch, !["main", "master"].contains(branch), branch != place { parts.append(branch) }
        if let prompt = session.lastPrompt { parts.append("› " + prompt) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var actionName: String {
        if let live {
            if live.kind == .interactive, let host = live.host { return "Show in \(host.name)" }
            return "Open in \(AgentStatus.shared.terminalName)"
        }
        return "Resume in \(AgentStatus.shared.terminalName)"
    }

    private func open() {
        if let live {
            if live.kind == .interactive {
                BackgroundClaude.shared.showHost(of: live)
            } else {
                BackgroundClaude.shared.openInTerminal(live)
            }
            return
        }
        // In the folder it ran in: `--resume` finds a conversation by the folder it's started in.
        DevWorkspace.runInTerminal("claude --resume \(DevWorkspace.quoted(session.sessionId))", in: session.cwd,
                                   kind: "claude-resume-\(session.sessionId.prefix(8))")
    }
}
