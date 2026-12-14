@testable import Bridge
import Foundation
import Shared
import Testing

/// Which Claude sessions show in a repository's row, in what state, and which change notifies.
/// A wrong answer here doesn't look broken: a session is just missing, or a notification never comes.
@Suite struct ClaudeSessionTests {
    @Test func interactiveStatusesMapToStates() {
        func state(_ status: String?) -> ClaudeSession.State {
            ClaudeSession.state(kind: .interactive, state: nil, status: status, isRunning: true)
        }
        #expect(state("busy") == .working)
        #expect(state("shell") == .working)
        #expect(state("idle") == .idle)
        #expect(state("waiting_for_permission") == .blocked)
        #expect(state("needs_input") == .blocked)
        // Unknown claims nothing: it doesn't light the knot or ask for attention.
        #expect(state("something_new") == .idle)
        #expect(state(nil) == .idle)
    }

    @Test func backgroundStatesAreUnchanged() {
        func state(_ raw: String?, running: Bool = true) -> ClaudeSession.State {
            ClaudeSession.state(kind: .background, state: raw, status: "idle", isRunning: running)
        }
        #expect(state("working") == .working)
        #expect(state("blocked") == .blocked)
        #expect(state("done") == .done)
        #expect(state("failed") == .failed)
        #expect(state(nil, running: false) == .stopped)
    }

    @Test func bridgesOwnPrintSessionsAreLeftOut() {
        let bridge: Int32 = 500
        #expect(ClaudeSession.isListed(kind: "interactive", entrypoint: "cli", parent: 400, bridge: bridge))
        #expect(!ClaudeSession.isListed(kind: "interactive", entrypoint: "sdk-cli", parent: 400, bridge: bridge))
        // Without its file, a child of Bridge is still one of Bridge's own `claude -p` runs.
        #expect(!ClaudeSession.isListed(kind: "interactive", entrypoint: nil, parent: bridge, bridge: bridge))
        #expect(ClaudeSession.isListed(kind: "background", entrypoint: nil, parent: bridge, bridge: bridge))
        #expect(!ClaudeSession.isListed(kind: "something", entrypoint: "cli", parent: 400, bridge: bridge))
    }

    /// A session's terminal pane is found from its environment, read past argv in KERN_PROCARGS2.
    @Test func readsAProcesssEnvironment() {
        let environment = NativeProcess.environment(of: getpid())
        #expect(environment?["PATH"] == ProcessInfo.processInfo.environment["PATH"])
    }

    @Test func activityComesFromTheTranscriptsEnd() {
        func line(_ object: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        let prompt = line(["type": "user", "message": ["content": "Fix the build"]])
        let thinking = line(["type": "assistant", "message": ["content": [["type": "thinking", "thinking": "…"]]]])
        let tool = line(["type": "assistant", "message": ["content": [
            ["type": "tool_use", "name": "Bash", "input": ["command": "swift test", "description": "Run the tests"]],
        ]]])
        let result = line(["type": "user", "message": ["content": [["type": "tool_result", "content": "ok"]]]])
        let answer = line(["type": "assistant", "message": ["content": [["type": "text", "text": "## Done\n\nAll **green**."]]]])
        let reminder = line(["type": "user", "isMeta": true, "message": ["content": "<system-reminder>x</system-reminder>"]])
        let subagent = line(["type": "assistant", "isSidechain": true, "message": ["content": [["type": "text", "text": "inner"]]]])

        // A cut-off first line is passed over.
        #expect(SessionActivity.latest(in: "ype\":\"assistant\n" + prompt) == "› Fix the build")
        #expect(SessionActivity.latest(in: [prompt, thinking].joined(separator: "\n")) == "› Fix the build")
        #expect(SessionActivity.latest(in: [prompt, tool, result].joined(separator: "\n")) == "Run the tests")
        #expect(SessionActivity.latest(in: [prompt, tool, result, answer, reminder, subagent].joined(separator: "\n")) == "Done")
        #expect(SessionActivity.latest(in: "") == nil)
    }

    @Test func toolsInWords() {
        #expect(SessionActivity.describe(tool: "Edit", input: ["file_path": "/a/b/Panel.swift"]) == "Editing Panel.swift")
        #expect(SessionActivity.describe(tool: "Bash", input: ["command": "ls -la\npwd"]) == "Running ls")
        #expect(SessionActivity.describe(tool: "Bash", input: ["command": "S=/tmp/x; swift test 2>&1"]) == "Running swift test")
        #expect(SessionActivity.describe(tool: "Bash", input: ["command": "./build.sh --install"]) == "Running build.sh")
        #expect(SessionActivity.describe(tool: "mcp__claude-in-chrome__navigate", input: [:]) == "Using navigate")
    }

    @Test func transcriptFolderIsThePathWithDashes() {
        #expect(SessionActivity.transcriptPath(cwd: "/Users/a/p/.claude/worktrees/x", sessionId: "s")
            .hasSuffix(".claude/projects/-Users-a-p--claude-worktrees-x/s.jsonl"))
    }

    @Test func placeNamesWorktreesAndSubfolders() {
        #expect(ClaudeSession.place(of: "/r/app", in: "/r/app") == nil)
        #expect(ClaudeSession.place(of: "/r/app/.claude/worktrees/ui/src", in: "/r/app") == "ui")
        #expect(ClaudeSession.place(of: "/r/app/frontend", in: "/r/app/") == "frontend")
        #expect(ClaudeSession.place(of: "/r/apple", in: "/r/app") == nil)
    }

    @Test func shortAges() {
        #expect(ClaudeSession.shortAge(20) == "now")
        #expect(ClaudeSession.shortAge(4 * 60 + 5) == "4 min")
        #expect(ClaudeSession.shortAge(2 * 3600) == "2 h")
        #expect(ClaudeSession.shortAge(3 * 86400) == "3 d")
    }

    @Test func backgroundNotices() {
        func notice(_ old: ClaudeSession.State?, _ new: ClaudeSession.State) -> SessionNotice? {
            SessionNotice.of(kind: .background, from: old, to: new, workedFor: nil, hostInFront: false)
        }
        #expect(notice(.working, .blocked) == .needsYou)
        #expect(notice(nil, .blocked) == .needsYou)
        #expect(notice(.working, .done) == .done)
        #expect(notice(nil, .done) == nil)
        #expect(notice(.working, .failed) == .failed)
        #expect(notice(nil, .working) == nil)
    }

    @Test func interactiveNotices() {
        func notice(_ old: ClaudeSession.State?, _ new: ClaudeSession.State, worked: TimeInterval? = nil,
                    inFront: Bool = false) -> SessionNotice? {
            SessionNotice.of(kind: .interactive, from: old, to: new, workedFor: worked, hostInFront: inFront)
        }
        #expect(notice(.working, .idle, worked: 120) == .done)
        // A quick answer is read where it was asked.
        #expect(notice(.working, .idle, worked: 10) == nil)
        #expect(notice(.working, .blocked) == .needsYou)
        // Nothing while its terminal is in front, or for a session seen for the first time.
        #expect(notice(.working, .blocked, inFront: true) == nil)
        #expect(notice(.working, .idle, worked: 120, inFront: true) == nil)
        #expect(notice(nil, .blocked) == nil)
        #expect(notice(.idle, .working) == nil)
    }
}
