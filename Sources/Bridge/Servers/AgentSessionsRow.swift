import Shared
import SwiftUI

/// A coding agent's sessions in the Servers tab, as one row: its logo and name, how many sessions,
/// and their memory together. They aren't servers (Claude Code listens on a port the system picks,
/// for its browser link), so a row each, alike but for that port, said nothing; they still use
/// memory, which is what this tab is looked at for. Opened by a click, like a server row, it lists
/// each session by the folder it runs in, with how long it has run, its memory and a stop button.
struct AgentSessionsRow: View {
    let agent: any CodingAgent
    let sessions: [ListeningProcess]
    /// Not observed, only used in actions (see `ProcessRow.model`).
    let model: PortModel
    let strain: UsageStrain
    @ObservedObject private var rowState: ExpandedServer.Row
    private var expansion: ExpandedServer { .shared }
    @State private var hovering = false

    init(agent: any CodingAgent, sessions: [ListeningProcess], model: PortModel) {
        self.agent = agent
        self.sessions = sessions
        self.model = model
        strain = sessions.reduce(into: UsageStrain()) { $0.formUnion(model.strain[$1.id] ?? []) }
        rowState = ExpandedServer.shared.row(Self.id(agent))
    }

    private static func id(_ agent: any CodingAgent) -> String { "agent:" + agent.id }
    private var isExpanded: Bool { rowState.isExpanded }

    /// Their usage added up, as one process for `UsageFigures`.
    private var total: ListeningProcess {
        let first = sessions[0]
        return ListeningProcess(
            pid: first.pid, name: first.name, ports: [], command: "", executable: first.executable, cwd: nil,
            projectRoot: nil, packageName: nil, framework: nil, uptime: nil,
            cpu: sessions.compactMap(\.cpu).reduce(0, +), memory: sessions.compactMap(\.memory).reduce(0, +))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ProcessMark(mark: .agent(agent))
                    Text(verbatim: agent.name)
                        .font(.system(.body, weight: .semibold))
                        .lineLimit(1)
                    Text(verbatim: sessions.count == 1 ? "1 session" : "\(String(sessions.count)) sessions")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    UsageFigures(process: total, strain: strain)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    // As in a server row: says the row opens, and turns when it has.
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .disclosureRotation(isExpanded)
                        .frame(width: 16, height: 22)
                        .fadesIn(hovering || isExpanded)
                }
                .fixedSize()
            }
            .frame(height: PanelRowMetrics.lineHeight)
            .contentShape(Rectangle())
            .onTapGesture { expansion.toggle(Self.id(agent)) }

            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(sessions) { session in
                        AgentSessionLine(session: session, model: model, strain: model.strain[session.id] ?? [])
                    }
                }
                .revealsGently()
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .panelHighlight(hovering || isExpanded, .quinary)
        .contentShape(Rectangle())
        .gesture(TapGesture().onEnded { expansion.toggle(Self.id(agent)) }, including: isExpanded ? .subviews : .all)
        .padding(.horizontal, 6)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(agent.name), \(sessions.count == 1 ? "1 session" : "\(sessions.count) sessions")")
    }
}

/// One session in an open agent row: the folder it runs in and how long it has run, its memory, and
/// under the pointer a stop button in the memory's place, as a server row's buttons take its badges'.
private struct AgentSessionLine: View {
    let session: ListeningProcess
    let model: PortModel
    let strain: UsageStrain
    @State private var hovering = false

    var body: some View {
        let identity = ProcessIdentity(session)
        HStack(spacing: 6) {
            Text(verbatim: identity.place ?? session.title)
                .lineLimit(1)
                .truncationMode(.middle)
            if let uptime = session.uptimeText {
                Text(verbatim: uptime)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            ZStack(alignment: .trailing) {
                HStack(spacing: 10) {
                    UsageFigures(process: session, strain: strain)
                }
                .font(.caption.monospacedDigit())
                .fadesIn(!hovering)
                IconButton(systemName: "stop.fill", help: "Stop this session", hoverTint: .red) {
                    model.stop(session)
                }
                .accessibilityLabel("Stop the session in \(identity.place ?? session.title)")
                .fadesIn(hovering)
            }
            .fixedSize()
        }
        .font(.callout)
        .frame(height: PanelRowMetrics.lineHeight)
        // In line with the agent's name above, past its logo.
        .padding(.leading, 20)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Stop") { model.stop(session) }
            Button("Force stop") { model.stop(session, force: true) }
            if let root = session.projectRoot, root != "/" {
                Divider()
                Menu("Open in") {
                    ForEach(Editor.installed) { editor in
                        AppMenuButton(editor.name, icon: editor.menuIcon) { editor.open(root) }
                    }
                }
            }
        }
    }
}
