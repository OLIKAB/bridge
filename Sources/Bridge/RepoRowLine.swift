import AppKit
import Shared
import SwiftUI

/// The small forms a repository's row opens, one at a time: in the panel's list, the main window's
/// sidebar and its top bar alike. Bigger forms are pages (`PanelPage`, `openPage`).
enum RepoPopover: Hashable {
    case notes, skills, background, publish, newGroup
}

extension View {
    /// Shows `popover`'s form for `repo`, anchored to this view (a row's whole top line, never a button
    /// that only shows under the pointer: it fades once the pointer moves into the popover, and the
    /// popover's field then draws black). One popover for all of them: two on one view don't both
    /// open reliably. `prompt` is read when the background form opens, so the row doesn't observe it.
    func repoPopovers(_ popover: Binding<RepoPopover?>, repo: Repository, prompt: @escaping () -> String? = { nil },
                      arrowEdge: Edge = .bottom) -> some View {
        modifier(RepoPopovers(popover: popover, repo: repo, prompt: prompt, arrowEdge: arrowEdge))
    }
}

private struct RepoPopovers: ViewModifier {
    @Binding var popover: RepoPopover?
    let repo: Repository
    let prompt: () -> String?
    let arrowEdge: Edge
    /// The one last shown, so its form stays in the popover while it closes.
    @State private var shown: RepoPopover = .notes

    func body(content: Content) -> some View {
        content
            .onChange(of: popover) { _, new in if let new { shown = new } }
            .panelPopover(isPresented: Binding(get: { popover != nil }, set: { if !$0 { popover = nil } }), arrowEdge: arrowEdge) {
                form(popover ?? shown)
            }
    }

    @ViewBuilder private func form(_ kind: RepoPopover) -> some View {
        let dismiss = { popover = nil }
        switch kind {
        case .notes: NotesView(repo: repo).frame(width: 340, height: 280)
        case .skills: SkillPicker(repo: repo, dismiss: dismiss)
        case .background: BackgroundClaudeForm(repo: repo, prompt: prompt(), dismiss: dismiss)
        case .publish: PublishRepositoryForm(repo: repo, dismiss: dismiss)
        case .newGroup:
            GroupNameForm(title: "New group with \(repo.displayName)", action: "Create") { name in
                RepoGroups.shared.setGroup(name, ofRepo: repo.path)
                dismiss()
            }
        }
    }
}

extension RepoRowOptions {
    /// The options as the store's settings and the agent have them. `withPrompt` where the panel's prompt
    /// field is in view, so the agent button runs what's typed there.
    @MainActor init(store: RepoStore, agent: AgentStatus, withPrompt: Bool) {
        self.init(
            showSkills: store.showSkills,
            hasPrompt: withPrompt && store.pendingClaudePrompt != nil && agent.info.can(.initialPrompt),
            withChrome: store.agentWithBrowser && agent.info.can(.browser),
            agent: agent.info,
            terminalName: agent.agentPlaceName
        )
    }
}

/// A repository's line, the same in the panel's list and the main window's sidebar: the star, color,
/// logo, name and branch, then what's particular to it (changes, commits to pull or push, a running
/// app, a Claude session) while resting, and the buttons in that place under the pointer. Repositories
/// with nothing going on are dimmed, so the ones being worked on stand out.
struct RepoRowLine: View {
    @ObservedObject var repo: Repository
    /// Observed for the running app's dot and port, and to tell whether the repository is quiet.
    @ObservedObject var server: DevServer
    /// Not observed (see `RepoRowOptions`); only read in actions, when they run.
    let store: RepoStore
    let options: RepoRowOptions
    let sessions: [ClaudeSession]
    let isStartingSession: Bool
    /// Hovered, open or with a popover open: the buttons show in place of the badges.
    let isActive: Bool
    /// Selected in the window's sidebar: not dimmed, but still resting.
    var isSelected = false
    /// The pointer is at the row's leading edge, where the star slides in (see `LeadingStar`).
    let atLeadingEdge: Bool
    @Binding var popover: RepoPopover?
    /// Whether the panel's row is open; nil where a row doesn't open (the window's sidebar), which then
    /// has no disclosure chevron or button for the window it's already in.
    var isExpanded: Bool? = nil
    /// The prompt typed in the panel, read when the agent button is clicked.
    var prompt: () -> String? = { nil }
    /// The buttons lie over the name's end when they show, rather than keeping their room beside it
    /// all the time. For the window's narrow sidebar, where that room cut every name to a few letters.
    var buttonsCoverName = false
    @State private var buttonsWidth: CGFloat = 0
    @State private var badgesWidth: CGFloat = 0

