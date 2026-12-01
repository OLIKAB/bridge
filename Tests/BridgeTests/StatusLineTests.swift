@testable import Bridge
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
