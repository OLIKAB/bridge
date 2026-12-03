import Foundation

/// What the status line shows, worked out from plain values so it can be tested (`StatusLineTests`)
/// and reported by the debug hook ("dump"). `StatusLine` draws whatever `kind` says and nothing else,
/// so the order in its doc comment lives here and only here.
///
/// It's kept apart from the view because a condition that's wrong here doesn't look broken: the line
/// is just not there. Comparing the agent's names ("Claude Code" against "Claude") hid the usage and
/// every Claude Code update for several releases without anyone noticing.
struct StatusLineState: Equatable {
    enum Kind: Hashable {
        case installing, removal, upToDate, appFailed, agentFailed, notice(String), agentUpdating, problem, atRest
    }

    // Bridge's own update (`AppUpdate`).
    var appInstalling = false
    var appUpToDate = false
    var appFailed = false
    var appOffered = false

    var removalPending = false
    var notice: String?

    /// The agent in use (`AgentStatus.info`).
    var agent: AgentInfo
    /// The agent `AgentUpdate`'s figures are for (`CodingAgent.id`).
    var updateAgentID: String?
    var installedVersion: String?
    var agentNeedsUpdate = false
    var agentUpdateFailed = false
    var agentUpdating = false

    /// The agent's setup problem, counted only once there are repositories (the setup page deals with
    /// the agent before that).
    var agentProblem = false

    /// The usage is shown in the panel's header (`UsageMenu`), so the line has nothing to say at rest
    /// and goes away. The main window has no header for it and keeps it in the line.
    var usageInHeader = false

    /// The update's figures are for the agent in use, and it's one Bridge keeps up to date. Compared by
    /// id, never by name: the names differ between places (full and short).
    var tracksAgent: Bool {
        installedVersion != nil && updateAgentID == agent.id && agent.can(.selfUpdate)
    }

    /// Claude Code, whose usage makes the line worth showing at rest.
    var showsUsage: Bool { tracksAgent && agent.can(.usage) }

    /// The usage is in the line itself rather than in the header.
    var showsUsageInLine: Bool { showsUsage && !usageInHeader }

    var offersAgentUpdate: Bool { tracksAgent && agentNeedsUpdate }

    var kind: Kind? {
        if appInstalling { return .installing }
        if removalPending { return .removal }
        if appUpToDate { return .upToDate }
        if appFailed { return .appFailed }
        if agentUpdateFailed, tracksAgent { return .agentFailed }
        if let notice { return .notice(notice) }
        if agentUpdating, tracksAgent { return .agentUpdating }
        if agentProblem { return .problem }
        if showsUsageInLine || appOffered || offersAgentUpdate { return .atRest }
        return nil
    }

    /// From the objects the panel has, for `StatusLine` and the debug hook alike.
    @MainActor static func current(store: RepoStore, usageInHeader: Bool = false) -> StatusLineState {
        let app = AppUpdate.shared, removal = RepoRemoval.shared, update = AgentUpdate.shared, status = AgentStatus.shared
        var failed = false
        if app.offered != nil, case .failed = app.phase { failed = true }
        return StatusLineState(
            appInstalling: app.offered != nil && app.phase != .idle,
            appUpToDate: app.upToDate,
            appFailed: failed,
            appOffered: app.offered != nil,
            removalPending: removal.last != nil || removal.failure != nil,
            notice: PanelNotice.shared.message,
            agent: status.info,
            updateAgentID: update.checkedAgent,
            installedVersion: update.installed,
            agentNeedsUpdate: update.needsUpdate,
            agentUpdateFailed: update.error != nil,
            agentUpdating: update.isUpdating,
            agentProblem: status.shownProblem != nil && !store.repos.isEmpty,
            usageInHeader: usageInHeader
        )
    }

    /// One line for the debug hook's report, with the inputs that decide it.
    var summary: String {
        "kind: \(kind.map { "\($0)" } ?? "none"), agent: \(agent.id) (installed: \(agent.isInstalled)), "
            + "update for: \(updateAgentID ?? "none"), version: \(installedVersion ?? "none"), "
            + "tracksAgent: \(tracksAgent), showsUsage: \(showsUsage), usageInHeader: \(usageInHeader), offersAgentUpdate: \(offersAgentUpdate), "
            + "appOffered: \(appOffered)"
    }
}