    private var showsActions: Bool { isActive || repo.isMissing }

    init(repo: Repository, store: RepoStore, options: RepoRowOptions, sessions: [ClaudeSession], isStartingSession: Bool,
         isActive: Bool, isSelected: Bool = false, atLeadingEdge: Bool, popover: Binding<RepoPopover?>, isExpanded: Bool? = nil,
         buttonsCoverName: Bool = false, prompt: @escaping () -> String? = { nil }) {
        self.buttonsCoverName = buttonsCoverName
        self.repo = repo
        server = repo.server
        self.store = store
        self.options = options
        self.sessions = sessions
        self.isStartingSession = isStartingSession
        self.isActive = isActive
        self.isSelected = isSelected
        self.atLeadingEdge = atLeadingEdge
        _popover = popover
        self.isExpanded = isExpanded
        self.prompt = prompt
    }

    /// Nothing going on: no changes or commits to move, no app running, no Claude session, nothing wrong.
    /// A new repository isn't dimmed either, or the row just added would be the hardest one to find.
    private var isQuiet: Bool {
        !isActive && !isSelected && !repo.isNew && !repo.isMissing && repo.error == nil && !repo.needsAgentLogin && repo.activity == nil
            && !repo.hasLocalWork && (repo.status?.behind ?? 0) == 0 && !server.isActive && sessions.isEmpty
    }

    var body: some View {
        HStack(spacing: 8) {
            title
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .mask(alignment: .trailing) { nameMask(covered: buttonsCoverName && showsActions) }

            // The state while resting, the buttons under the pointer, while open or while one of
            // its popovers is. A missing folder always shows its Locate and Remove. Both are always
            // laid out, one of them invisible, so the right side is as wide either way: the name
            // doesn't move when they swap, and a popover from a button keeps its anchor.
            if buttonsCoverName {
                badges(withChanges: true).fadesIn(!showsActions)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { badgesWidth = $0 }
            } else {
                trailing
            }
        }
        .overlay(alignment: .trailing) {
            if buttonsCoverName {
                actions(withChanges: true).fadesIn(showsActions)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { buttonsWidth = $0 }
            }
        }
        // One height in both tabs, so a repository and a server row are equally tall.
        .frame(height: PanelRowMetrics.lineHeight)
    }

    /// The panel's right side, as Apple's own lists do it (Music's track number that becomes play, a
    /// Safari tab's icon that becomes close): each badge is itself the button for what it stands for,
    /// in its own place, so nothing moves under the pointer. The changes open the row, ↓ pulls, ↑ pushes,
    /// the app's address opens it, the agent's mark opens the agent. Under the pointer they brighten
    /// and take the panel's fill when pointed at. What has no badge to stand in (play or stop, Publish,
    /// the agent with no session yet) shows to their left, always laid out and only faded,
    /// so the badges stand still. Tried first: badges swapped for a row of buttons (things changed sides
    /// and jumped), then the changes count sliding between the two (it bounced, and still moved).
    private var trailing: some View {
        HStack(spacing: 4) {
            hoverButtons.fadesIn(showsActions)
            liveBadges
        }
        .controlSize(.small)
        .frame(height: 22)
        .fixedSize()
    }

