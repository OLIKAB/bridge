import Foundation
import Shared

/// Codex sessions open in a terminal, for a repository's row like Claude Code's (`ClaudeSession`,
/// `agentId` "codex").
///
/// Codex has no list command like `claude agents`, but since its shared app server (a daemon that
/// `codex` in a terminal runs its conversations in, unless started with `--no-daemon`) its documented
/// protocol says what each loaded conversation is doing: `thread/loaded/list` names them, and
/// `thread/read` gives each one's folder, name and status (`idle`, or `active` with the flags
/// `waitingOnApproval` and `waitingOnUserInput`). Bridge reaches the daemon through
/// `codex app-server proxy`, which passes bytes to its socket; the socket speaks WebSocket, so the
/// requests go in WebSocket frames (`CodexDaemonClient`).
///
/// What the protocol doesn't say is which terminal a conversation is open in, so the `codex` processes
/// are found too (libproc) and each is given the newest loaded conversation in its folder. A process
/// without one (nothing sent yet, or a daemon that didn't answer) shows as open at its prompt, which is
/// what claims least. Only conversations with a process show: the daemon keeps conversations from other
/// clients loaded too, which Bridge couldn't take the user to.
///
/// Nothing is asked of the daemon while no `codex` runs in a terminal, so Bridge never starts it or
/// keeps it busy for nothing.
enum CodexSessions {
    static let agentId = "codex"

    /// A `codex` process in a terminal.
    struct Process: Equatable {
        let pid: Int32
        let cwd: String
        let started: Date
        let executable: String
    }

    /// What `load` found: the sessions, and whether the daemon answered. When it didn't, every session
    /// is shown as open at its prompt, and the caller keeps what it knew of each before.
    struct Result {
        let sessions: [ClaudeSession]
        let daemonAnswered: Bool
    }

    /// Blocking. Empty, without asking the daemon, when no `codex` runs in a terminal.
    static func load() -> Result {
        let bridge = ProcessInfo.processInfo.processIdentifier
        let processes = terminalProcesses(excludingChildrenOf: bridge)
        guard let executable = processes.first?.executable else { return Result(sessions: [], daemonAnswered: true) }
        let threads = CodexDaemonClient.loadedThreads(executable: executable, timeout: 5)
        let pairs = match(processes, with: threads ?? [])
        let sessions = pairs.map { process, thread in
            session(for: process, thread: thread, host: SessionHost.of(process.pid))
        }
        return Result(sessions: sessions, daemonAnswered: threads != nil)
    }

    /// The `codex` processes that are a session in a terminal: not the daemon, not `codex exec` (Bridge's
    /// own commit messages run that way) and not its other commands.
    static func terminalProcesses(excludingChildrenOf bridge: Int32) -> [Process] {
        NativeProcess.allPids().compactMap { pid in
            guard NativeProcess.name(of: pid) == "codex",
                  let args = NativeProcess.arguments(of: pid), isTerminalSession(arguments: args),
                  let info = NativeProcess.bsdInfo(of: pid), info.parent != bridge,
                  let cwd = NativeProcess.workingDirectory(of: pid),
                  let executable = NativeProcess.executablePath(of: pid)
            else { return nil }
            return Process(pid: pid, cwd: folder(arguments: args, cwd: cwd), started: info.started, executable: executable)
        }
    }

    /// The commands of `codex --help` that aren't a conversation in the terminal. Anything else after
    /// `codex` is a flag, a first prompt, `resume` or `fork`.
    private static let otherCommands: Set<String> = [
        "exec", "e", "review", "login", "logout", "mcp", "mcp-server", "plugin", "app-server", "remote-control",
        "app", "completion", "update", "doctor", "sandbox", "debug", "queue", "archive", "delete",
        "migrate-rollouts", "migrate-nfs-db", "unarchive", "exec-server", "features", "help", "agents",
        "cloud", "apply", "a", "responses-api-proxy", "stdio-to-uds", "generate-ts", "proto",
    ]

    /// Options that take a value in the next argument, which isn't the command (`codex -m o3`).
    private static let optionsWithValue: Set<String> = [
        "-m", "--model", "-c", "--config", "-C", "--cd", "-p", "--profile", "-s", "--sandbox",
        "-a", "--ask-for-approval", "-i", "--image", "--enable", "--disable", "--remote",
        "--remote-auth-token-env", "--local-provider", "--add-dir",
    ]

