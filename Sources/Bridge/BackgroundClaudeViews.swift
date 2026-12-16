import Shared
import SwiftUI

/// The Claude sessions in a repository, under its row in the panel. A click on a background session
/// opens it: what it did or needs, a field to answer it, and Terminal for the rest. A click on one open
/// in a terminal or an editor brings that app forward, as it's answered there.
struct ClaudeSessionList: View {
    let sessions: [ClaudeSession]
    /// The repository's folder, to name the worktree or subfolder a session runs in.
    let repoPath: String
    /// Offers every conversation in the repository, earlier ones included (`PanelPage.sessions`).
    var showsHistory = false
    @State private var showsAll = false
    @Environment(\.openPage) private var openPage

    /// More than this and the rest wait behind "Show n more": the sessions come sorted by what needs
    /// you (`ClaudeSession.urgency`), so the ones left out are the quiet ones.
    private static let shownAtFirst = 3
    /// How far a session's hover highlight reaches before its logo.
    static let highlightInset: CGFloat = 6
    /// From a session's leading edge to its title: the logo's room and the gap after it.
    private static let titleInset: CGFloat = highlightInset + 18 + 8

    /// Whether the open row should show the list: sessions going on, or earlier ones to find.
    static func shows(_ sessions: [ClaudeSession], repoPath: String, agent: AgentInfo) -> Bool {
        !sessions.isEmpty || offersHistory(repoPath: repoPath, agent: agent)
    }

    static func offersHistory(repoPath: String, agent: AgentInfo) -> Bool {
        agent.can(.history) && SessionHistory.mayHaveSessions(in: repoPath)
    }

    var body: some View {
        let shown = showsAll ? sessions : Array(sessions.prefix(Self.shownAtFirst))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { ClaudeSessionRow(session: $0, place: ClaudeSession.place(of: $0.cwd, in: repoPath)) }
            let hasMore = sessions.count > Self.shownAtFirst
            // Grey links under the titles rather than glass buttons: a button in the middle of the list
            // looked like the row's main action, and these only show more of it.
            if hasMore || showsHistory {
                HStack(spacing: 12) {
                    if hasMore {
                        SessionListLink(showsAll ? "Show fewer" : "Show \(sessions.count - Self.shownAtFirst) more") { showsAll.toggle() }
                    }
                    if showsHistory {
                        SessionListLink(sessions.isEmpty ? "Earlier sessions…" : "All sessions…") { openPage(.sessions(path: repoPath)) }
                            // Read ahead while the row is open, so the page opens on its list.
                            .task(id: repoPath) { SessionHistoryStore.shared.prefetch(repoPath) }
                    }
                }
                .padding(.leading, sessions.isEmpty ? Self.highlightInset : Self.titleInset)
                .padding(.vertical, 3)
            }
        }
    }
}

/// Small grey text that shows more of the list, brighter under the pointer.
private struct SessionListLink: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .foregroundStyle(hovering ? .primary : .secondary)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// One session, built to be scanned like a repository's row: the agent's logo with the session's state
/// on it, its name and how long it has been like this, and under it what it's doing or last said. Under
/// the pointer the time gives way to what can be done with it, and a click goes to the conversation.
private struct ClaudeSessionRow: View {
    let session: ClaudeSession
    /// The worktree or subfolder it runs in, when not the repository's own folder.
    let place: String?
    @ObservedObject private var claude = BackgroundClaude.shared
    @State private var hovering = false
    @State private var showDetail = false

    private var isBusy: Bool { claude.busy.contains(session.id) }
    private var needsYou: Bool { session.state == .blocked }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            SessionAgentMark(session: session, isBusy: isBusy)
                .frame(height: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    // A step below the repository's name, so the open row reads as the repository and,
                    // under it, its sessions; at the same size they competed with the name.
                    Text(verbatim: session.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                    // The time and the buttons in one place, both laid out, so the name keeps its width.
                    ZStack(alignment: .trailing) {
                        SessionAge(session: session)
                            .foregroundStyle(needsYou ? Color.orange : Color.secondary)
                            .fadesIn(!hovering)
                        actions
                            .fadesIn(hovering)
                    }
                    .fixedSize()
                }
                .frame(height: 18)
                detailLine
                if let error = claude.errors[session.id] {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
        }
        .font(.callout)
        .padding(.leading, ClaudeSessionList.highlightInset)
        .padding(.trailing, 4)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .panelHighlight(hovering, .quaternary)
        .onTapGesture { open() }
        .onHover { hovering = $0 }
        .panelPopover(isPresented: $showDetail, arrowEdge: .bottom) {
            ClaudeSessionDetail(session: session) { showDetail = false }
        }
        .contextMenu {
            if session.kind == .interactive {
                if let host = session.host {
                    Button("Show in \(host.name)") { claude.showHost(of: session) }
                }
            } else {
                backgroundActions
            }
        }
    }

