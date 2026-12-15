import Foundation

/// A Claude Code conversation in a repository, open or long finished, from its transcript.
struct PastSession: Identifiable, Equatable, Sendable {
    let sessionId: String
    /// The folder it ran in: the repository's own, a subfolder or a worktree.
    let cwd: String
    /// What the user named it (`/rename`), else the title Claude Code gave it, else its last prompt.
    let title: String
    /// The last thing the user typed in it, when that isn't already the title.
    let lastPrompt: String?
    let branch: String?
    /// When it was last written to: the transcript's modification date.
    let modified: Date
    let transcript: String

    var id: String { sessionId }

    /// The folder can be gone (a worktree removed after its work was merged): `claude --resume` looks the
    /// conversation up by the folder it's started in, so it can't be picked up from anywhere else.
    /// Looked up with the read, not by each row as it's drawn.
    var folderExists = true
}

/// Every Claude Code conversation in a repository, read from `~/.claude/projects`, where Claude Code
/// keeps one transcript per conversation for `cleanupPeriodDays` (30 by default). Claude Code has no
/// command that lists them (`claude agents` only has the open ones), and the format is its own and
/// undocumented, so anything that doesn't read as expected is left out rather than shown wrong.
///
/// Transcripts run to tens of megabytes, so only their end is read: Claude Code writes the title and
/// the last prompt again after each turn, so the end has them. Read when the page opens and cached by
/// size and date, not watched: watching would wake Bridge on every token.
enum SessionHistory {
    /// Enough for the last turn's title and prompt, however large one entry (a file read) is.
    static let tailBytes = 64 * 1024

