import AppKit
import Shared
import UserNotifications

/// A Claude Code session, as `claude agents` lists it: one running in the background (`claude --bg`),
/// or one open in a terminal or an editor. Codex sessions open in a terminal are one too (`agentId`,
/// `CodexSessions`), so a repository's row lists them the same way.
struct ClaudeSession: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Started with `claude --bg`: Bridge can answer, stop and remove it.
        case background
        /// Open in a terminal or an editor: it's answered there, so Bridge only shows it and brings its app forward.
        case interactive
    }

    enum State: Equatable {
        case working, blocked, done, failed, stopped
        /// An interactive session at its prompt, waiting for the next message.
        case idle
    }

    /// The short id that `claude attach`, `stop` and `rm` take; for an interactive session, which
    /// has none, its process id.
    let id: String
    let kind: Kind
    let sessionId: String
    let cwd: String
    let name: String?
    let state: State
    /// The app an interactive session runs in (Terminal, Ghostty, VS Code), found from its parent processes.
    var host: SessionHost?
    /// An interactive session's process, to find its tab or pane by (`TerminalApp.reveal`).
    var pid: Int32?
    /// Whether its process is alive. A finished session stays alive (idle) until it's stopped.
    let isRunning: Bool
    let startedAt: Date
    /// When it last changed state (finished, got stuck, failed), from its state file; else when it started.
    var changedAt: Date
    /// From the session's own state file: the prompt it started with, what it's doing or did,
    /// what it needs from the user when blocked, and its summary of the result.
    var intent: String?
    var detail: String?
    var needs: String?
    var result: String?
    /// For an interactive session, which has no state file: what it's doing or last said, from its
    /// transcript (`SessionActivity`).
    var activity: String?
    /// The agent it's a session of (`CodingAgent.id`): Claude Code's from `claude agents`, Codex's from
    /// its app server (`CodexSessions`). Only Claude Code's can be in the background.
    var agentId: String = CodingAgents.claudeCode.id
    /// A Codex session's rollout file, where its activity line is read from.
    var transcriptPath: String?

    var agent: any CodingAgent { CodingAgents.agent(id: agentId) ?? CodingAgents.claudeCode }

    var title: String { name ?? intent.map(Self.firstLine) ?? agent.shortName }

    /// The most useful line to show under the title.
    var summary: String? {
        switch kind {
        case .background: state == .blocked ? needs ?? detail : result ?? detail
        // Its transcript doesn't say what a permission prompt asks, only what it was about to run.
        case .interactive: state == .blocked ? activity.map { "Waiting for you: \($0)" } ?? "Waiting for you" : activity
        }
    }

    /// The worktree or subfolder of `repoPath` a session runs in, nil in the repository's own folder:
    /// a worktree (`.claude/worktrees/<name>`, as Claude Code makes them) by its name, else the path.
    static func place(of cwd: String, in repoPath: String) -> String? {
        let root = repoPath.hasSuffix("/") ? repoPath : repoPath + "/"
        guard cwd.hasPrefix(root) else { return nil }
        let relative = String(cwd.dropFirst(root.count))
        if let range = relative.range(of: ".claude/worktrees/") {
            return relative[range.upperBound...].split(separator: "/").first.map(String.init)
        }
        return relative.isEmpty ? nil : relative
    }

    /// A duration in a row's few characters: "now", "4 min", "2 h", "3 d".
    static func shortAge(_ interval: TimeInterval) -> String {
        switch interval {
        case ..<60: "now"
        case ..<3600: "\(Int(interval / 60)) min"
        case ..<86400: "\(Int(interval / 3600)) h"
        default: "\(Int(interval / 86400)) d"
        }
    }

    /// The order sessions are listed in: what needs you first, then what's going on, then the rest.
    var urgency: Int {
        switch state {
        case .blocked: 0
        case .failed: 1
        case .working: 2
        case .done: 3
        case .idle: 4
        case .stopped: 5
        }
    }

    var stateName: String {
        switch state {
        case .working: "Working"
        case .blocked: "Needs you"
        case .done: "Done"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .idle: "Open"
        }
    }

    private static func firstLine(_ text: String) -> String {
        String(text.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// A session's state from what `claude agents --json` says: `state` for a background session
    /// (or its state file's, when the list leaves it out), `status` for an interactive one. Both are
    /// Claude Code's own words and not documented, so anything unknown falls back to what claims least:
    /// an interactive session that might be waiting on a permission prompt is shown as needing you
    /// only when its status says so.
    static func state(kind: Kind, state raw: String?, status: String?, isRunning: Bool) -> State {
        switch kind {
        case .background:
            switch raw {
            case "working", "queued": return .working
            case "blocked", "needs_input", "waiting": return .blocked
            case "done", "idle": return .done
            case "failed", "errored", "crashed": return .failed
            case "stopped", "exited": return .stopped
            default: return isRunning ? .working : .stopped
            }
        case .interactive:
            let status = status?.lowercased() ?? ""
            if ["busy", "shell", "working", "running", "compacting"].contains(status) { return .working }
            if ["wait", "permission", "input", "blocked", "approval"].contains(where: status.contains) { return .blocked }
            return .idle
        }
    }

    /// Whether an entry of `claude agents --json` is a session the user has open. `claude -p` lists
    /// as an interactive session too, so the commit messages and start commands Bridge has Claude
    /// write would come and go in the rows: those are left out by their entry point (`sdk-cli`,
    /// from the session's file) and, should that not be there, by being Bridge's own child process.
    static func isListed(kind: String?, entrypoint: String?, parent: Int32?, bridge: Int32) -> Bool {
        switch kind {
        case "background": true
        case "interactive": !(entrypoint ?? "").hasPrefix("sdk") && parent != bridge
        default: false
        }
    }
}

/// The app a session runs in, to bring forward.
struct SessionHost: Equatable {
    let pid: Int32
    let name: String
    let bundleId: String?

    /// The nearest parent process that is an app with a Dock icon: the terminal or editor, past the
    /// shell, `login` and an editor's helper processes. Blocking but quick (libproc).
    ///
    /// Some terminals keep their shells in a server process of their own that launchd adopts (Rex's
    /// "Rex Server", in its Application Support folder), so the chain ends without reaching the app.
    /// That server is then matched to a running terminal by the bundle id in its path, or, with only
    /// one terminal running, taken to be that one.
    static func of(_ pid: Int32) -> SessionHost? {
        var current = pid
        for _ in 0..<16 {
            guard let parent = NativeProcess.bsdInfo(of: current)?.parent, parent > 1 else { break }
            if let app = NSRunningApplication(processIdentifier: parent), app.activationPolicy == .regular {
                return SessionHost(pid: parent, name: app.localizedName ?? "its app", bundleId: app.bundleIdentifier)
            }
            current = parent
        }
        let top = NativeProcess.executablePath(of: current) ?? ""
        let running = Terminals.all.compactMap { terminal in
            NSRunningApplication.runningApplications(withBundleIdentifier: terminal.bundleId).first.map { (terminal, $0) }
        }
        let match = running.first { top.contains($0.0.bundleId) } ?? (running.count == 1 ? running.first : nil)
        return match.map { SessionHost(pid: $0.1.processIdentifier, name: $0.1.localizedName ?? $0.0.name, bundleId: $0.0.bundleId) }
    }
}

/// Which change in a session is worth a notification.
enum SessionNotice: Equatable {
    case needsYou, done, failed

    /// How long an interactive session has to have worked before Bridge says it's done: a quick
    /// answer is read where it was asked, and a notification for each was only noise.
    static let interactiveMinimumWork: TimeInterval = 60

    /// Nothing while the session's own app is in front, as it's being looked at. An interactive
    /// session only says it's done after long work, and never fails: it's open in front of the user.
    static func of(kind: ClaudeSession.Kind, from old: ClaudeSession.State?, to new: ClaudeSession.State,
                   workedFor: TimeInterval?, hostInFront: Bool) -> SessionNotice? {
        guard old != new else { return nil }
        switch kind {
        case .background:
            switch new {
            case .blocked: return .needsYou
            case .done where old != nil: return .done
            case .failed: return .failed
            default: return nil
            }
        case .interactive:
            guard old != nil, !hostInFront else { return nil }
            switch new {
            case .blocked: return .needsYou
            case .idle where old == .working && (workedFor ?? 0) >= interactiveMinimumWork: return .done
            default: return nil
            }
        }
    }
}

/// Starts Claude Code sessions in the background with `claude --bg`, so no Terminal window opens,
/// and follows them so the panel can say which are working, which are done and which need an answer.
///
/// Claude Code keeps these sessions itself (a daemon runs them), so they carry on when Bridge quits and
/// `claude agents` and `claude attach` in a terminal see the same ones. Bridge only shells out to the CLI:
/// `claude agents --json` for the list, and each session's `state.json` for the line about what it needs,
/// which the list leaves out. That file is Claude Code's own, so everything read from it is optional.
///
/// The same list has the sessions open in a terminal or an editor (documented: "interactive and
/// background"), so a repository's row shows those too, with their status. Bridge can't type into
/// them, so they're only shown, and a click brings their app forward (`SessionHost`). Claude Code
/// keeps a file per running session in `~/.claude/sessions` that changes with its status; watching it
/// is what makes a session's turn from working to waiting show within a couple of seconds.
@MainActor
final class BackgroundClaude: ObservableObject {
    static let shared = BackgroundClaude()

    @Published private(set) var sessions: [ClaudeSession] = []
    /// Sessions being answered, stopped or removed, so their buttons can show it and not be pressed twice.
    @Published private(set) var busy: Set<String> = []
    /// The last action on a session that failed, by session id. Kept here rather than in the view
    /// that started it, so it's still shown after a popover closes or for a context menu action.
    @Published var errors: [String: String] = [:]
    /// Starts under way, as "path\0prompt", so a second click while `claude --bg` is still
    /// starting (the first can take a while to start Claude Code's service) doesn't start the same thing twice.
    @Published private(set) var starting: Set<String> = []

    func isStarting(in path: String) -> Bool {
        starting.contains { $0.hasPrefix(path + "\0") }
    }

    /// Repository folders; only sessions in these show up and send notifications.
    var repoPaths: [String] = [] {
        didSet { if repoPaths != oldValue { reload() } }
    }

    private nonisolated static let jobsFolder = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/jobs")
    private nonisolated static let sessionsFolder = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/sessions")
    private var watcher: FileWatcher?
    private var sessionsWatcher: FileWatcher?
    /// Since when each session has been working, to tell long work from a quick answer (`SessionNotice`).
    private var workingSince: [String: Date] = [:]
    private var timer: Timer?
    private var activityTimer: Timer?
    private var isLoading = false
    private var needsReload = false
    /// Each session's state at the last load, to notice when one finishes or gets stuck.
    /// Holds every session, not only those in the repositories: one added later would otherwise
    /// notify about all its sessions that were waiting or had failed long ago.
    private var lastStates: [String: ClaudeSession.State] = [:]
    /// The agents read at least once (`CodingAgent.id`): an agent's first read notifies about nothing.
    private var loadedAgents: Set<String> = []
    /// Every agent's sessions as last read, in every folder, so one agent's read keeps the others'.
    private var lastLoaded: [ClaudeSession] = []
    private var codexTimer: Timer?
    private var codexTick = -1
    /// Whether a `codex` ran in a terminal at the last look, which makes the next look sooner.
    private var codexSeen = false
    private var isLoadingCodex = false
    private var askedForNotifications = false
    private let notifications = NotificationHandler()

    private init() {
        UNUserNotificationCenter.current().delegate = notifications
        // Sessions write their state files under ~/.claude/jobs as they go, so a change there is the
        // signal to look again. The timer catches what the watcher can't, like the folder appearing.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        timer?.tolerance = 10
        codexTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollCodex() }
        }
        codexTimer?.tolerance = 1
        reload()
    }

    func sessions(in path: String) -> [ClaudeSession] {
        sessions.filter { Self.isInside($0.cwd, path) }
    }

    private static func isInside(_ cwd: String, _ path: String) -> Bool {
        cwd == path || cwd.hasPrefix(path.hasSuffix("/") ? path : path + "/")
    }

    // MARK: Loading

    /// Loads the list again, at most every couple of seconds however often it's asked:
    /// a working session touches its files many times a second.
    func reload() {
        if isLoading {
            needsReload = true
            return
        }
        isLoading = true
        watchJobsFolder()
        Task {
            repeat {
                needsReload = false
                if let loaded = await Task.detached(operation: { Self.load() }).value {
                    apply(loaded, for: CodingAgents.claudeCode.id)
                }
                try? await Task.sleep(for: .seconds(2))
            } while needsReload
            isLoading = false
        }
    }

    /// While an interactive session works, its line (`activity`) is read again every few seconds from
    /// the end of its transcript. Only that: the list itself (`claude agents`) costs a process each
    /// time and changes only with a status, which its file in `~/.claude/sessions` already signals.
    /// Watching the transcripts instead would wake Bridge on every token a session writes.
    private func followActivity() {
        // Codex's sessions are read again on their own beat, activity included (`pollCodex`).
        let working = sessions.contains { $0.kind == .interactive && $0.agentId == CodingAgents.claudeCode.id && $0.state == .working }
        if working, activityTimer == nil {
            activityTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshActivity() }
            }
            activityTimer?.tolerance = 1
        } else if !working {
            activityTimer?.invalidate()
            activityTimer = nil
        }
    }

    private func refreshActivity() {
        let targets = sessions.filter { $0.kind == .interactive && $0.agentId == CodingAgents.claudeCode.id }.map { (id: $0.id, cwd: $0.cwd, sessionId: $0.sessionId) }
        Task {
            let read = await Task.detached {
                targets.map { (id: $0.id, line: SessionActivity.read(cwd: $0.cwd, sessionId: $0.sessionId)) }
            }.value
            var updated = sessions
            for entry in read {
                if let index = updated.firstIndex(where: { $0.id == entry.id }) { updated[index].activity = entry.line }
            }
            if updated != sessions { sessions = updated }
        }
    }

    /// The folders only exist once Claude Code has run a session of that kind, so this is tried on every load.
    private func watchJobsFolder() {
        if watcher == nil, FileManager.default.fileExists(atPath: Self.jobsFolder) {
            // Only the state files: a working session writes its timeline and temporary files many times
            // a second, and each load runs `claude agents`, which costs real CPU time.
            watcher = FileWatcher(path: Self.jobsFolder, matching: { $0.hasSuffix("/state.json") }) { [weak self] in
                Task { @MainActor in self?.reload() }
            }
        }
        if sessionsWatcher == nil, FileManager.default.fileExists(atPath: Self.sessionsFolder) {
            sessionsWatcher = FileWatcher(path: Self.sessionsFolder, matching: { $0.hasSuffix(".json") }) { [weak self] in
                Task { @MainActor in self?.reload() }
            }
        }
    }

    /// Codex's sessions are read on a beat of their own, as nothing on disk says when one changes state:
    /// every 3 s while a `codex` runs in a terminal (cheap: its app server answers in a few
    /// milliseconds), every 15 s otherwise, which is only a look at the process list.
    private func pollCodex() {
        codexTick += 1
        guard codexSeen || codexTick % 5 == 0, !repoPaths.isEmpty, !isLoadingCodex else { return }
        isLoadingCodex = true
        Task {
            let result = await Task.detached { CodexSessions.load() }.value
            isLoadingCodex = false
            codexSeen = !result.sessions.isEmpty
            var loaded = result.sessions
            // A daemon that didn't answer says nothing about what a session does: keep what was known.
            if !result.daemonAnswered {
                loaded = loaded.map { session in lastLoaded.first { $0.id == session.id } ?? session }
            }
            apply(loaded, for: CodexSessions.agentId)
        }
    }

    /// Takes in one agent's sessions, read on their own; the other agents' stay as last read.
    private func apply(_ agentSessions: [ClaudeSession], for agentId: String) {
        let loaded = lastLoaded.filter { $0.agentId != agentId } + agentSessions
        lastLoaded = loaded
        let mine = loaded
            .filter { session in repoPaths.contains { Self.isInside(session.cwd, $0) } }
            .sorted { ($0.urgency, $1.startedAt) < ($1.urgency, $0.startedAt) }
        // Sessions started from Terminal never go through `start`, which is where permission was asked for.
        if !mine.isEmpty, !askedForNotifications {
            askedForNotifications = true
            Notifier.requestPermission()
        }
        let now = Date()
        // Not on an agent's first read, so sessions that were already waiting don't all notify at launch.
        if loadedAgents.contains(agentId) {
            for session in mine where session.agentId == agentId && lastStates[session.id] != session.state {
                let worked = workingSince[session.id].map { now.timeIntervalSince($0) }
                let inFront = session.host.map { NSWorkspace.shared.frontmostApplication?.processIdentifier == $0.pid } ?? false
                if let notice = SessionNotice.of(kind: session.kind, from: lastStates[session.id], to: session.state,
                                                 workedFor: worked, hostInFront: inFront) {
                    notify(session, notice)
                }
            }
        }
        loadedAgents.insert(agentId)
        lastStates = Dictionary(loaded.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        var working: [String: Date] = [:]
        for session in loaded where session.state == .working { working[session.id] = workingSince[session.id] ?? now }
        workingSince = working
        if mine != sessions { sessions = mine }
        followActivity()
        let ids = Set(loaded.map(\.id))
        if errors.keys.contains(where: { !ids.contains($0) }) { errors = errors.filter { ids.contains($0.key) } }
        tidyUp(mine)
    }

    // MARK: Tidying up

    /// A finished session keeps an idle Claude process alive, which holds memory and keeps Claude Code's
    /// background service running. After this long it's stopped; answering it wakes it again.
    private static let stopIdleAfter: TimeInterval = 30 * 60
    /// Finished and failed sessions are removed (`claude rm`) after this long. Their conversations stay,
    /// so `claude --resume` still finds them. Blocked ones are left alone: they're waiting for an answer.
    private static let removeFinishedAfter: TimeInterval = 24 * 60 * 60
    /// Sessions already being tidied, so a slow `claude stop` isn't started again on the next load.
    private var tidying: Set<String> = []

    private func tidyUp(_ sessions: [ClaudeSession]) {
        let now = Date()
        // An interactive session belongs to its terminal: it's never stopped or removed from here.
        for session in sessions where session.kind == .background && !busy.contains(session.id) && !tidying.contains(session.id) {
            let age = now.timeIntervalSince(session.changedAt)
            let finished = [.done, .failed, .stopped].contains(session.state)
            if finished, age > Self.removeFinishedAfter {
                tidying.insert(session.id)
                // One that fails stays in `tidying`, so it isn't tried again on every load until Bridge restarts.
                Task {
                    if await remove(session) == nil { tidying.remove(session.id) }
                }
            } else if session.state == .done, session.isRunning, age > Self.stopIdleAfter {
                tidying.insert(session.id)
                Task {
                    if await stop(session) == nil { tidying.remove(session.id) }
                }
            }
        }
    }

    private func notify(_ session: ClaudeSession, _ notice: SessionNotice) {
        let repo = repoPaths.filter { Self.isInside(session.cwd, $0) }.max { $0.count < $1.count }
        let folder = ((repo ?? session.cwd) as NSString).lastPathComponent
        let body = session.summary.map { "\(folder): \($0)" } ?? folder
        let agent = session.agent.shortName
        let title = switch notice {
        case .needsYou: "\(agent) needs you: \(session.title)"
        case .done: "\(agent) is done: \(session.title)"
        case .failed: "\(agent) stopped with an error: \(session.title)"
        }
        Notifier.send(title: title, body: body, userInfo: ["claudeSession": session.id])
    }

    /// Brings an interactive session's conversation to the front: its terminal's tab or pane where the
    /// terminal can be told which (`TerminalApp.reveal`: Rex, Terminal, iTerm, WezTerm, kitty), otherwise
    /// the app. The terminal's own focus is what marks the pane: an outline Bridge drew around the
    /// whole window was tried, and it marked the window rather than the conversation in it.
    func showHost(of session: ClaudeSession) {
        guard let host = session.host, let app = NSRunningApplication(processIdentifier: host.pid) else { return }
        // Asked for while Bridge is still the active app, which macOS requires to hand activation on.
        app.activate()
        let terminal = Terminals.all.first { $0.bundleId == host.bundleId }
        guard let terminal, let pid = session.pid else { return }
        Task.detached { _ = terminal.reveal(TerminalProcess(pid: pid)) }
    }

    /// Blocking. Nil when the list couldn't be read, so a hiccup doesn't empty the panel.
    private nonisolated static func load() -> [ClaudeSession]? {
        guard let result = run(["agents", "--json", "--all"], in: NSHomeDirectory(), timeout: 15), result.succeeded,
              let list = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]] else { return nil }
        let bridge = ProcessInfo.processInfo.processIdentifier
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func text(_ value: Any?) -> String? {
            (value as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func json(_ path: String) -> [String: Any] {
            (try? Data(contentsOf: URL(fileURLWithPath: path)))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        return list.compactMap { entry in
            guard let sessionId = entry["sessionId"] as? String, let cwd = entry["cwd"] as? String else { return nil }
            let started = (entry["startedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast
            let pid = (entry["pid"] as? NSNumber)?.int32Value

            if entry["kind"] as? String == "interactive" {
                guard let pid else { return nil }
                // The session's own file, for its entry point and when its status last changed; optional.
                let file = json((sessionsFolder as NSString).appendingPathComponent("\(pid).json"))
                guard ClaudeSession.isListed(kind: "interactive", entrypoint: file["entrypoint"] as? String,
                                             parent: NativeProcess.bsdInfo(of: pid)?.parent, bridge: bridge) else { return nil }
                let changed = (file["statusUpdatedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
                return ClaudeSession(
                    id: "pid:\(pid)", kind: .interactive, sessionId: sessionId, cwd: cwd, name: text(entry["name"]),
                    state: ClaudeSession.state(kind: .interactive, state: nil,
                                               status: entry["status"] as? String ?? file["status"] as? String, isRunning: true),
                    host: SessionHost.of(pid), pid: pid, isRunning: true, startedAt: started, changedAt: max(changed ?? started, started),
                    activity: SessionActivity.read(cwd: cwd, sessionId: sessionId)
                )
            }

            guard entry["kind"] as? String == "background", let id = entry["id"] as? String else { return nil }
            let isRunning = pid != nil
            let details = json((jobsFolder as NSString).appendingPathComponent("\(id)/state.json"))
            // The latest of the two: a later touch only postpones tidying up, never brings it forward.
            let changed = [details["lastTerminalAt"], details["updatedAt"]].compactMap { ($0 as? String).flatMap(iso.date) }.max()
            return ClaudeSession(
                id: id, kind: .background, sessionId: sessionId, cwd: cwd, name: text(entry["name"]),
                state: ClaudeSession.state(kind: .background, state: entry["state"] as? String ?? details["state"] as? String,
                                           status: nil, isRunning: isRunning),
                isRunning: isRunning, startedAt: started, changedAt: max(changed ?? started, started),
                intent: text(details["intent"]), detail: text(details["detail"]), needs: text(details["needs"]),
                result: text((details["output"] as? [String: Any])?["result"])
            )
        }
    }

    // MARK: Actions

    /// Starts a session in `path`. Auto mode, so it gets on with the work and only stops for what's risky;
    /// Claude Code saves the flags with the session, so they apply again when it's resumed with an answer.
    /// Returns an error message.
    func start(_ prompt: String, in path: String) async -> String? {
        let key = path + "\0" + prompt
        guard !starting.contains(key) else { return nil }
        starting.insert(key)
        defer { starting.remove(key) }
        Notifier.requestPermission()
        var args = ["--bg", "--permission-mode", "auto"]
        if UserDefaults.standard.bool(forKey: DevWorkspace.agentBrowserKey) { args.append("--chrome") }
        // After `--`, so a prompt that starts with a dash isn't read as an option.
        let error = await runReportingError(args + ["--", prompt], in: path)
        reload()
        return error
    }

    /// Starts a session from a repository's row, where a failure shows: a folder Claude Code doesn't
    /// trust yet as the offer to trust it (`Repository.untrustedPrompt`), anything else as the row's error.
    /// Only a failure is set, so a start doesn't clear a git error still showing there.
    func start(_ prompt: String, in repo: Repository) async {
        guard let error = await start(prompt, in: repo.path) else { return }
        if Claude.isUntrustedWorkspace(error) { repo.untrustedPrompt = prompt } else { repo.error = error }
    }

    /// Marks the folder as trusted in Claude Code's config, as accepting its trust prompt would, then starts.
    func trustAndStart(_ prompt: String, in path: String) async -> String? {
        do {
            try Claude.trust(path)
        } catch {
            return "Couldn't mark the folder as trusted in Claude Code's config (\(error.localizedDescription)). Run `claude` in it once and accept the prompt."
        }
        return await start(prompt, in: path)
    }

    /// Sends an answer as the session's next message. Claude Code has no way to type into a session
    /// that's running in the background, so it's stopped and then resumed in the background with the
    /// answer; it keeps its id and conversation. Resuming one that's still running would start a copy
    /// instead, and stopping takes a moment, so this waits until it's gone. Returns an error message.
    func reply(_ text: String, to session: ClaudeSession) async -> String? {
        await perform(on: session) {
            Notifier.requestPermission()
            if session.isRunning {
                if let error = await runReportingError(["stop", session.id], in: session.cwd) { return error }
                // Only a list that was actually read and shows the session stopped will do: a failed
                // read, or giving up after the wait, would resume it while it runs and start a copy.
                var stopped = false
                for _ in 0..<20 {
                    if let list = await Task.detached(operation: { Self.load() }).value,
                       list.first(where: { $0.id == session.id })?.isRunning != true {
                        stopped = true
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                guard stopped else { return "The session didn't stop, so the answer wasn't sent. Try again in a moment." }
            }
            return await runReportingError(["--bg", "--resume", session.sessionId, "--", text], in: session.cwd)
        }
    }

    /// Starts a fresh session with a failed one's prompt, and takes the failed one off the list once that worked.
    func retry(_ session: ClaudeSession, prompt: String) async -> String? {
        await perform(on: session) {
            if let error = await start(prompt, in: session.cwd) { return error }
            if let error = await runReportingError(["rm", session.id], in: session.cwd) {
                return "Started again, but couldn't remove the failed session: \(error)"
            }
            sessions.removeAll { $0.id == session.id }
            return nil
        }
    }

    func stop(_ session: ClaudeSession) async -> String? {
        await perform(on: session) {
            await runReportingError(["stop", session.id], in: session.cwd)
        }
    }

    /// Takes the session off the list (`claude rm`). Its conversation is kept, so `claude --resume` still finds it.
    func remove(_ session: ClaudeSession) async -> String? {
        await perform(on: session) {
            if session.isRunning, let error = await runReportingError(["stop", session.id], in: session.cwd) { return error }
            if let error = await runReportingError(["rm", session.id], in: session.cwd) { return error }
            sessions.removeAll { $0.id == session.id }
            return nil
        }
    }

    /// One action at a time per session: removing one while an answer to it is under way would have the
    /// answer bring it back. The outcome goes to `errors`, where the row and the popover show it.
    private func perform(on session: ClaudeSession, _ action: () async -> String?) async -> String? {
        guard !busy.contains(session.id) else { return nil }
        busy.insert(session.id)
        errors[session.id] = nil
        let error = await action()
        busy.remove(session.id)
        errors[session.id] = error
        reload()
        return error
    }

    /// Opens the session in Terminal, where it can be followed and answered like any Claude session,
    /// permission prompts included.
    func openInTerminal(_ session: ClaudeSession) {
        DevWorkspace.runInTerminal("claude attach \(session.id)", in: session.cwd, kind: "claude-\(session.id)")
    }

    // MARK: Running the CLI

    private func runReportingError(_ args: [String], in directory: String) async -> String? {
        let result = await Task.detached { Self.run(args, in: directory, timeout: 60) }.value
        guard let result else { return "Couldn't find the claude command. Install Claude Code and run `claude` once to log in." }
        guard !result.succeeded else { return nil }
        let message = [result.stderr, result.stdout].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return message ?? (result.timedOut ? "claude timed out" : "claude failed (exit code \(result.status))")
    }

    /// Blocking. Nil when the claude command isn't installed.
    private nonisolated static func run(_ args: [String], in directory: String, timeout: TimeInterval) -> Subprocess.Result? {
        guard let executable = Claude.executable else { return nil }
        return Subprocess.run(executable, args, in: directory, environment: environment, timeout: timeout)
    }

    /// The user's PATH like git gets, without git's settings for Bridge's own status checks: the first
    /// `claude --bg` starts Claude Code's daemon, and the sessions it runs may inherit this environment.
    private nonisolated static let environment: [String: String] = {
        var env = Git.environment
        env["GIT_TERMINAL_PROMPT"] = nil
        env["GIT_OPTIONAL_LOCKS"] = nil
        return env
    }()
}

/// Clicking a notification about a session opens the panel on the Repos tab, where the session is.
/// Only opens it: toggling would close a panel that's already open.
private final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.userInfo["claudeSession"] != nil else { return }
        await MainActor.run {
            PanelState.shared.tab = .repos
            if PanelState.shared.window?.isVisible != true { MenuBarPanel.toggle() }
        }
    }

    /// Shown also while Bridge's window is in front, which otherwise swallows them.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