    @ViewBuilder private var backgroundActions: some View {
        if session.state != .failed {
            Button("Open in \(AgentStatus.shared.terminalName)") { claude.openInTerminal(session) }
        }
        // Errors show in the row, from `claude.errors`.
        if session.isRunning {
            Button("Stop") { Task { _ = await claude.stop(session) } }
                .disabled(isBusy)
        }
        Button("Remove") { Task { _ = await claude.remove(session) } }
            .disabled(isBusy)
    }

    /// A background session opens in place, with its answer field; one open in a terminal is answered
    /// there, so a click goes to it.
    private func open() {
        if session.kind == .interactive { claude.showHost(of: session) } else { showDetail = true }
    }

    /// Where it runs, then what it's doing or last said; what needs you is orange. It doesn't shimmer
    /// while the session works: the turning logo says that, and a shimmer that could stand for minutes
    /// redrew the panel on every frame.
    @ViewBuilder private var detailLine: some View {
        let parts = [place, session.summary].compactMap { $0 }
        if !parts.isEmpty {
            Text(verbatim: parts.joined(separator: " · "))
                .foregroundStyle(needsYou ? Color.orange : Color.secondary)
                .font(.caption)
                .lineLimit(needsYou ? 2 : 1)
                .truncationMode(.tail)
        }
    }

    /// What can be done with it, in the time's place under the pointer: for a session open in a
    /// terminal, the terminal's own icon, which takes you there; for a background one, stop or remove.
    @ViewBuilder private var actions: some View {
        HStack(spacing: 0) {
            switch session.kind {
            case .interactive:
                if let host = session.host {
                    Button(action: open) {
                        if let icon = host.bundleId.flatMap(AppIcon.menu(bundleId:)) {
                            Image(nsImage: icon)
                        } else {
                            Image(systemName: "arrow.up.forward.app")
                        }
                    }
                    .buttonStyle(.panel)
                    .panelTooltip("Show in \(host.name)")
                    .accessibilityLabel("Show in \(host.name)")
                }
            case .background:
                if session.state != .failed {
                    IconButton(systemName: "apple.terminal", help: "Open in \(AgentStatus.shared.terminalName)") { claude.openInTerminal(session) }
                }
                if session.isRunning && [.working, .blocked].contains(session.state) {
                    IconButton(systemName: "stop.fill", help: "Stop", hoverTint: .red) {
                        Task { _ = await claude.stop(session) }
                    }
                    .disabled(isBusy)
                } else {
                    IconButton(systemName: "xmark", help: "Remove") { Task { _ = await claude.remove(session) } }
                        .disabled(isBusy)
                }
            }
        }
        .controlSize(.small)
        .frame(height: 18)
    }
}

/// The agent's logo, in its color while the session works, needs you or is done and grey while it only
/// stands open. While it works it breathes (`BreathingLogo`); a spinner on its corner could hardly be
/// seen at row size. Other states are a small mark on
/// its corner: an orange dot, a check or a cross. The logo says which agent it is; the mark changes on
/// `arrive`'s spring, as nobody clicked for it. With Reduce Motion the logo stands still and a spinner
/// takes the corner. The same in a repository's line, for its sessions together (`RepoRowLine`), and on
/// each session.
struct SessionAgentMark: View {
    let mark: SessionMark
    var size: CGFloat = 15
    /// Whose logo it is (`CodingAgent.id`).
    var agentId: String = CodingAgents.claudeCode.id
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(mark: SessionMark, size: CGFloat = 15, agentId: String = CodingAgents.claudeCode.id) {
        self.mark = mark
        self.size = size
        self.agentId = agentId
    }

    init(session: ClaudeSession, isBusy: Bool) {
        agentId = session.agentId
        mark = if isBusy {
            .working
        } else {
            switch session.state {
            case .working: .working
            case .blocked: .blocked
            case .done: .done
            case .failed: .failed
            case .stopped: .stopped
            case .idle: .idle
            }
        }
    }

    private var stateName: String {
        switch mark {
        case .working: "working"
        case .blocked: "needs you"
        case .done: "done"
        case .failed: "failed"
        case .stopped: "stopped"
        case .idle: "open"
        }
    }