    static func isTerminalSession(arguments: [String]) -> Bool {
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            if optionsWithValue.contains(argument) {
                index += 2
            } else if argument.hasPrefix("-") {
                index += 1
            } else {
                return !otherCommands.contains(argument)
            }
        }
        return true
    }

    /// The folder a session works in: `-C`/`--cd` when given, as the process's own folder is then where
    /// it was started from.
    static func folder(arguments: [String], cwd: String) -> String {
        for (index, argument) in arguments.enumerated() {
            if argument == "-C" || argument == "--cd", index + 1 < arguments.count {
                let path = arguments[index + 1]
                return path.hasPrefix("/") ? path : ((cwd as NSString).appendingPathComponent(path) as NSString).standardizingPath
            }
            if argument.hasPrefix("--cd=") {
                let path = String(argument.dropFirst(5))
                return path.hasPrefix("/") ? path : ((cwd as NSString).appendingPathComponent(path) as NSString).standardizingPath
            }
        }
        return cwd
    }

    /// Each process with the newest loaded conversation in its folder that no newer process took, or none.
    /// Sub-agents' conversations, ephemeral ones and `codex exec`'s are left out.
    static func match(_ processes: [Process], with threads: [[String: Any]]) -> [(Process, [String: Any]?)] {
        var left = threads.filter { thread in
            thread["ephemeral"] as? Bool != true
                && (thread["parentThreadId"] as? String) == nil
                && (thread["source"] as? String) != "exec"
        }
        .sorted { updated($0) > updated($1) }
        return processes.sorted { $0.started > $1.started }.map { process in
            guard let index = left.firstIndex(where: { ($0["cwd"] as? String) == process.cwd }) else { return (process, nil) }
            return (process, left.remove(at: index))
        }
    }

    private static func updated(_ thread: [String: Any]) -> Double {
        (thread["updatedAt"] as? NSNumber)?.doubleValue ?? 0
    }

    static func session(for process: Process, thread: [String: Any]?, host: SessionHost?) -> ClaudeSession {
        func text(_ key: String) -> String? {
            (thread?[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let updated = thread.map(Self.updated).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        let path = text("path")
        return ClaudeSession(
            id: "codex:\(process.pid)", kind: .interactive, sessionId: text("id") ?? "", cwd: process.cwd,
            name: text("name"), state: state(of: thread?["status"] as? [String: Any]),
            host: host, pid: process.pid, isRunning: true, startedAt: process.started,
            changedAt: max(updated ?? process.started, process.started),
            intent: text("preview"), activity: path.flatMap(CodexActivity.read(path:)),
            agentId: agentId, transcriptPath: path
        )
    }

    /// A conversation's state from its `ThreadStatus`. Without one (no conversation yet, or the daemon
    /// didn't answer) it's open at its prompt.
    static func state(of status: [String: Any]?) -> ClaudeSession.State {
        switch status?["type"] as? String {
        case "active":
            let flags = status?["activeFlags"] as? [String] ?? []
            return flags.contains("waitingOnApproval") || flags.contains("waitingOnUserInput") ? .blocked : .working
        case "systemError": return .failed
        default: return .idle
        }
    }
}

/// What a Codex session is doing or last said, from the end of its rollout file (the conversation as
/// Codex records it, `Thread.path`): the command it runs, the file it edits, its last answer or the
/// prompt it works on. Codex's own format, so what doesn't read as expected gives nothing.
enum CodexActivity {
    /// Blocking: reads the file's end.
    static func read(path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let tail = UInt64(SessionActivity.tailBytes)
        try? handle.seek(toOffset: size > tail ? size - tail : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        return latest(in: String(decoding: data, as: UTF8.self))
    }

    static func latest(in tail: String) -> String? {
        for line in tail.split(separator: "\n").reversed() {
            guard let data = line.data(using: .utf8),
                  let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = entry["payload"] as? [String: Any] else { continue }
            switch (entry["type"] as? String, payload["type"] as? String) {
            case ("response_item", "function_call"):
                let arguments = (payload["arguments"] as? String)
                    .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
                if let line = describe(function: payload["name"] as? String ?? "", arguments: arguments) { return line }
            case ("response_item", "custom_tool_call"):
                if payload["name"] as? String == "apply_patch" { return describe(patch: payload["input"] as? String ?? "") }
                if let name = payload["name"] as? String, !name.isEmpty { return "Using \(name)" }
            case ("response_item", "local_shell_call"):
                let command = (payload["action"] as? [String: Any])?["command"] as? [String]
                return running(command?.last)
            case ("response_item", "web_search_call"):
                return "Looking on the web"
            case ("response_item", "message"):
                guard payload["role"] as? String == "assistant" else { continue }
                let texts = (payload["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
                if let text = SessionActivity.firstLine(texts.joined(separator: "\n")) { return text }
            case ("event_msg", "user_message"):
                if let text = SessionActivity.firstLine(payload["message"] as? String) { return "› " + text }
            case ("event_msg", "error"):
                if let text = SessionActivity.firstLine(payload["message"] as? String) { return text }
            default:
                continue
            }
        }
        return nil
    }

    /// A tool call in words, or nil for one that only follows another (`write_stdin` polls a command
    /// that's already running, which the call before it says).
    static func describe(function name: String, arguments: [String: Any]) -> String? {
        switch name {
        case "exec_command", "shell", "container.exec", "shell_command":
            let command = arguments["cmd"] as? String
                ?? (arguments["command"] as? String)
                ?? (arguments["command"] as? [String])?.last
            return running(command)
        case "write_stdin": return nil
        case "update_plan": return "Updating its plan"
        case "view_image": return "Looking at an image"
        case "apply_patch": return describe(patch: arguments["input"] as? String ?? "")
        default:
            // MCP tools are "server__tool" or "mcp__server__tool".
            let tool = name.components(separatedBy: "__").last ?? name
            return tool.isEmpty ? "Working" : "Using \(tool)"
        }
    }

    private static func running(_ command: String?) -> String {
        SessionActivity.program(in: command).map { "Running \($0)" } ?? "Running a command"
    }

    /// The first file a patch touches: "Editing Panel.swift".
    static func describe(patch: String) -> String {
        for line in patch.split(separator: "\n") {
            for (marker, verb) in [("*** Update File: ", "Editing"), ("*** Add File: ", "Writing"), ("*** Delete File: ", "Deleting")]
            where line.hasPrefix(marker) {
                return "\(verb) \((String(line.dropFirst(marker.count)) as NSString).lastPathComponent)"
            }
        }
        return "Editing files"
    }
}

/// Asks Codex's shared app server which conversations are loaded and what each is doing. Through
/// `codex app-server proxy`, which connects to the daemon's socket and fails rather than starting
/// a daemon that isn't running. The socket speaks WebSocket (the proxy passes bytes as they are),
/// so this does the upgrade and frames the JSON-RPC messages itself: a client's frames are masked,
/// the server's aren't. Blocking, so never on Swift's shared threads.
enum CodexDaemonClient {
    /// The loaded conversations (`Thread` objects), or nil when the daemon couldn't be asked.
    static func loadedThreads(executable: String, timeout: TimeInterval) -> [[String: Any]]? {
        let process = Foundation.Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server", "proxy"]
        process.environment = Git.environment
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A write to a proxy that has already quit fails rather than raising SIGPIPE, which would end Bridge.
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
        let writer = input.fileHandleForWriting
        var reader = FrameReader(handle: output.fileHandleForReading)

        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let upgrade = "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
        guard (try? writer.write(contentsOf: Data(upgrade.utf8))) != nil,
              let head = reader.readHead(), head.hasPrefix("HTTP/1.1 101") else { return nil }

        func send(_ message: [String: Any]) -> Bool {
            guard let data = try? JSONSerialization.data(withJSONObject: message) else { return false }
            return (try? writer.write(contentsOf: WebSocketFrame.masked(text: data))) != nil
        }
        func answer(to id: Int) -> [String: Any]? {
            while let message = reader.nextMessage() {
                guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else { continue }
                // Notifications come in between.
                if (object["id"] as? NSNumber)?.intValue == id { return object }
            }
            return nil
        }

        guard send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "bridge", "version": "1"]]]),
              answer(to: 1)?["result"] != nil,
              send(["method": "initialized"]),
              send(["id": 2, "method": "thread/loaded/list", "params": [String: Any]()]),
              let loaded = (answer(to: 2)?["result"] as? [String: Any])?["data"] as? [String]
        else { return nil }
        // One `thread/read` each rather than `thread/list`, which only lists conversations saved to
        // disk: a session's conversation isn't until its first message.
        var threads: [[String: Any]] = []
        for (offset, id) in loaded.prefix(24).enumerated() {
            let request = 3 + offset
            guard send(["id": request, "method": "thread/read", "params": ["threadId": id]]),
                  let reply = answer(to: request) else { return nil }
            if let thread = (reply["result"] as? [String: Any])?["thread"] as? [String: Any] { threads.append(thread) }
        }
        return threads
    }

    /// Reads the HTTP answer to the upgrade, then WebSocket messages, from the proxy's output.
    private struct FrameReader {
        let handle: FileHandle
        var buffer = Data()

        /// False at the end of the output: the proxy quit, or the timeout stopped it.
        private mutating func fill() -> Bool {
            let chunk = handle.availableData
            buffer.append(chunk)
            return !chunk.isEmpty
        }

        mutating func readHead() -> String? {
            let end = Data("\r\n\r\n".utf8)
            while true {
                if let range = buffer.range(of: end) {
                    let head = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    return head
                }
                guard fill() else { return nil }
            }
        }

        /// The next text message, with its fragments joined; nil once the connection ends or closes.
        mutating func nextMessage() -> Data? {
            var message = Data()
            while true {
                let frame: WebSocketFrame.Parsed
                while true {
                    if let parsed = WebSocketFrame.parse(buffer) {
                        frame = parsed
                        buffer.removeSubrange(buffer.startIndex..<buffer.startIndex + parsed.length)
                        break
                    }
                    guard fill() else { return nil }
                }
                switch frame.opcode {
                case 0x1, 0x0:
                    message.append(frame.payload)
                    if frame.isFinal { return message }
                case 0x8:
                    return nil
                default:
                    // Ping, pong, binary: nothing this asks for.
                    continue
                }
            }
        }
    }
}

/// The few parts of WebSocket (RFC 6455) a short JSON-RPC exchange needs.
enum WebSocketFrame {
    struct Parsed: Equatable {
        let isFinal: Bool
        let opcode: UInt8
        let payload: Data
        /// The frame's whole length in the buffer, header included.
        let length: Int
    }

    /// A final text frame, masked, as a client has to send it.
    static func masked(text payload: Data, mask: [UInt8] = (0..<4).map { _ in UInt8.random(in: 0...255) }) -> Data {
        var frame = Data([0x81])
        switch payload.count {
        case ..<126:
            frame.append(0x80 | UInt8(payload.count))
        case ..<65536:
            frame.append(0x80 | 126)
            frame.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
        default:
            frame.append(0x80 | 127)
            frame.append(contentsOf: (0..<8).reversed().map { UInt8((UInt64(payload.count) >> (UInt64($0) * 8)) & 0xFF) })
        }
        frame.append(contentsOf: mask)
        frame.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        return frame
    }

    /// The frame at the start of `data`, or nil while it hasn't all arrived.
    static func parse(_ data: Data) -> Parsed? {
        let bytes = [UInt8](data.prefix(14))
        guard bytes.count >= 2 else { return nil }
        let isMasked = bytes[1] & 0x80 != 0
        var length = UInt64(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= 4 else { return nil }
            length = UInt64(bytes[2]) << 8 | UInt64(bytes[3])
            offset = 4
        } else if length == 127 {
            guard bytes.count >= 10 else { return nil }
            length = bytes[2..<10].reduce(0) { $0 << 8 | UInt64($1) }
            offset = 10
        }
        let maskStart = offset
        if isMasked { offset += 4 }
        guard UInt64(data.count) >= UInt64(offset) + length else { return nil }
        let start = data.startIndex + offset
        var payload = Data(data[start..<start + Int(length)])
        if isMasked {
            let mask = Array(data[data.startIndex + maskStart..<data.startIndex + maskStart + 4])
            payload = Data(payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        }
        return Parsed(isFinal: bytes[0] & 0x80 != 0, opcode: bytes[0] & 0x0F, payload: payload, length: offset + Int(length))
    }
}
