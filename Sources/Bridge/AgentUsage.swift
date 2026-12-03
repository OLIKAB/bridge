import Foundation
import Shared

/// How much of the plan's usage limits is left for an agent, from wherever that agent makes it known
/// without Bridge reading its login. Agents with `.usage`:
///
/// - Claude Code: there is no command that prints it, and the usage API needs Claude Code's login from
///   the keychain. Instead Claude Code's status line script (`~/.claude/statusline.sh`) is given the
///   limits with every update and saves them to `~/.claude/rate-limits.json`, so the numbers are as
///   fresh as the last session.
/// - Codex: its app server (`codex app-server`, JSON-RPC over stdio, documented by OpenAI) answers
///   `account/rateLimits/read` with the same two windows, five hours and a week, using Codex's own login.
/// - Copilot CLI: GitHub's `copilot_internal/user`, through `gh api` and the GitHub CLI's login: the
///   monthly premium requests left. It's the endpoint Copilot's own editors read, but not a documented
///   API, so a change on GitHub's side shows as no number, never as a wrong one.
///
/// Gemini CLI keeps its quota behind an internal Google API that needs Gemini's own OAuth token, and
/// Cursor's CLI shows usage only on its web dashboard, so they don't get the capability.
struct AgentUsage: Equatable {
    struct Window: Equatable {
        /// "session", "week" or "month", as the header and its menu call it.
        let name: String
        let usedPercentage: Double
        let resetsAt: Date?

        /// Once the window has reset, nothing of the new one has been used until a session says otherwise.
        var leftPercentage: Int {
            if let resetsAt, resetsAt < Date() { return 100 }
            return max(0, 100 - Int(usedPercentage.rounded()))
        }
    }

    /// Shortest first.
    let windows: [Window]

    /// The window with the least left, which is the one that stops work first, for the panel's header,
    /// where they don't all fit. The longer window on a tie, as it lasts longer.
    var scarcest: Window? {
        windows.reversed().min { $0.leftPercentage < $1.leftPercentage }
    }

    /// What a window is called, from how long it lasts: Claude's and Codex's five hours are a session.
    nonisolated static func windowName(minutes: Int) -> String {
        switch minutes {
        case ..<(24 * 60): "session"
        case ..<(8 * 24 * 60): "week"
        default: "month"
        }
    }

    // MARK: Reading each agent's answer