    var body: some View {
        let agent = CodingAgents.agent(id: agentId) ?? CodingAgents.claudeCode
        let lit = ![.idle, .stopped].contains(mark)
        let logo = Image(nsImage: agent.logo)
            .resizable()
            .renderingMode(.template)
            .scaledToFit()
            .foregroundStyle(lit ? agent.tint : Color.secondary)
            .frame(width: size, height: size)
        ZStack(alignment: .bottomTrailing) {
            Group {
                if mark == .working && !reduceMotion {
                    BreathingLogo(image: agent.logo, color: NSColor(agent.tint))
                        .frame(width: size, height: size)
                } else {
                    logo
                }
            }
            .frame(width: size + 3, height: size + 3)
            badge
                .id(mark)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
                .offset(x: 2, y: 2)
        }
        .animation(PanelMotion.arrive, value: mark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(agent.name), \(stateName)")
    }

    @ViewBuilder private var badge: some View {
        switch mark {
        case .working:
            if reduceMotion { ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 9, height: 9) }
        case .blocked:
            Circle().fill(.orange).frame(width: 7, height: 7)
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.red)
        case .stopped, .idle:
            EmptyView()
        }
    }
}

/// The agent's logo, breathing while it works: it grows and shrinks a little and brightens and dims on a
/// slow ease, as Claude's own mark does while it writes. Tried and dropped: turning the logo (it looked
/// like a loading wheel) and Claude Code's terminal star (· ✢ ✳ ✶ ✻ ✽), which isn't the logo. Core
/// Animation does it, in the window server: driven from SwiftUI (a `TimelineView`), every frame laid out
/// and drew the whole panel again, and two marks held Bridge at 40–50 % of a core while the panel was open.
private struct BreathingLogo: NSViewRepresentable {
    let image: NSImage
    let color: NSColor

    func makeNSView(context: Context) -> BreathingView {
        let view = BreathingView()
        view.set(image: image, color: color)
        return view
    }

    func updateNSView(_ view: BreathingView, context: Context) {
        view.set(image: image, color: color)
    }

    final class BreathingView: NSView {
        private let logo = CALayer()
        private var image: NSImage?
        private var color: NSColor?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            logo.contentsGravity = .resizeAspect
            layer?.addSublayer(logo)
        }

        required init?(coder: NSCoder) { nil }

        func set(image: NSImage, color: NSColor) {
            guard image !== self.image || color != self.color else { return }
            self.image = image
            self.color = color
            redraw()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            logo.frame = bounds
            CATransaction.commit()
            breathe()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            logo.contentsScale = window?.backingScaleFactor ?? 2
            redraw()
            breathe()
        }

        // The color can depend on light or dark mode, so the tinted image is made again on a change.
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            redraw()
        }

        private func redraw() {
            guard let image, let color else { return }
            var tinted: CGImage?
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let size = NSSize(width: 48, height: 48)
                let result = NSImage(size: size, flipped: false) { rect in
                    image.draw(in: rect)
                    color.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                tinted = result.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            logo.contents = tinted
        }

        private func breathe() {
            guard logo.animation(forKey: "breathe") == nil else { return }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.78
            scale.toValue = 1.0
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 0.55
            opacity.toValue = 1.0
            let group = CAAnimationGroup()
            group.animations = [scale, opacity]
            group.duration = 0.9
            group.autoreverses = true
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            group.isRemovedOnCompletion = false
            logo.add(group, forKey: "breathe")
        }
    }
}

/// How long a session has been as it is, short: "now", "4 min", "2 h", "3 d". While it works, since it
/// started on what it's doing; otherwise since it finished, stopped or began waiting. Redrawn each
/// half minute, so it keeps up while the panel stays open.
private struct SessionAge: View {
    let session: ClaudeSession

    /// A working background session's state file is touched all the time, so its age is since it started.
    private var since: Date {
        session.kind == .background && session.state == .working ? session.startedAt : session.changedAt
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(verbatim: ClaudeSession.shortAge(context.date.timeIntervalSince(since)))
                .font(.caption.monospacedDigit())
        }
    }
}

private struct ClaudeSessionIcon: View {
    let session: ClaudeSession
    let isBusy: Bool

    var body: some View {
        let mark: SessionMark = if isBusy || session.state == .working {
            .working
        } else {
            switch session.state {
            case .blocked: .blocked
            case .done: .done
            case .failed: .failed
            case .stopped, .working: .stopped
            case .idle: .idle
            }
        }
        SessionMarkView(mark: mark)
    }
}

/// What a session's mark says, in a row's line or on the session itself. `idle` is a session open
/// in a terminal at its prompt: grey, as nothing there needs you.
enum SessionMark: Equatable {
    case working, blocked, failed, done, stopped, idle
}

