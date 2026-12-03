@testable import Bridge
import Foundation
import Shared
import Testing

/// The status line's decisions. A wrong condition there doesn't look broken, the line is just missing,
/// so these pin down what should show for the usual cases.
@Suite struct StatusLineTests {
    static let claude = CodingAgents.claudeCode
    static let claudeInfo = AgentInfo(id: claude.id, name: claude.shortName, isInstalled: true, capabilities: claude.capabilities)

    /// Claude Code installed and checked, nothing else going on.
    static func checked(_ info: AgentInfo = claudeInfo) -> StatusLineState {
        StatusLineState(agent: info, updateAgentID: info.id, installedVersion: "2.1.332")
    }

    @Test func agentInfoCarriesTheAgentsID() {
        // The bug this guards against: `AgentUpdate` keeps the full name and `AgentInfo` the short one.
        #expect(Self.claude.name != Self.claude.shortName)
        #expect(Self.claudeInfo.id == Self.claude.id)
    }

    @Test func claudeCodeShowsUsageAtRest() {
        let state = Self.checked()
        #expect(state.tracksAgent)
        #expect(state.showsUsage)
        #expect(state.kind == .atRest)
    }

    @Test func usageInTheHeaderLeavesTheLineEmptyAtRest() {
        var state = Self.checked()
        state.usageInHeader = true
        #expect(state.showsUsage)
        #expect(!state.showsUsageInLine)
        #expect(state.kind == nil)
        state.agentNeedsUpdate = true
        #expect(state.kind == .atRest)
    }

    @Test func headerShowsTheScarcestWindow() {
        let later = Date().addingTimeInterval(3600)
        let session = AgentUsage.Window(name: "session", usedPercentage: 85, resetsAt: later)
        let week = AgentUsage.Window(name: "week", usedPercentage: 8, resetsAt: later)
        #expect(AgentUsage(windows: [session, week]).scarcest?.name == "session")
        #expect(AgentUsage(windows: [week]).scarcest?.name == "week")
        // A session window that has reset counts as full.
        let reset = AgentUsage.Window(name: "session", usedPercentage: 99, resetsAt: Date().addingTimeInterval(-60))
        #expect(AgentUsage(windows: [reset, week]).scarcest?.name == "week")
        // A tie goes to the longer window.
        let even = AgentUsage.Window(name: "session", usedPercentage: 8, resetsAt: later)
        #expect(AgentUsage(windows: [even, week]).scarcest?.name == "week")
        #expect(AgentUsage(windows: []).scarcest == nil)
    }

    @Test func readsClaudesRateLimitsFile() throws {
        let usage = try #require(AgentUsage.claude(["seven_day": ["used_percentage": 8, "resets_at": 1_796_490_000]]))
        #expect(usage.windows.map(\.name) == ["week"])
        #expect(usage.windows.first?.usedPercentage == 8)
    }

    @Test func readsCodexRateLimits() throws {
        let result: [String: Any] = ["rateLimits": [
            "primary": ["usedPercent": 89, "windowDurationMins": 300, "resetsAt": 1_777_821_743],
            "secondary": ["usedPercent": 29, "windowDurationMins": 10_080, "resetsAt": 1_778_325_359],
        ]]
        let usage = try #require(AgentUsage.codex(result))
        #expect(usage.windows.map(\.name) == ["session", "week"])
        #expect(usage.windows.map(\.usedPercentage) == [89, 29])
        #expect(AgentUsage.codex(["rateLimits": ["primary": NSNull(), "secondary": NSNull()]]) == nil)
    }

    @Test func readsCopilotPremiumRequests() throws {
        func answer(remaining: Double, entitlement: Int, unlimited: Bool = false) -> [String: Any] {
            ["quota_reset_date_utc": "2027-01-01T00:00:00.000Z",
             "quota_snapshots": ["premium_interactions": [
                 "percent_remaining": remaining, "entitlement": entitlement, "unlimited": unlimited,
             ]]]
        }
        let usage = try #require(AgentUsage.copilot(answer(remaining: 75, entitlement: 300)))
        #expect(usage.windows.first?.name == "month")
        #expect(usage.windows.first?.leftPercentage == 75)
        #expect(usage.windows.first?.resetsAt != nil)
        // A plan without premium requests, or with unlimited ones, has nothing to count down.
        #expect(AgentUsage.copilot(answer(remaining: 0, entitlement: 0)) == nil)
        #expect(AgentUsage.copilot(answer(remaining: 100, entitlement: 300, unlimited: true)) == nil)
    }

