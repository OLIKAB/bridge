import AppKit
import Shared
import SwiftUI

/// The forms a repository's row opens, one at a time: in the panel's list, the main window's sidebar
/// and its top bar alike.
enum RepoPopover: Hashable {
    case notes, skills, background, publish, newGroup, startCommand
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
        case .startCommand: StartCommandEditor(repo: repo, dismiss: dismiss)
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
    /// Opens the start command editor: a page of the panel, a popover in the window.
    let editStart: () -> Void
    /// The prompt typed in the panel, read when the agent button is clicked.
    var prompt: () -> String? = { nil }
    /// The buttons lie over the name's end when they show, rather than keeping their room beside it
    /// all the time. For the window's narrow sidebar, where that room cut every name to a few letters.
    var buttonsCoverName = false
    @State private var buttonsWidth: CGFloat = 0
    @State private var badgesWidth: CGFloat = 0

    init(repo: Repository, store: RepoStore, options: RepoRowOptions, sessions: [ClaudeSession], isStartingSession: Bool,
         isActive: Bool, isSelected: Bool = false, atLeadingEdge: Bool, popover: Binding<RepoPopover?>, isExpanded: Bool? = nil,
         buttonsCoverName: Bool = false, editStart: @escaping () -> Void, prompt: @escaping () -> String? = { nil }) {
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
        self.editStart = editStart
        self.prompt = prompt
    }

    /// Nothing going on: no changes or commits to move, no app running, no Claude session, nothing wrong.
    private var isQuiet: Bool {
        !isActive && !isSelected && !repo.isMissing && repo.error == nil && !repo.needsAgentLogin && repo.activity == nil
            && !repo.hasLocalWork && (repo.status?.behind ?? 0) == 0 && !server.isActive && sessions.isEmpty
    }