/// A session's mark, turning from one into the next: the spinner giving way to the check (or to the
/// question that needs an answer) happens while nobody is clicking, so it fades and grows in on
/// `arrive`'s spring rather than snapping, and is noticed. Scoped to the mark, so nothing around it moves.
struct SessionMarkView: View {
    let mark: SessionMark

    var body: some View {
        ZStack {
            symbol
                .id(mark)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
        }
        .animation(PanelMotion.arrive, value: mark)
    }

    @ViewBuilder private var symbol: some View {
        switch mark {
        case .working: ProgressView().controlSize(.mini)
        case .blocked: Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .stopped: Image(systemName: "pause.circle").foregroundStyle(.secondary)
        case .idle: Image(systemName: "apple.terminal").foregroundStyle(.secondary)
        }
    }
}

/// One session in full, with a field to send it an answer or a follow-up.
private struct ClaudeSessionDetail: View {
    let session: ClaudeSession
    let dismiss: () -> Void
    @ObservedObject private var claude = BackgroundClaude.shared
    @State private var answer = ""
    @State private var cannotReadFolder = false
    @FocusState private var answerFocused: Bool

    /// The latest copy of the session, which keeps changing while the popover is open.
    private var current: ClaudeSession { claude.sessions.first { $0.id == session.id } ?? session }
    private var isBusy: Bool { claude.busy.contains(session.id) }
    private var error: String? { claude.errors[session.id] }

    /// The prompt to start a failed session again with. Claude Code replaces a session's intent with a summary
    /// of the conversation when it compacts it, and that's no prompt to start over with.
    private var retryPrompt: String? {
        guard current.state == .failed, let intent = current.intent,
              !intent.hasPrefix("This session is being continued") else { return nil }
        return intent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ClaudeSessionIcon(session: current, isBusy: isBusy).frame(width: 14, height: 14)
                Text(verbatim: current.title).font(.headline).lineLimit(2)
                Spacer(minLength: 0)
                Text(verbatim: current.stateName).font(.caption).foregroundStyle(.secondary)
            }

            if let intent = current.intent, intent != current.title {
                Text(verbatim: intent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }

            if let needs = current.needs, current.state == .blocked {
                section("Needs you", needs, tint: .orange)
            } else if let result = current.result {
                section("Result", result, tint: .green)
            }
            if let detail = current.detail, detail != current.needs, detail != current.result {
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }

            // A session that crashed before it started has no conversation to answer or attach to.
            if let retryPrompt {
                Button("Try again") {
                    Task {
                        if await claude.retry(current, prompt: retryPrompt) == nil { dismiss() }
                    }
                }
                .disabled(isBusy)
            } else if current.state == .failed, current.intent == nil {
                Text("It stopped before it got going. Remove it and start a new one")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
            HStack(alignment: .bottom, spacing: 6) {
                TextField(current.state == .blocked ? "Answer Claude" : "Send a follow-up", text: $answer, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($answerFocused)
                    .onSubmit(send)
                    .panelField()
                Button(action: send) {
                    Image(systemName: "arrow.up").fontWeight(.semibold)
                }
                // As tall as the field's first line, beside it.
                .fieldRowButton(prominent: true)
                .disabled(!canSend)
                .accessibilityLabel("Send")
                .panelTooltip("Send (↩)")
            }
            }

            if let error {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }

            if isPermissionError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("macOS blocked the folder: allow Bridge in Files and Folders, then stop all background sessions so they restart with access.")
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Files and Folders settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
                .font(.caption)
            }

            HStack {
                if current.state != .failed {
                    Button("Open in \(AgentStatus.shared.terminalName)") {
                        claude.openInTerminal(current)
                        dismiss()
                    }
                }
                Spacer()
                if current.isRunning {
                    Button("Stop") { Task { _ = await claude.stop(current) } }
                        .disabled(isBusy)
                }
                Button("Remove") {
                    Task {
                        if await claude.remove(current) == nil { dismiss() }
                    }
                }
                .disabled(isBusy)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 380)
        .task {
            // A popover's window isn't key on its first frame, so focus set in onAppear is lost.
            try? await Task.sleep(for: .milliseconds(50))
            answerFocused = true
            let cwd = session.cwd
            cannotReadFolder = await Task.detached { (try? FileManager.default.contentsOfDirectory(atPath: cwd)) == nil }.value
        }
    }

    private func section(_ label: String, _ text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(tint)
            ScrollView {
                Text(verbatim: text)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 160)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(tint.quinary, in: .rect(cornerRadius: 6))
    }