    @Test func newerClaudeCodeIsOffered() {
        var state = Self.checked()
        state.agentNeedsUpdate = true
        #expect(state.offersAgentUpdate)
        #expect(state.kind == .atRest)
    }

    @Test func nothingBeforeTheFirstCheck() {
        let state = StatusLineState(agent: Self.claudeInfo)
        #expect(!state.tracksAgent)
        #expect(state.kind == nil)
    }

    @Test func anotherAgentsFiguresAreIgnored() {
        var state = Self.checked()
        state.updateAgentID = CodingAgents.all.first { $0.id != Self.claude.id }?.id
        state.agentNeedsUpdate = true
        #expect(!state.tracksAgent)
        #expect(!state.offersAgentUpdate)
        #expect(state.kind == nil)
    }

    @Test func agentWithoutUsageShowsOnlyWithAnUpdate() throws {
        let agent = try #require(CodingAgents.all.first { $0.capabilities.contains(.selfUpdate) && !$0.capabilities.contains(.usage) })
        let info = AgentInfo(id: agent.id, name: agent.shortName, isInstalled: true, capabilities: agent.capabilities)
        var state = Self.checked(info)
        #expect(state.kind == nil)
        state.agentNeedsUpdate = true
        #expect(state.kind == .atRest)
    }

    @Test func agentNotInstalledShowsNothing() {
        var info = Self.claudeInfo
        info.isInstalled = false
        var state = Self.checked(info)
        state.agentNeedsUpdate = true
        #expect(state.kind == nil)
    }

    @Test func bridgeUpdateShowsWithoutAnAgent() {
        var info = Self.claudeInfo
        info.isInstalled = false
        var state = StatusLineState(agent: info)
        state.appOffered = true
        #expect(state.kind == .atRest)
    }

    @Test func orderPutsTheUsersLastClickFirst() {
        var state = Self.checked()
        state.agentProblem = true
        #expect(state.kind == .problem)
        state.agentUpdating = true
        #expect(state.kind == .agentUpdating)
        state.notice = "Added 3 repositories"
        #expect(state.kind == .notice("Added 3 repositories"))
        state.agentUpdateFailed = true
        #expect(state.kind == .agentFailed)
        state.appFailed = true
        #expect(state.kind == .appFailed)
        state.appUpToDate = true
        #expect(state.kind == .upToDate)
        state.removalPending = true
        #expect(state.kind == .removal)
        state.appInstalling = true
        #expect(state.kind == .installing)
    }
}

@Suite struct AgentUpdateTests {
    @Test func comparesVersionsPartByPart() {
        #expect(AgentUpdate.isNewer("2.1.333", than: "2.1.332"))
        #expect(AgentUpdate.isNewer("2.10.0", than: "2.9.9"))
        #expect(!AgentUpdate.isNewer("2.1.332", than: "2.1.332"))
        #expect(!AgentUpdate.isNewer("2.1", than: "2.1.0"))
    }

    @Test func needsUpdate() {
        #expect(AgentUpdate.needsUpdate(installed: "2.1.332", latest: "2.1.333", canUpdate: true, unavailable: nil))
        #expect(!AgentUpdate.needsUpdate(installed: "2.1.332", latest: "2.1.333", canUpdate: false, unavailable: nil))
        #expect(!AgentUpdate.needsUpdate(installed: "2.1.332", latest: "2.1.333", canUpdate: true, unavailable: "2.1.333"))
        #expect(!AgentUpdate.needsUpdate(installed: nil, latest: "2.1.333", canUpdate: true, unavailable: nil))
    }

    @Test func readsTheInstallerFromThePath() {
        if case let .cask(name) = AgentUpdate.Installation(of: "/opt/homebrew/Caskroom/claude-code@latest/2.1.332/claude") {
            #expect(name == "claude-code@latest")
        } else {
            Issue.record("A Caskroom path is a cask")
        }
    }
}