    /// The badges as buttons (`trailing`).
    private var liveBadges: some View {
        let status = repo.status
        let steps = repo.activity == nil ? repo.syncSteps : []
        let files = repo.isMissing ? 0 : (status?.files.count ?? 0)
        return BadgeStack(spacing: 2) {
            badgeButton(help: "Show the changes", isShown: files > 0, action: { ExpandedRepo.shared.toggle(repo.path) }) {
                RollingCount(value: files) { Text("\(Image(systemName: "pencil")) \($0)") }
            }
            badgeButton(help: "Pull", isShown: (status?.behind ?? 0) > 0, isEnabled: steps.contains(.pull), action: { SyncStep.pull.perform(on: repo) }) {
                RollingCount(value: status?.behind ?? 0) { Text(verbatim: "↓\($0)") }
            }
            badgeButton(help: "Push", tint: .accentColor, isShown: (status?.ahead ?? 0) > 0, isEnabled: steps.contains(.push) || steps.contains(.publishBranch), action: { SyncStep.push.perform(on: repo) }) {
                RollingCount(value: status?.ahead ?? 0) { Text(verbatim: "↑\($0)") }
            }
            if repo.activity != nil {
                ProgressView().controlSize(.mini).padding(.horizontal, 4)
            }
            if let url = server.external?.url ?? (server.state == .running ? server.url : nil) {
                badgeButton(help: "Open \(url.host ?? "it") in the browser", action: { NSWorkspace.shared.open(url) }) {
                    ServerBadge(server: server)
                }
            } else {
                ServerBadge(server: server).padding(.horizontal, serverHasBadge ? 4 : 0)
            }
            if !repo.isMissing, sessionMark != nil, options.agent.isInstalled {
                AgentButton(repo: repo, options: options, popover: $popover, prompt: prompt,
                            sessionMark: sessionMark, sessionAgent: sessionAgent, sessionCount: sessions.count)
            }
        }
        .font(.caption.monospacedDigit())
    }

    /// Whether `ServerBadge` has something to show: an app running or stopping, or one that failed.
    private var serverHasBadge: Bool {
        if server.isActive || server.state == .stopping { return true }
        if case .exited(let code) = server.state { return code != 0 }
        return false
    }

    /// A badge that is a button: grey at rest, brighter (or in `tint`) under the pointer, with the
    /// panel's fill when pointed at itself. A badge with nothing to do stays a badge.
    private func badgeButton<Content: View>(help: String, tint: Color = .primary, isShown: Bool = true, isEnabled: Bool = true,
                                            action: @escaping () -> Void, @ViewBuilder label: () -> Content) -> some View {
        let lit = showsActions && isEnabled
        return Button(action: action) {
            label()
                .foregroundStyle(lit ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                // Without room around an empty badge, which `BadgeStack` would count as one that shows.
                .padding(.horizontal, isShown ? 4 : 0)
                .frame(height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.panel)
        .allowsHitTesting(isEnabled)
        .panelTooltip(help)
    }

    /// What shows under the pointer to the badges' left: what has no badge to stand in.
    private var hoverButtons: some View {
        HStack(spacing: 4) {
            if repo.isMissing {
                Button("Locate…") { Task { repo.error = await store.locateWithPanel(repo) } }
                Button("Remove from Bridge") { store.remove(repo) }
            } else {
                if repo.activity == nil {
                    // Publishing a local-only repository isn't prominent: the tinted button is for work waiting
                    // to go out, and a repository kept local on purpose would otherwise call for it on every hover.
                    ForEach(repo.syncSteps.filter { $0 == .publishRepository || $0 == .publishBranch }, id: \.self) { step in
                        if step == .publishRepository {
                            Button("Publish") { popover = .publish }
                        } else {
                            Button("Publish") { step.perform(on: repo) }.prominentButton()
                        }
                    }
                }
                ServerControls(repo: repo, showsAddress: false)
                if isStartingSession && sessionMark == nil {
                    ProgressView().controlSize(.small).frame(width: 24, height: 22)
                } else if sessionMark == nil, options.agent.isInstalled {
                    AgentButton(repo: repo, options: options, popover: $popover, prompt: prompt)
                }
            }
            // No button for the Bridge window here: a double-click on the row and Open in › Bridge window
            // already open it, and the open row's top line was crowded with it.
        }
    }

    /// The name in full, or, under buttons that lie over it, fading out just before them, so it reads as
    /// going under them rather than being cut by them. The name itself stays where it is.
    private func nameMask(covered: Bool) -> some View {
        // How far the buttons reach into the name's room: past the badges and the gap before them.
        let overlap = covered ? max(0, buttonsWidth - badgesWidth - 8) + 6 : 0
        return HStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: covered ? 16 : 0)
            Color.clear.frame(width: overlap)
        }
    }

