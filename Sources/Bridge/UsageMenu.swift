import AppKit
import Shared
import SwiftUI

/// The agent in use and its usage left, in the panel's header beside the tabs: the agent's logo and,
/// for an agent that reports it (`AgentUsage`), the window with the least left, coloured as it runs
/// low. Its menu has every window and when it resets, the check for an update that the status line's
/// logo used to do, and the agent picker, since the agent is what the numbers are about. Shown while an
/// agent is in use; with "None" picked in Settings there's nothing to show.
struct UsageMenu: View {
    @ObservedObject private var update = AgentUpdate.shared
    @ObservedObject private var agent = AgentStatus.shared
    @ObservedObject private var usages = AgentUsageStore.shared

    private var info: AgentInfo { agent.info }
    private var usage: AgentUsage? { info.can(.usage) ? usages.usage(for: info.id) : nil }
    /// "Claude Code", not the short "Claude" `AgentInfo` has.
    private var fullName: String { CodingAgents.agent(id: info.id)?.name ?? info.name }
    /// The version, when `AgentUpdate`'s figures are for this agent (compared by id, never by name).
    private var version: String? { update.checkedAgent == info.id ? update.installed : nil }
    private var title: String { [fullName, version].compactMap(\.self).joined(separator: " ") }

    /// What the logo alone says, as its tooltip: with a number beside it, it says what it is.
    private var help: String? {
        if !info.isInstalled { return "\(fullName) isn't installed" }
        return usage?.scarcest == nil ? title : nil
    }

    var body: some View {
        Group {
            // Also for an agent picked that isn't installed, so there's a way to install it or pick another.
            if agent.agentChoice != CodingAgents.none {
                PanelMenu(help: help) {
                    menuItems
                } icon: {
                    label
                }
            }
        }
        .readsAgentUsage()
    }

    private var label: some View {
        HStack(spacing: 5) {
            // The spinner in the logo's place while a check runs, so the label keeps its width.
            ZStack {
                Image(nsImage: Agent.current.logo)
                    .resizable()
                    .frame(width: 12, height: 12)
                    .opacity(update.isChecking ? 0 : info.isInstalled ? 1 : 0.4)
                if update.isChecking {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 12, height: 12)
            if let scarcest = usage?.scarcest {
                Text("\(scarcest.name) \(scarcest.leftPercentage)%")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(scarcest.style)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(usage?.scarcest.map { "\(fullName) usage: \($0.name) \($0.leftPercentage)% left" } ?? fullName)
    }

    @ViewBuilder
    private var menuItems: some View {
        if !info.isInstalled {
            Text("\(fullName) isn't installed")
            AgentSetupFix(isInstalled: false)
        } else {
            Text(title)
            if let usage {
                ForEach(usage.windows, id: \.name) { window in
                    Text(window.menuLine)
                }
            } else if info.can(.usage) {
                Text("No usage reported")
            }
            if info.can(.selfUpdate) {
                Divider()
                Button(update.isChecking ? "Checking for updates…" : "Check for \(fullName) updates") {
                    Task { await update.check() }
                }
                .disabled(update.isChecking)
            }
            // A submenu with the models the agent offers the account, when Bridge can ask it.
            if agent.models != nil {
                Divider()
                ModelPicker()
            }
        }
        Divider()
        Section("Coding agent") {
            AgentPicker(inMenu: true)
        }
    }
}

/// "session 77%  week 59%" left, set apart by room rather than a dot between them, in the main
/// window's status line. Turns orange under 20% and red under 5%.
struct UsageLeft: View {
    let usage: AgentUsage

    var body: some View {
        HStack(spacing: 10) {
            ForEach(usage.windows, id: \.name) { window in
                Text("\(window.name) \(window.leftPercentage)%")
                    .monospacedDigit()
                    .foregroundStyle(window.style)
            }
        }
    }
}

extension AgentUsage.Window {
    /// Grey, orange under 20% left and red under 5%: colour only once it needs attention.
    var style: AnyShapeStyle {
        let left = leftPercentage
        return left < 5 ? AnyShapeStyle(.red) : left < 20 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)
    }

    /// "Week: 92% left, resets Mon 09:00": the time alone within a day, the date past a week, nothing
    /// once it has reset.
    var menuLine: String {
        var line = "\(name.capitalized): \(leftPercentage)% left"
        if let resetsAt, resetsAt > Date() {
            let days = resetsAt.timeIntervalSinceNow / 86_400
            let style: Date.FormatStyle = days < 1 ? .dateTime.hour().minute()
                : days < 7 ? .dateTime.weekday(.abbreviated).hour().minute()
                : .dateTime.day().month(.abbreviated)
            line += ", resets \(resetsAt.formatted(style))"
        }
        return line
    }
}

extension View {
    /// Reads the agent's usage when the panel or window opens (`AgentUsageStore`, which keeps the
    /// servers from being asked too often). A switch of agent reads it too, from `AgentStatus`.
    func readsAgentUsage() -> some View {
        modifier(ReadsAgentUsage())
    }
}

private struct ReadsAgentUsage: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onAppear(perform: refresh)
            // The panel stays in memory while closed, so read again when it opens.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
    }

    private func refresh() {
        AgentUsageStore.shared.refresh(for: AgentStatus.shared.info)
    }
}
