@testable import Bridge
import Foundation
import Shared
import Testing

/// Which Codex processes count as a session, which conversation each is given, its state and its line.
/// A mistake here doesn't look broken: a session is missing, shows another's state, or never needs you.
@Suite struct CodexSessionTests {
    @Test func statusesMapToStates() {
        #expect(CodexSessions.state(of: ["type": "active", "activeFlags": [String]()]) == .working)
        #expect(CodexSessions.state(of: ["type": "active", "activeFlags": ["waitingOnApproval"]]) == .blocked)
        #expect(CodexSessions.state(of: ["type": "active", "activeFlags": ["waitingOnUserInput"]]) == .blocked)
        #expect(CodexSessions.state(of: ["type": "idle"]) == .idle)
        #expect(CodexSessions.state(of: ["type": "systemError"]) == .failed)
        // No conversation yet, or a status Bridge doesn't know: open, which claims least.
        #expect(CodexSessions.state(of: nil) == .idle)
        #expect(CodexSessions.state(of: ["type": "somethingNew"]) == .idle)
    }

    @Test func onlyConversationsInTheTerminalCount() {
        #expect(CodexSessions.isTerminalSession(arguments: ["codex"]))
        #expect(CodexSessions.isTerminalSession(arguments: ["codex", "fix the failing test"]))
        #expect(CodexSessions.isTerminalSession(arguments: ["codex", "resume", "--last"]))
        #expect(CodexSessions.isTerminalSession(arguments: ["codex", "-m", "o3", "--no-alt-screen"]))
        // The value of an option isn't a command, even when it's a command's name.
        #expect(CodexSessions.isTerminalSession(arguments: ["codex", "-p", "exec"]))
        // Bridge's own commit messages, the daemon and the other commands.
        #expect(!CodexSessions.isTerminalSession(arguments: ["codex", "exec", "--ephemeral", "write it"]))
        #expect(!CodexSessions.isTerminalSession(arguments: ["codex", "-c", "x=1", "exec", "write it"]))
        #expect(!CodexSessions.isTerminalSession(arguments: ["codex", "app-server", "--listen", "unix://"]))
        #expect(!CodexSessions.isTerminalSession(arguments: ["codex", "app-server", "proxy"]))
        #expect(!CodexSessions.isTerminalSession(arguments: ["codex", "login"]))
    }

    @Test func folderFollowsTheCdOption() {
        #expect(CodexSessions.folder(arguments: ["codex"], cwd: "/a") == "/a")
        #expect(CodexSessions.folder(arguments: ["codex", "-C", "/b/c"], cwd: "/a") == "/b/c")
        #expect(CodexSessions.folder(arguments: ["codex", "--cd", "sub"], cwd: "/a") == "/a/sub")
        #expect(CodexSessions.folder(arguments: ["codex", "--cd=../d"], cwd: "/a/b") == "/a/d")
    }

    private func process(_ pid: Int32, _ cwd: String, started: TimeInterval) -> CodexSessions.Process {
        CodexSessions.Process(pid: pid, cwd: cwd, started: Date(timeIntervalSince1970: started), executable: "/bin/codex")
    }

    @Test func eachProcessGetsTheNewestConversationInItsFolder() {
        let processes = [process(1, "/repo", started: 100), process(2, "/repo", started: 200), process(3, "/other", started: 50)]
        let threads: [[String: Any]] = [
            ["id": "old", "cwd": "/repo", "updatedAt": 10],
            ["id": "new", "cwd": "/repo", "updatedAt": 30],
            ["id": "sub", "cwd": "/repo", "updatedAt": 99, "parentThreadId": "new"],
            ["id": "eph", "cwd": "/other", "updatedAt": 99, "ephemeral": true],
            ["id": "elsewhere", "cwd": "/nowhere", "updatedAt": 99],
        ]
        let matched = Dictionary(uniqueKeysWithValues: CodexSessions.match(processes, with: threads).map {
            ($0.0.pid, $0.1?["id"] as? String)
        })
        // The newest process takes the newest conversation; sub-agents and ephemeral ones aren't sessions.
        #expect(matched[2] == "new")
        #expect(matched[1] == "old")
        #expect(matched[3] == .some(nil))
    }