    static var projectsFolder: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".claude/projects")
    }

    /// Claude Code's folder name for a path: every character that isn't a letter or digit made a dash.
    static func folderName(for path: String) -> String {
        String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// The transcript folders that can hold conversations in `repoPath`: its own and those of folders
    /// inside it (worktrees, subfolders), whose names go on after a dash. The name loses the difference
    /// between "/" and "-", so this also takes a sibling like `bridge-website`; each transcript's own
    /// `cwd` decides (`isInside`).
    static func candidateFolders(for repoPath: String, among names: [String]) -> [String] {
        let own = folderName(for: repoPath)
        return names.filter { $0 == own || $0.hasPrefix(own + "-") }
    }

    static func isInside(_ cwd: String, _ path: String) -> Bool {
        cwd == path || cwd.hasPrefix(path.hasSuffix("/") ? path : path + "/")
    }

    /// Whether Claude Code has a transcript folder for the repository itself: one look at the disk, cheap
    /// enough for the open row to decide whether to offer the list.
    static func mayHaveSessions(in repoPath: String) -> Bool {
        FileManager.default.fileExists(atPath: (projectsFolder as NSString).appendingPathComponent(folderName(for: repoPath)))
    }

    /// What a transcript's end says about the conversation.
    struct Summary: Equatable {
        var customTitle: String?
        var aiTitle: String?
        var lastPrompt: String?
        var cwd: String?
        var branch: String?
        var entrypoint: String?
    }

    /// Reads the newest of each from the end back. The first line is usually cut off and is skipped
    /// like anything else that isn't JSON.
    static func summary(of tail: String) -> Summary {
        var summary = Summary()
        for line in tail.split(separator: "\n").reversed() {
            guard let data = line.data(using: .utf8),
                  let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            func text(_ key: String) -> String? {
                (entry[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            }
            switch entry["type"] as? String {
            case "custom-title": summary.customTitle = summary.customTitle ?? text("customTitle") ?? text("title")
            case "ai-title": summary.aiTitle = summary.aiTitle ?? text("aiTitle")
            case "last-prompt": summary.lastPrompt = summary.lastPrompt ?? text("lastPrompt")
            default: break
            }
            // A subagent's steps carry the cwd it was given, not necessarily the conversation's.
            if entry["isSidechain"] as? Bool != true {
                summary.cwd = summary.cwd ?? text("cwd")
                summary.branch = summary.branch ?? text("gitBranch")
                summary.entrypoint = summary.entrypoint ?? text("entrypoint")
            }
        }
        return summary
    }

    /// The conversation as a row, or nil when it isn't one to list: not in the repository, run by a
    /// script (`claude -p` through the SDK), or with nothing in it to go by.
    static func session(id: String, summary: Summary, in repoPath: String, modified: Date, transcript: String) -> PastSession? {
        guard let cwd = summary.cwd, isInside(cwd, repoPath) else { return nil }
        if summary.entrypoint?.hasPrefix("sdk") == true { return nil }
        let prompt = summary.lastPrompt.flatMap { SessionActivity.firstLine($0) }
        guard let title = summary.customTitle ?? summary.aiTitle ?? prompt else { return nil }
        return PastSession(sessionId: id, cwd: cwd, title: title, lastPrompt: prompt == title ? nil : prompt,
                           branch: summary.branch == "HEAD" ? nil : summary.branch, modified: modified, transcript: transcript)
    }

    /// Blocking: every conversation in the repository, newest first.
    static func load(repoPath: String) -> [PastSession] {
        let fm = FileManager.default
        let root = projectsFolder
        let folders = candidateFolders(for: repoPath, among: (try? fm.contentsOfDirectory(atPath: root)) ?? [])
        var sessions: [PastSession] = []
        for folder in folders {
            let dir = (root as NSString).appendingPathComponent(folder)
            for file in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where file.hasSuffix(".jsonl") {
                let path = (dir as NSString).appendingPathComponent(file)
                guard let attributes = try? fm.attributesOfItem(atPath: path),
                      let modified = attributes[.modificationDate] as? Date,
                      let size = attributes[.size] as? UInt64 else { continue }
                let summary = cache.summary(at: path, size: size, modified: modified) { readSummary(path, size: size) }
                let id = String(file.dropLast(".jsonl".count))
                if var session = session(id: id, summary: summary, in: repoPath, modified: modified, transcript: path) {
                    session.folderExists = fm.fileExists(atPath: session.cwd)
                    sessions.append(session)
                }
            }
        }
        return sessions.sorted { $0.modified > $1.modified }
    }

    private static func readSummary(_ path: String, size: UInt64) -> Summary {
        guard let handle = FileHandle(forReadingAtPath: path) else { return Summary() }
        defer { try? handle.close() }
        try? handle.seek(toOffset: size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0)
        guard let data = try? handle.readToEnd() else { return Summary() }
        var summary = summary(of: String(decoding: data, as: UTF8.self))
        // A long last turn can push the conversation's own lines out of the end: the start has its folder.
        if summary.cwd == nil, size > UInt64(tailBytes) {
            try? handle.seek(toOffset: 0)
            if let head = try? handle.read(upToCount: tailBytes) {
                let start = self.summary(of: String(decoding: head, as: UTF8.self))
                summary.cwd = start.cwd
                summary.entrypoint = summary.entrypoint ?? start.entrypoint
                summary.branch = summary.branch ?? start.branch
            }
        }
        return summary
    }

    /// Summaries by transcript, kept while the file's size and date stay the same, so opening the list
    /// again only reads the conversations that went on since.
    private static let cache = SummaryCache()

    private final class SummaryCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (size: UInt64, modified: Date, summary: Summary)] = [:]

        func summary(at path: String, size: UInt64, modified: Date, read: () -> Summary) -> Summary {
            lock.lock()
            if let entry = entries[path], entry.size == size, entry.modified == modified {
                lock.unlock()
                return entry.summary
            }
            lock.unlock()
            let summary = read()
            lock.lock()
            entries[path] = (size, modified, summary)
            lock.unlock()
            return summary
        }
    }
}

/// The lists read so far, so the page opens on what was there last time and only brings it up to date
/// behind it. Read when a row offers the list (`prefetch`), so the first opening has it too: waiting for
/// the read left the page empty while it slid in and then grew the panel under the pointer.
@MainActor
final class SessionHistoryStore {
    static let shared = SessionHistoryStore()

    private(set) var cached: [String: [PastSession]] = [:]
    private var readAt: [String: Date] = [:]
    private var reading: [String: Task<[PastSession], Never>] = [:]

    /// Reads the list again, joining a read already under way.
    func load(_ repoPath: String) async -> [PastSession] {
        if let task = reading[repoPath] { return await task.value }
        let task = Task { await Git.offThread { SessionHistory.load(repoPath: repoPath) } }
        reading[repoPath] = task
        let sessions = await task.value
        reading[repoPath] = nil
        cached[repoPath] = sessions
        readAt[repoPath] = .now
        return sessions
    }

    /// Reads it ahead unless it was read in the last half minute.
    func prefetch(_ repoPath: String) {
        if reading[repoPath] != nil { return }
        if let at = readAt[repoPath], Date.now.timeIntervalSince(at) < 30 { return }
        Task { _ = await load(repoPath) }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
