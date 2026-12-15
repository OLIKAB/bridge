@testable import Bridge
import Foundation
import Testing

/// Which earlier conversations a repository's session list shows, and what each is called. A wrong
/// answer doesn't look broken: a conversation is just missing, or one from a sibling folder shows up.
@Suite struct SessionHistoryTests {
    @Test func foldersIncludeWorktreesAndSiblingsAreLeftToCwd() {
        let names = [
            "-Users-me-Projects-bridge",
            "-Users-me-Projects-bridge--claude-worktrees-fix",
            "-Users-me-Projects-bridge-website",
            "-Users-me-Projects-bridgework",
            "-Users-me-Projects",
        ]
        let found = SessionHistory.candidateFolders(for: "/Users/me/Projects/bridge", among: names)
        #expect(found == Array(names.prefix(3)))
    }

    @Test func summaryReadsNewestValuesFromTheEnd() {
        let tail = """
            {"type":"user","cwd":"/Users/me/Proj
            {"type":"ai-title","aiTitle":"Old title","sessionId":"a"}
            {"type":"user","cwd":"/Users/me/Projects/bridge","gitBranch":"main","entrypoint":"cli"}
            {"type":"last-prompt","lastPrompt":"first ask","sessionId":"a"}
            {"type":"ai-title","aiTitle":"New title","sessionId":"a"}
            {"type":"assistant","cwd":"/Users/me/Projects/bridge/.claude/worktrees/x","isSidechain":true}
            {"type":"last-prompt","lastPrompt":"latest ask","sessionId":"a"}
            """
        let summary = SessionHistory.summary(of: tail)
        #expect(summary.aiTitle == "New title")
        #expect(summary.lastPrompt == "latest ask")
        // A subagent's cwd isn't the conversation's.
        #expect(summary.cwd == "/Users/me/Projects/bridge")
        #expect(summary.branch == "main")
        #expect(summary.entrypoint == "cli")
    }

    @Test func customTitleWinsOverAiTitleAndPromptFillsIn() {
        let repo = "/Users/me/Projects/bridge"
        func session(_ summary: SessionHistory.Summary) -> PastSession? {
            SessionHistory.session(id: "a", summary: summary, in: repo, modified: .now, transcript: "/t")
        }
        var summary = SessionHistory.Summary(customTitle: "Mine", aiTitle: "Claude's", lastPrompt: "fix it", cwd: repo)
        #expect(session(summary)?.title == "Mine")
        #expect(session(summary)?.lastPrompt == "fix it")
        summary.customTitle = nil
        #expect(session(summary)?.title == "Claude's")
        summary.aiTitle = nil
        // The prompt becomes the title and isn't repeated under it.
        #expect(session(summary)?.title == "fix it")
        #expect(session(summary)?.lastPrompt == nil)
        summary.lastPrompt = nil
        #expect(session(summary) == nil)
    }

    @Test func leavesOutOtherFoldersAndScripts() {
        let repo = "/Users/me/Projects/bridge"
        func listed(cwd: String, entrypoint: String? = "cli") -> Bool {
            let summary = SessionHistory.Summary(aiTitle: "T", cwd: cwd, entrypoint: entrypoint)
            return SessionHistory.session(id: "a", summary: summary, in: repo, modified: .now, transcript: "/t") != nil
        }
        #expect(listed(cwd: repo))
        #expect(listed(cwd: repo + "/.claude/worktrees/fix"))
        #expect(!listed(cwd: repo + "-website"))
        #expect(!listed(cwd: "/Users/me/Projects"))
        #expect(!listed(cwd: repo, entrypoint: "sdk-cli"))
    }

    @Test func daysGroupNewestFirst() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 10))!
        func day(hoursAgo: Double) -> SessionHistoryDay {
            SessionHistoryDay.of(now.addingTimeInterval(-hoursAgo * 3600), now: now, calendar: calendar)
        }
        #expect(day(hoursAgo: 2) == .today)
        #expect(day(hoursAgo: 12) == .yesterday)
        #expect(day(hoursAgo: 24 * 4) == .thisWeek)
        #expect(day(hoursAgo: 24 * 10) == .earlier)
    }
}