    @Test func sessionCarriesTheConversation() {
        let thread: [String: Any] = [
            "id": "019d", "name": "Fix the score bands", "preview": "after the last run", "updatedAt": 300,
            "status": ["type": "active", "activeFlags": ["waitingOnApproval"]],
        ]
        let session = CodexSessions.session(for: process(7, "/repo", started: 100), thread: thread, host: nil)
        #expect(session.id == "codex:7")
        #expect(session.agentId == "codex")
        #expect(session.kind == .interactive)
        #expect(session.sessionId == "019d")
        #expect(session.title == "Fix the score bands")
        #expect(session.state == .blocked)
        #expect(session.changedAt == Date(timeIntervalSince1970: 300))
        let open = CodexSessions.session(for: process(8, "/repo", started: 100), thread: nil, host: nil)
        #expect(open.state == .idle)
        #expect(open.title == "Codex")
    }

    private func line(_ type: String, _ payload: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["timestamp": "2026-05-03T10:22:18Z", "type": type, "payload": payload])
        return String(decoding: data, as: UTF8.self)
    }

    @Test func activityReadsTheRolloutsEnd() {
        let prompt = line("event_msg", ["type": "user_message", "message": "Fix the bands\nmore"])
        let command = line("response_item", ["type": "function_call", "name": "exec_command",
                                              "arguments": #"{"cmd":"swift test --filter X","workdir":"/a"}"#])
        let poll = line("response_item", ["type": "function_call", "name": "write_stdin", "arguments": #"{"session_id":1}"#])
        let patch = line("response_item", ["type": "custom_tool_call", "name": "apply_patch",
                                            "input": "*** Begin Patch\n*** Update File: /a/Sources/Panel.swift\n@@"])
        let answer = line("response_item", ["type": "message", "role": "assistant",
                                             "content": [["type": "output_text", "text": "**Done.** The plan is in place."]]])
        let instructions = line("response_item", ["type": "message", "role": "user",
                                                   "content": [["type": "input_text", "text": "# AGENTS.md instructions"]]])
        let tokens = line("event_msg", ["type": "token_count", "info": NSNull()])

        #expect(CodexActivity.latest(in: [prompt, tokens].joined(separator: "\n")) == "› Fix the bands")
        #expect(CodexActivity.latest(in: [prompt, command, poll, tokens].joined(separator: "\n")) == "Running swift test")
        #expect(CodexActivity.latest(in: [command, patch].joined(separator: "\n")) == "Editing Panel.swift")
        #expect(CodexActivity.latest(in: [patch, answer, tokens].joined(separator: "\n")) == "Done. The plan is in place.")
        // What Codex adds to the conversation for itself isn't the user's prompt.
        #expect(CodexActivity.latest(in: [answer, instructions].joined(separator: "\n")) == "Done. The plan is in place.")
        // The cut-off first line of a tail is passed over.
        #expect(CodexActivity.latest(in: "ype\":\"event_msg\"}\n" + prompt) == "› Fix the bands")
    }

    @Test func webSocketFramesRoundTrip() {
        let text = Data(#"{"id":1,"method":"initialize"}"#.utf8)
        let frame = WebSocketFrame.masked(text: text, mask: [1, 2, 3, 4])
        #expect(frame[0] == 0x81)
        #expect(frame[1] == 0x80 | UInt8(text.count))
        let parsed = WebSocketFrame.parse(frame)
        #expect(parsed == WebSocketFrame.Parsed(isFinal: true, opcode: 1, payload: text, length: frame.count))
        // Longer payloads take the 16-bit length.
        let long = Data(repeating: 0x61, count: 300)
        #expect(WebSocketFrame.parse(WebSocketFrame.masked(text: long))?.payload == long)
        // A frame that hasn't all arrived yet.
        #expect(WebSocketFrame.parse(frame.prefix(frame.count - 1)) == nil)
        // The server's frames aren't masked.
        let server = Data([0x81, 0x02, 0x7B, 0x7D])
        #expect(WebSocketFrame.parse(server)?.payload == Data("{}".utf8))
    }
}