    /// A session that failed on a folder macOS's privacy settings keep it out of. A session that can't
    /// read its folder dies before it can say why ("exit 1 before init"), so Bridge also tries the folder itself.
    private var isPermissionError: Bool {
        guard current.state == .failed else { return false }
        let text = [current.detail, current.result, error].compactMap { $0 }.joined(separator: " ")
        return cannotReadFolder || text.contains("EPERM") || text.contains("Operation not permitted")
    }

    private var trimmed: String { answer.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { !trimmed.isEmpty && !isBusy }

    private func send() {
        guard canSend else { return }
        let text = trimmed
        Task {
            if await claude.reply(text, to: current) == nil {
                answer = ""
                dismiss()
            }
        }
    }
}

/// Asks what a background Claude session should do in the repository, then starts it.
struct BackgroundClaudeForm: View {
    @ObservedObject var repo: Repository
    let dismiss: () -> Void
    @State private var prompt: String
    @State private var isStarting = false
    @State private var error: String?
    @FocusState private var focused: Bool

    init(repo: Repository, prompt: String?, dismiss: @escaping () -> Void) {
        self.repo = repo
        self.dismiss = dismiss
        _prompt = State(initialValue: prompt ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: repo.displayName).font(.headline)
            // A short question, like the other fields' placeholders; that a skill (/init) works too is
            // something people find by typing a slash, as in Claude Code itself.
            TextField("What should Claude do?", text: $prompt, axis: .vertical)
                .lineLimit(3...10)
                .focused($focused)
                .onSubmit(start)
                .panelField()
            if needsTrust {
                Text(UntrustedFolderNotice.explanation).font(.caption).fixedSize(horizontal: false, vertical: true)
            } else if let error {
                Text(verbatim: error).font(.caption).foregroundStyle(.red).lineLimit(4).textSelection(.enabled)
            }
            HStack(alignment: .top) {
                Text("Runs in auto mode. ⌥↩ new line")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                // The other answer to Claude Code's trust question, as in its terminal prompt, rather than
                // leaving closing the popover as the only way to say no. Nothing is recorded: an untrusted
                // folder is asked about again next time, as Claude Code itself does.
                if needsTrust {
                    Button("Don't trust", action: dismiss)
                        .keyboardShortcut(.cancelAction)
                        .disabled(isStarting)
                }
                Button(action: start) {
                    if isStarting { ProgressView().controlSize(.small) } else { Text(needsTrust ? "Trust and start" : "Start") }
                }
                .keyboardShortcut(.defaultAction)
                .prominentButton()
                .disabled(trimmed.isEmpty || isStarting)
            }
        }
        .padding(14)
        .frame(width: 400)
        .task {
            try? await Task.sleep(for: .milliseconds(50))
            focused = true
        }
    }

    private var trimmed: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Claude Code refused the folder as untrusted: the button then trusts it and starts, said in its label.
    private var needsTrust: Bool { Claude.isUntrustedWorkspace(error) }

    private func start() {
        guard !trimmed.isEmpty, !isStarting else { return }
        let trusting = needsTrust
        isStarting = true
        error = nil
        Task {
            let claude = BackgroundClaude.shared
            error = trusting ? await claude.trustAndStart(trimmed, in: repo.path) : await claude.start(trimmed, in: repo.path)
            isStarting = false
            if error == nil { dismiss() }
        }
    }
}

/// In a repository's row when a background session started from it was refused because Claude Code
/// doesn't trust the folder yet. Its trust prompt only shows in an interactive session, so Bridge asks
/// instead, saying what trusting means, and records the same answer (`Claude.trust`).
struct UntrustedFolderNotice: View {
    @ObservedObject var repo: Repository
    let prompt: String
    @State private var isStarting = false

    static let explanation = "Claude Code hasn't been trusted in this folder yet. Trusting it lets Claude Code use the project's settings, hooks and MCP servers, as when you accept its prompt in a terminal."

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text(Self.explanation).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                isStarting = true
                Task {
                    let error = await BackgroundClaude.shared.trustAndStart(prompt, in: repo.path)
                    isStarting = false
                    repo.untrustedPrompt = nil
                    if let error { repo.error = error }
                }
            } label: {
                if isStarting { ProgressView().controlSize(.mini) } else { Text("Trust and start") }
            }
            .glassButtons()
            .controlSize(.small)
            .disabled(isStarting)
            .hiddenWhileFadingIn()
            IconButton(systemName: "xmark", help: "Dismiss") { repo.untrustedPrompt = nil }
        }
        .font(.caption)
    }
}