    private var title: some View {
        HStack(spacing: 0) {
            LeadingStar(isFavorite: repo.isFavorite, isShown: atLeadingEdge) { repo.isFavorite.toggle() }
            RepoColorStripe(repo: repo, isReaching: atLeadingEdge)
            HStack(spacing: 6) {
                // A repository without a known framework keeps the logo's room empty, so every name in
                // the list starts at the same place rather than some a logo's width further left.
                if let framework = repo.framework {
                    FrameworkLogo(framework: framework, size: 14)
                        .opacity(isQuiet ? 0.5 : 1)
                } else {
                    Color.clear.frame(width: 14, height: 14)
                }
                Text(verbatim: repo.displayName)
                    .font(.system(.body, weight: .semibold))
                    .foregroundStyle(isQuiet ? .secondary : .primary)
                    .lineLimit(1)
                RepoAccountMark(repo: repo)
                    .opacity(isQuiet ? 0.5 : 1)
                if repo.isNew { NewRepoDot() }
                if repo.isMissing {
                    Text("Folder not found").font(.caption).foregroundStyle(.red)
                } else if !["main", "master"].contains(repo.currentBranch) {
                    // Only worth a chip when it isn't the usual default branch. A branch name looks like
                    // something to click to change branch, so it is.
                    BranchSwitcher(repo: repo, store: store)
                }
            }
        }
    }