    /// `~/.claude/rate-limits.json`: `five_hour` and `seven_day`, each with `used_percentage` and
    /// `resets_at` in seconds.
    nonisolated static func claude(_ json: [String: Any]) -> AgentUsage? {
        func window(_ key: String, minutes: Int) -> Window? {
            guard let w = json[key] as? [String: Any],
                  let used = (w["used_percentage"] as? NSNumber)?.doubleValue
            else { return nil }
            let resets = (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return Window(name: windowName(minutes: minutes), usedPercentage: used, resetsAt: resets)
        }
        return make([window("five_hour", minutes: 300), window("seven_day", minutes: 10_080)])
    }

    /// The `result` of Codex's `account/rateLimits/read`: `rateLimits.primary` and `.secondary`, each
    /// with `usedPercent`, `windowDurationMins` and `resetsAt` in seconds.
    nonisolated static func codex(_ result: [String: Any]) -> AgentUsage? {
        guard let limits = result["rateLimits"] as? [String: Any] else { return nil }
        func window(_ key: String) -> Window? {
            guard let w = limits[key] as? [String: Any],
                  let used = (w["usedPercent"] as? NSNumber)?.doubleValue,
                  let minutes = (w["windowDurationMins"] as? NSNumber)?.intValue
            else { return nil }
            let resets = (w["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return Window(name: windowName(minutes: minutes), usedPercentage: used, resetsAt: resets)
        }
        return make([window("primary"), window("secondary")])
    }

    /// GitHub's `copilot_internal/user`: `quota_snapshots.premium_interactions` with `percent_remaining`,
    /// and `quota_reset_date_utc`. Nothing when the plan has no premium requests to count (none
    /// included, or unlimited), as "0% left" would then say something untrue.
    nonisolated static func copilot(_ json: [String: Any]) -> AgentUsage? {
        guard let premium = (json["quota_snapshots"] as? [String: Any])?["premium_interactions"] as? [String: Any],
              premium["unlimited"] as? Bool != true,
              ((premium["entitlement"] as? NSNumber)?.doubleValue ?? 0) > 0,
              let remaining = (premium["percent_remaining"] as? NSNumber)?.doubleValue
        else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let resets = (json["quota_reset_date_utc"] as? String).flatMap { formatter.date(from: $0) }
        return make([Window(name: "month", usedPercentage: 100 - remaining, resetsAt: resets)])
    }

    nonisolated private static func make(_ windows: [Window?]) -> AgentUsage? {
        let windows = windows.compactMap(\.self)
        return windows.isEmpty ? nil : AgentUsage(windows: windows)
    }

    // MARK: Asking

    nonisolated static let claudeFile = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/rate-limits.json")

    /// The usage of the agent with `id`, or nil when it has none to tell (not logged in, offline, a
    /// plan without limits).
    nonisolated static func load(for id: String) async -> AgentUsage? {
        switch id {
        case CodingAgents.claudeCode.id:
            guard let data = try? Data(contentsOf: claudeFile),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return nil }
            return claude(json)
        case "codex":
            guard let executable = CodingAgents.agent(id: id)?.executable(path: Git.environment["PATH"] ?? "") else { return nil }
            let result = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: askCodex(executable, timeout: 20))
                }
            }
            return result.flatMap(codex)
        case "copilot":
            let result = await HostCLI(host: GitHubHost()).run(["api", "copilot_internal/user"], timeout: 20)
            guard result.succeeded,
                  let json = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any]
            else { return nil }
            return copilot(json)
        default:
            return nil
        }
    }

    /// Starts Codex's app server, asks for the rate limits and stops it. Its input has to stay open
    /// until the answer comes: closed at once, the server quits before the backend has answered.
    /// Blocking, so never on Swift's shared threads.
    nonisolated private static func askCodex(_ executable: String, timeout: TimeInterval) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server"]
        process.environment = Git.environment
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A write to a server that has already quit fails rather than raising SIGPIPE, which would end Bridge.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch { return nil }
        let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: stop)
        defer {
            stop.cancel()
            if process.isRunning { process.terminate() }
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }

        let requests = [
            #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"bridge","version":"1"}}}"#,
            #"{"method":"initialized"}"#,
            #"{"id":2,"method":"account/rateLimits/read","params":{"excludeResetCreditDetails":true}}"#,
        ]
        guard (try? input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))) != nil
        else { return nil }

        // One JSON message per line; notifications come in between.
        var buffer = Data()
        let reader = output.fileHandleForReading
        while true {
            let chunk = reader.availableData
            // End of output: the server quit, or the timeout stopped it.
            if chunk.isEmpty { return nil }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      (message["id"] as? NSNumber)?.intValue == 2
                else { continue }
                return message["result"] as? [String: Any]
            }
        }
    }
}

/// The usage of the agent in use, for the panel's header and the main window's status line. Read when
/// the panel opens: Claude's file every time, as it's local; the others ask a server, at most every
/// two minutes. A failed read keeps the last numbers rather than blanking them for a dropped connection.
@MainActor
final class AgentUsageStore: ObservableObject {
    static let shared = AgentUsageStore()

    @Published private(set) var usage: AgentUsage?
    /// The agent `usage` is for (`CodingAgent.id`).
    @Published private(set) var agentID: String?

    private var lastRead: [String: Date] = [:]
    private var reading: Set<String> = []

    private init() {}

    /// The usage, if it's for the agent with `id`.
    func usage(for id: String) -> AgentUsage? { agentID == id ? usage : nil }

    func refresh(for agent: AgentInfo) {
        guard agent.can(.usage) else { return }
        let id = agent.id
        if agentID != id {
            agentID = id
            usage = nil
        }
        let interval: TimeInterval = id == CodingAgents.claudeCode.id ? 1 : 120
        if let last = lastRead[id], Date().timeIntervalSince(last) < interval { return }
        guard !reading.contains(id) else { return }
        lastRead[id] = Date()
        reading.insert(id)
        Task {
            let read = await AgentUsage.load(for: id)
            reading.remove(id)
            guard agentID == id else { return }
            if let read, read != usage { usage = read }
            // Claude's file gone means there's nothing to show; a server not answering doesn't.
            if read == nil, id == CodingAgents.claudeCode.id, usage != nil { usage = nil }
        }
    }
}