    var body: some View {
        let showsActions = isActive || repo.isMissing
        HStack(spacing: 8) {
            title
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .mask(alignment: .trailing) { nameMask(covered: buttonsCoverName && showsActions) }

            // The state while resting, the buttons under the pointer, while open or while one of
            // its popovers is. A missing folder always shows its Locate and Remove. Both are always
            // laid out, one of them invisible, so the right side is as wide either way: the name
            // doesn't move when they swap, and a popover from a button keeps its anchor.
            if buttonsCoverName {
                badges.fadesIn(!showsActions)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { badgesWidth = $0 }
            } else {
                ZStack(alignment: .trailing) {
                    badges.fadesIn(!showsActions)
                    actions.fadesIn(showsActions)
                }
            }
        }
        .overlay(alignment: .trailing) {
            if buttonsCoverName {
                actions.fadesIn(showsActions)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { buttonsWidth = $0 }
            }
        }
        // One height in both tabs, so a repository and a server row are equally tall.
        .frame(height: PanelRowMetrics.lineHeight)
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
                if let framework = repo.framework {
                    FrameworkLogo(framework: framework, size: 14)
                        .opacity(isQuiet ? 0.5 : 1)
                }
                Text(verbatim: repo.displayName)
                    .font(.system(.body, weight: .semibold))
                    .foregroundStyle(isQuiet ? .secondary : .primary)
                    .lineLimit(1)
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
    private var badges: some View {
        HStack(spacing: 10) {
            if repo.activity != nil {
                ProgressView().controlSize(.mini)
            }
            if let mark = sessionMark { SessionMarkView(mark: mark) }
            // Always there (empty while zero), so a count that drops to zero can roll down and fade.
            // A status not read yet counts as nothing to show.
            let status = repo.status
            RollingCount(value: status?.files.count ?? 0) { Text("\(Image(systemName: "pencil")) \($0)") }
            RollingCount(value: status?.behind ?? 0) { Text(verbatim: "↓\($0)") }
            RollingCount(value: status?.ahead ?? 0) { Text(verbatim: "↑\($0)") }
            ServerBadge(server: server)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(height: 22)
        .fixedSize()
    }

    /// One mark for the repository's background Claude sessions, the one that needs you most.
    private var sessionMark: SessionMark? {
        if isStartingSession { return .working }
        if sessions.contains(where: { $0.state == .blocked }) { return .blocked }
        if sessions.contains(where: { $0.state == .failed }) { return .failed }
        if sessions.contains(where: { $0.state == .working }) { return .working }
        if sessions.contains(where: { $0.state == .done }) { return .done }
        return nil
    }

    private var actions: some View {
        // Room between Pull and Push so the two bezels don't run together; icon buttons have their own margin.
        HStack(spacing: 4) {
            if repo.isMissing {
                Button("Locate…") { Task { repo.error = await store.locateWithPanel(repo) } }
                Button("Remove from Bridge") { store.remove(repo) }
            } else if repo.activity != nil {
                ProgressView().controlSize(.small).frame(width: 24, height: 22)
            } else {
                // Publishing a local-only repository sits where Push goes once it's published, so its
                // next step is in the same spot.
                ForEach(repo.syncSteps, id: \.self) { step in
                    switch step {
                    case .pull: Button("Pull") { step.perform(on: repo) }
                    case .publishRepository: Button("Publish") { popover = .publish }.prominentButton()
                    case .publishBranch, .push:
                        Button(step == .push ? "Push" : "Publish") { step.perform(on: repo) }.prominentButton()
                    }
                }
            }
            if !repo.isMissing {
                // No star here: it sits by the name (see `title`).
                ServerControls(repo: repo, editStart: editStart)
                if isStartingSession {
                    // The first `claude --bg` can take a while to start Claude Code's service; without this nothing seems to happen.
                    ProgressView().controlSize(.small).frame(width: 24, height: 22)
                } else if options.agent.isInstalled {
                    AgentButton(repo: repo, options: options, popover: $popover, prompt: prompt)
                }
            }
            if let isExpanded {
                if isExpanded {
                    IconButton(systemName: "macwindow", help: "Open in the Bridge window") {
                        MainWindow.shared.show(store, selecting: repo)
                    }
                }
                // That the row opens, and to what, wasn't findable: a disclosure chevron says so, with the
                // buttons rather than on every resting row, where it would only be more to scan past.
                Button { ExpandedRepo.shared.toggle(repo.path) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .disclosureRotation(isExpanded)
                        .frame(width: 16, height: 22)
                }
                .buttonStyle(.panel)
                .panelTooltip(isExpanded ? "Fold away" : "Show changes, commit, skills and Claude sessions")
                .accessibilityLabel(isExpanded ? "Fold" : "Unfold")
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

/// Opens the agent in a terminal in the repository, with the panel's prompt typed at the top. ⌥-click
/// (or its right-click menu) runs it in the background instead, for agents that can.
struct AgentButton: View {
    let repo: Repository
    let options: RepoRowOptions
    @Binding var popover: RepoPopover?
    /// Read when clicked, so the button doesn't observe the prompt.
    var prompt: () -> String? = { nil }

    private var canRunInBackground: Bool { options.agent.can(.background) }

    private var help: String {
        var help = "Open \(options.agent.name)" + (options.withChrome ? " with Chrome" : "") + " in \(options.terminalName)"
        if options.hasPrompt { help += " and run the prompt above" }
        if canRunInBackground { help += "\n⌥-click to run it in the background instead" }
        return help
    }

    var body: some View {
        IconButton(image: Agent.current.logo, help: help, hoverTint: Agent.current.tint, isHighlighted: options.hasPrompt,
                   badge: options.withChrome ? Logo.chrome : nil) {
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
        .contextMenu {
            if canRunInBackground { Button("Run in background…") { popover = .background } }
        }
    }
}

/// A repository's right-click menu, the same in the panel and the window's sidebar. Opening and looking
/// first, then what's done to it, how it's organized, its settings, and the destructive ones last. The
/// editors are one submenu: a line each made the menu long.
struct RepoContextMenu: View {
    @ObservedObject var repo: Repository
    let store: RepoStore
    let agent: AgentInfo
    @Binding var popover: RepoPopover?
    let editStart: () -> Void
    let copyPath: () -> Void
    /// In the window's sidebar, which is the Bridge window.
    var inWindow = false
    /// Shows the notes somewhere else than in a popover: the window has a notes pane for them.
    var openNotes: (() -> Void)? = nil

    var body: some View {
        if !inWindow {
            Button("Open in the Bridge window") { MainWindow.shared.show(store, selecting: repo) }
        }
        Menu("Open in") {
            ForEach(Editor.installed) { editor in
                AppMenuButton(editor.name, icon: editor.menuIcon) { editor.open(repo.path) }
            }
        }
        GitHubMenuItems(repo: repo) { popover = .publish }
        if !repo.isMissing {
            Divider()
            Menu("Switch branch") { BranchMenuItems(repo: repo, store: store) }
            if agent.can(.background) {
                Button("Run \(agent.name) in background…") { popover = .background }
            }
        }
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
        Button("Start command…", action: editStart)
        Divider()
        Button("Copy path", action: copyPath)
        Divider()
        Button("Remove from Bridge") { store.remove(repo) }
        Button("Move to Trash…") {
            // Shown in the row like a failed git command; the row is gone when it worked.
            Task { if let error = await store.moveToTrash(repo) { repo.error = error } }
        }
    }
}
