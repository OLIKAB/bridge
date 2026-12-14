import Foundation

/// What a Claude Code session is doing or last said, in a line, from the end of its transcript
/// (`~/.claude/projects/<folder>/<session id>.jsonl`, Claude Code's own and undocumented, so
/// anything that doesn't read as expected gives nothing rather than a wrong line).
///
/// A session's name says what it's about; this says where it is: the tool it's running ("Editing
/// Panel.swift"), the first line of its last answer, or the prompt it's working on. Without it a row
/// of sessions all read alike.
enum SessionActivity {
    /// How much of a transcript's end is read: enough for the last few entries, however long the
    /// session, as one entry can hold a whole file read.
    static let tailBytes = 96 * 1024

    /// The transcript of a session in `cwd`: Claude Code names the folder after the path with every
    /// character that isn't a letter or digit made a dash.
    static func transcriptPath(cwd: String, sessionId: String) -> String {
        let folder = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return (NSHomeDirectory() as NSString).appendingPathComponent(".claude/projects/\(folder)/\(sessionId).jsonl")
    }

    /// Blocking: reads the transcript's end.
    static func read(cwd: String, sessionId: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: transcriptPath(cwd: cwd, sessionId: sessionId)) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        return latest(in: String(decoding: data, as: UTF8.self))
    }

    /// The line for the newest entry that says something, going back from the end. The tail's first
    /// line is usually cut off; it doesn't read as JSON and is passed over like any other.
    static func latest(in tail: String) -> String? {
        for line in tail.split(separator: "\n").reversed() {
            guard let data = line.data(using: .utf8),
                  let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            // A subagent's own steps, and what Claude Code adds for itself (reminders, command output).
            if entry["isSidechain"] as? Bool == true || entry["isMeta"] as? Bool == true { continue }
            let message = entry["message"] as? [String: Any]
            switch entry["type"] as? String {
            case "assistant":
                guard let blocks = message?["content"] as? [[String: Any]] else { continue }
                for block in blocks.reversed() {
                    switch block["type"] as? String {
                    case "tool_use":
                        return describe(tool: block["name"] as? String ?? "", input: block["input"] as? [String: Any] ?? [:])
                    case "text":
                        if let text = firstLine(block["text"] as? String) { return text }
                    default:
                        continue
                    }
                }
            case "user":
                if let text = message?["content"] as? String {
                    if let prompt = prompt(text) { return prompt }
                } else if let blocks = message?["content"] as? [[String: Any]] {
                    // A tool's result: what ran is in the entry before it.
                    if blocks.contains(where: { $0["type"] as? String == "tool_result" }) { continue }
                    if let text = blocks.compactMap({ $0["text"] as? String }).last, let prompt = prompt(text) { return prompt }
                }
            default:
                continue
            }
        }
        return nil
    }

    /// The user's own words, not what Claude Code typed in for them (`<command-name>`, reminders).
    private static func prompt(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("<"), let line = firstLine(trimmed) else { return nil }
        return "› " + line
    }

    /// A tool call in words, short enough for a row.
    static func describe(tool: String, input: [String: Any]) -> String {
        func file(_ key: String = "file_path") -> String {
            ((input[key] as? String).map { ($0 as NSString).lastPathComponent }) ?? "a file"
        }
        switch tool {
        case "Bash":
            if let description = firstLine(input["description"] as? String) { return description }
            return program(in: input["command"] as? String).map { "Running \($0)" } ?? "Running a command"
        case "Edit", "MultiEdit": return "Editing \(file())"
        case "Write": return "Writing \(file())"
        case "NotebookEdit": return "Editing \(file("notebook_path"))"
        case "Read": return "Reading \(file())"
        case "Grep", "Glob": return "Searching the code"
        case "WebSearch", "WebFetch": return "Looking on the web"
        case "Task", "Agent":
            return firstLine(input["description"] as? String).map { "Agent: \($0)" } ?? "Running an agent"
        case "TodoWrite": return "Updating its plan"
        case "AskUserQuestion": return "Asking you a question"
        case "ExitPlanMode": return "Has a plan for you"
        default:
            // MCP tools are "mcp__server__tool".
            let name = tool.hasPrefix("mcp__") ? String(tool.split(separator: "_").last ?? "") : tool
            return name.isEmpty ? "Working" : "Using \(name)"
        }
    }

    /// What a command line runs, in a word or two ("swift test", "build.sh"): a whole command, with its
    /// paths, variables and pipes, read as noise in a row.
    static func program(in command: String?) -> String? {
        guard let command else { return nil }
        let words = command.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
            .drop { $0.contains("=") || $0 == "cd" }
        guard let first = words.first.map({ ($0 as NSString).lastPathComponent }), !first.isEmpty else { return nil }
        // A subcommand is worth saying ("git status"); a flag, path or the next command isn't.
        if let next = words.dropFirst().first, next.allSatisfy({ $0.isLetter || $0 == "-" }), !next.hasPrefix("-") {
            return "\(first) \(next)"
        }
        return first
    }

    /// The first line with words in it, without Markdown's marks at its start, at most 160 characters.
    static func firstLine(_ text: String?) -> String? {
        guard let text else { return nil }
        for raw in text.split(separator: "\n") {
            var line = raw.trimmingCharacters(in: .whitespaces)
            while let first = line.first, "#*>-`".contains(first) { line.removeFirst() }
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return String(line.prefix(160)) }
        }
        return nil
    }
}