    /// What's particular to this repository, in grey, with color only where it needs you: a Claude
    /// session that needs you, a running app, something that failed.
    private func badges(withChanges: Bool) -> some View {
        // In the order of the buttons that take their place under the pointer (`actions`): changes,
        // then ↓/↑ where Pull and Push go (and the git command running), the app where its controls
        // go, and the agent last, where the agent button is. So nothing changes sides on hover.
        BadgeStack(spacing: 10) {
            // Always there (empty while zero), so a count that drops to zero can roll down and fade.
            // A status not read yet counts as nothing to show.
            let status = repo.status
            if withChanges {
                RollingCount(value: status?.files.count ?? 0) { Text("\(Image(systemName: "pencil")) \($0)") }
            }
            RollingCount(value: status?.behind ?? 0) { Text(verbatim: "↓\($0)") }
            RollingCount(value: status?.ahead ?? 0) { Text(verbatim: "↑\($0)") }
            if repo.activity != nil {
                ProgressView().controlSize(.mini)
            }
            ServerBadge(server: server)
            // The agent's logo with the state that needs you most, as on each session in the open row,
            // and how many sessions there are when more than one: a folded row says an agent is at work
            // here, and which, without opening it.
            if let mark = sessionMark {
                HStack(spacing: 3) {
                    SessionAgentMark(mark: mark, size: 12, agentId: sessionAgent)
                    if sessions.count > 1 {
                        Text(verbatim: String(sessions.count))
                            .foregroundStyle(mark == .blocked ? Color.orange : Color.secondary)
                    }
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(height: 22)
        .fixedSize()
        // Room for the agent button's inset around its mark, so the session mark stands to the point
        // where the button draws it: a few points off and it visibly jumped on hover.
        .padding(.trailing, sessionMark == nil ? 0 : AgentButton.markInset)
    }

    /// Whose logo the mark is: the agent of the session that needs you most (they come sorted that
    /// way), Claude Code's while one starts in the background.
    private var sessionAgent: String {
        isStartingSession ? CodingAgents.claudeCode.id : sessions.first?.agentId ?? CodingAgents.claudeCode.id
    }

    /// One mark for the repository's agent sessions, background and open in a terminal, the one that
    /// needs you most. A session only open at its prompt comes last, in grey.
    private var sessionMark: SessionMark? {
        if isStartingSession { return .working }
        if sessions.contains(where: { $0.state == .blocked }) { return .blocked }
        if sessions.contains(where: { $0.state == .failed }) { return .failed }
        if sessions.contains(where: { $0.state == .working }) { return .working }
        if sessions.contains(where: { $0.state == .done }) { return .done }
        if sessions.contains(where: { $0.state == .idle }) { return .idle }
        return nil
    }

    private func actions(withChanges: Bool) -> some View {
        // Room between Pull and Push so the two bezels don't run together; icon buttons have their own margin.
        HStack(spacing: 4) {
            // The changes stay under the pointer: unlike ↑/↓, which Push and Pull stand for here,
            // nothing among the buttons says they're there. Same look as at rest.
            if withChanges, !repo.isMissing, let files = repo.status?.files.count, files > 0 {
                Text("\(Image(systemName: "pencil")) \(files)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 4)
            }
            if repo.isMissing {
                Button("Locate…") { Task { repo.error = await store.locateWithPanel(repo) } }
                Button("Remove from Bridge") { store.remove(repo) }
            } else if repo.activity != nil {
                ProgressView().controlSize(.small).frame(width: 24, height: 22)
            } else {
                // Publishing a local-only repository sits where Push goes once it's published, so its
                // next step is in the same spot. It isn't prominent: the tinted button is for work waiting
                // to go out, and a repository kept local on purpose would otherwise call for it on every hover.
                ForEach(repo.syncSteps, id: \.self) { step in
                    switch step {
                    case .pull: Button("Pull") { step.perform(on: repo) }
                    case .publishRepository: Button("Publish") { popover = .publish }
                    case .publishBranch, .push:
                        Button(step == .push ? "Push" : "Publish") { step.perform(on: repo) }.prominentButton()
                    }
                }
            }
            if !repo.isMissing {
                // No star here: it sits by the name (see `title`).
                ServerControls(repo: repo)
                if isStartingSession {
                    // The first `claude --bg` can take a while to start Claude Code's service; without this nothing seems to happen.
                    ProgressView().controlSize(.small).frame(width: 24, height: 22)
                } else if options.agent.isInstalled {
                    AgentButton(repo: repo, options: options, popover: $popover, prompt: prompt,
                                sessionMark: sessionMark, sessionAgent: sessionAgent, sessionCount: sessions.count)
                }
            }
        }
        // Small buttons in a line as tall as the resting badges, so a row keeps its height when the
        // buttons replace them under the pointer. A taller row moved out from under the pointer,
        // which ended the hover and swapped the badges back: the row flickered.
        .controlSize(.small)
        .frame(height: 22)
        .fixedSize()
    }
}

/// What a repository has to say until it's dealt with, in the panel's row and the main window alike: a
/// git command that failed, a folder the agent doesn't trust yet, and the agent needing a new login.
struct RepoNotices: View {
    @ObservedObject var repo: Repository

    var body: some View {
        if let error = repo.error {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text(verbatim: error)
                    .lineLimit(4)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                IconButton(systemName: "xmark", help: "Dismiss") { repo.error = nil }
            }
            .font(.caption)
            .revealsGently(when: repo.errorJustShown)
        }
        // GitHub turned the account away, and another of the user's accounts can push here.
        if let suggestion = repo.accountSuggestion {
            HStack(spacing: 8) {
                Text("\(suggestion.login) has access to this repository.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Use \(suggestion.login)") { Task { await repo.useSuggestedAccount() } }
                    .controlSize(.small)
                    .prominentButton()
                IconButton(systemName: "xmark", help: "Dismiss") { repo.dismissAccountSuggestion() }
            }
            .revealsGently()
        }
        if let prompt = repo.untrustedPrompt {
            UntrustedFolderNotice(repo: repo, prompt: prompt)
        }
        // Not when the panel's top already asks to log in, which fixes this one too.
        if repo.needsAgentLogin && AgentStatus.shared.shownProblem != .loggedOut {
            AgentLoginNotice(message: "\(AgentStatus.shared.info.name) needs you to log in again.",
                             dismiss: { repo.needsAgentLogin = false },
                             done: { repo.needsAgentLogin = false; repo.draft.write() })
        }
    }
}

/// The first steps with no repositories yet, the usual one first: someone new to Bridge nearly always
/// has repositories already, so finding them leads. The panel opens each as a page, the window as a popover.
struct NoRepositoriesActions: View {
    let find: () -> Void
    let newProject: () -> Void
    let clone: () -> Void
    let add: () -> Void

    var body: some View {
        // Four regular buttons in one line were wider than the panel.
        VStack(spacing: 10) {
            HStack {
                Button("Find repositories…", action: find)
                    .prominentButton()
                Button("New project…", action: newProject)
            }
            HStack {
                Button("Clone…", action: clone)
                Button("Add repository…", action: add)
            }
            .buttonStyle(.link)
            .font(.callout)
        }
    }
}

/// When the sort menu's filters hide every repository: says so, with a way back, rather than leaving the
/// filters to be found in that menu. In the panel and the window's sidebar.
struct NoMatchingRepos: View {
    @ObservedObject var store: RepoStore

    var body: some View {
        VStack(spacing: 8) {
            Text("No repositories match the filters")
                .foregroundStyle(.secondary)
            Button("Show all") {
                store.favoritesOnly = false
                store.hideUncolored = false
                store.hideInactive = false
                GitHubAccounts.shared.shownAccount = nil
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }
}

/// Opens the agent in a terminal in the repository, with the panel's prompt typed at the top. ⌥-click
/// (or its right-click menu) runs it in the background instead, for agents that can.
///
/// Its right-click menu is Settings' agent picker itself (`AgentPicker(inMenu:)`), so the agent is
/// switched where it's used, with "Run in background…" under it.
struct AgentButton: View {
    let repo: Repository
    let options: RepoRowOptions
    @Binding var popover: RepoPopover?
    /// Read when clicked, so the button doesn't observe the prompt.
    var prompt: () -> String? = { nil }
    /// The repository's sessions together, as its resting line shows them (`RepoRowLine.sessionMark`).
    var sessionMark: SessionMark? = nil
    /// Whose logo the mark is (`CodingAgent.id`), which can be another agent than the one the button opens.
    var sessionAgent: String = CodingAgents.claudeCode.id
    var sessionCount = 0
    /// The room around the session mark inside the button; the resting line leaves the same after its mark.
    static let markInset: CGFloat = 4

    private var canRunInBackground: Bool { options.agent.can(.background) }

    private func run() {
        if ModifierKeys.shared.option && canRunInBackground {
            // With a prompt typed it starts right away; without one there's nothing to run yet.
            if let prompt = prompt() {
                Task { await BackgroundClaude.shared.start(prompt, in: repo) }
            } else {
                popover = .background
            }
        } else {
            DevWorkspace.openAgentInTerminal(repo.path, prompt: prompt())
        }
    }

    private var help: String {
        var help = "Open \(options.agent.name)" + (options.withChrome ? " with Chrome" : "") + " in \(options.terminalName)"
        if options.hasPrompt { help += " and run the prompt above" }
        // The mark the button is drawn as has no words of its own.
        if sessionCount > 0 { help += "\n" + (sessionCount == 1 ? "1 session here" : "\(sessionCount) sessions here") + ", listed when the row opens" }
        if canRunInBackground { help += "\n⌥-click to run it in the background instead" }
        help += "\nRight-click to switch agent"
        return help
    }

    var body: some View {
        Group {
            if let sessionMark, !options.hasPrompt {
                // With sessions here, the button is drawn as the resting line's session mark (the logo
                // with their state, and their number), so what the row said at rest doesn't vanish under
                // the pointer: the same mark, now a button. Chrome's badge gives way to the state's.
                Button(action: run) {
                    HStack(spacing: 3) {
                        SessionAgentMark(mark: sessionMark, size: 12, agentId: sessionAgent)
                        if sessionCount > 1 {
                            Text(verbatim: String(sessionCount))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(sessionMark == .blocked ? Color.orange : Color.secondary)
                        }
                    }
                    .padding(.horizontal, Self.markInset)
                    .frame(minWidth: 24, minHeight: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.panel)
                .panelTooltip(help)
                .accessibilityLabel("Open \(options.agent.name)")
            } else {
                IconButton(image: Agent.current.logo, help: help, hoverTint: Agent.current.tint, isHighlighted: options.hasPrompt,
                           badge: options.withChrome ? Logo.chrome : nil, action: run)
            }
        }
        .contextMenu {
            AgentPicker(inMenu: true)
            if canRunInBackground {
                Divider()
                Button("Run in background…") { popover = .background }
            }
        }
    }
}

/// A repository's right-click menu, the same in the panel and the window's sidebar. Opening and looking
/// first, then how it's organized, its settings, and the destructive ones last. Kept to four sections:
/// the Bridge window is the first place in "Open in" rather than a line of its own, Copy path sits with
/// the other ways in rather than alone between dividers, and running the agent in the background is
/// left to the agent button (its ⌥-click and right-click menu), where the agent is.
struct RepoContextMenu: View {
    @ObservedObject var repo: Repository
    let store: RepoStore
    let agent: AgentInfo
    @Binding var popover: RepoPopover?
    let copyPath: () -> Void
    /// In the window's sidebar, which is the Bridge window.
    var inWindow = false
    /// Shows the notes somewhere else than in a popover: the window has a notes pane for them.
    var openNotes: (() -> Void)? = nil
    /// The start command editor, a page: in the panel, or a sheet over the window.
    @Environment(\.openPage) private var openPage

    var body: some View {
        Menu("Open in") {
            if !inWindow {
                AppMenuButton("Bridge window", icon: AppIcon.menu(bundleId: Bundle.main.bundleIdentifier ?? "")) {
                    MainWindow.shared.show(store, selecting: repo)
                }
                Divider()
            }
            OpenInMenuItems(path: repo.path)
        }
        GitHubMenuItems(repo: repo) { popover = .publish }
        GitHubAccountMenu(repo: repo)
        if !repo.isMissing {
            Menu("Switch branch") { BranchMenuItems(repo: repo, store: store) }
        }
        Button("Copy path", action: copyPath)
        Divider()
        // A checkmark, as for other on/off items, rather than a title that flips between two wordings.
        Toggle("Favorite", isOn: $repo.isFavorite)
        RepoColorMenu(repo: repo)
        GroupMenu(current: RepoGroups.shared.group(ofRepo: repo.path), set: { RepoGroups.shared.setGroup($0, ofRepo: repo.path) }) {
            popover = .newGroup
        }
        Divider()
        Button("Notes…") { if let openNotes { openNotes() } else { popover = .notes } }
        if agent.can(.skills) {
            Button("\(agent.name) skills…") { popover = .skills }
        }
        if agent.can(.history) {
            Button("\(agent.name) sessions…") { openPage(.sessions(path: repo.path)) }
        }
        Button("Start command…") { openPage(.startCommand(path: repo.path)) }
        Divider()
        Button("Remove from Bridge") { store.remove(repo) }
        Button("Move to Trash…") {
            // Shown in the row like a failed git command; the row is gone when it worked.
            Task { if let error = await store.moveToTrash(repo) { repo.error = error } }
        }
    }
}

/// A row of badges, centered vertically, with room only between those that show. An `HStack` puts its
/// spacing beside empty ones too (a count at zero, a server badge with nothing to say), which left gaps
/// as wide as two or three badges between the changes count and the agent's mark.
private struct BadgeStack: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }.filter { $0.width > 0 }
        let width = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
            if size.width > 0 { x += size.width + spacing }
        }
    }
}
