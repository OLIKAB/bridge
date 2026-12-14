import Shared
import SwiftUI

/// Which coding agent Bridge's buttons start. Every agent Bridge knows is listed, the ones not found
/// marked as such: picking one of those makes the setup checklist offer to install it. "None" leaves
/// out everything that has to do with an agent, for someone who only wants git and servers.
///
/// `inMenu` is the same pick as the agent button's right-click menu, cut down to what's picked there
/// now and then: the installed agents, the one in use checked (also while on Automatic), and the rest
/// in an "Install another agent" submenu, as three lines of "(not installed)" crowded the ones that run.
/// Automatic and None stay in Settings.
struct AgentPicker: View {
    @ObservedObject private var status = AgentStatus.shared
    var inMenu = false

    var body: some View {
        if inMenu {
            let installed = CodingAgents.all.map(\.id).filter(status.installedAgents.contains)
            let others = CodingAgents.all.map(\.id).filter { !status.installedAgents.contains($0) }
            Picker("Coding agent", selection: inUse) { items(installed, marked: false) }
                .pickerStyle(.inline)
                .labelsHidden()
            if !others.isEmpty {
                Menu("Install another agent") {
                    Picker("Coding agent", selection: inUse) { items(others, marked: false) }
                        .pickerStyle(.inline)
                        .labelsHidden()
                }
            }
        } else {
            Picker("Coding agent", selection: $status.agentChoice) {
                Text("Automatic (\(status.automaticAgentName))").tag(CodingAgents.automatic)
                Divider()
                items(CodingAgents.all.map(\.id), marked: true)
                Divider()
                Text("None").tag(CodingAgents.none)
            }
        }
    }

    /// The agent the buttons start, so Automatic shows as the agent it picked.
    private var inUse: Binding<String> {
        Binding(get: { status.agentChoice == CodingAgents.automatic ? status.info.id : status.agentChoice },
                set: { status.agentChoice = $0 })
    }

    /// A line per agent with its logo; `marked` adds "(not installed)" to the ones not found.
    private func items(_ ids: [String], marked: Bool) -> some View {
        ForEach(ids, id: \.self) { id in
            let agent = CodingAgents.agent(id: id)
            let name = agent?.name ?? id
            PickerItem(marked && !status.installedAgents.contains(id) ? "\(name) (not installed)" : name, icon: agent.map { menuSized($0.logo) })
                .tag(id)
        }
    }
}

/// Where the agent opens: a terminal, or an editor whose extension takes the agent (VS Code with
/// Claude Code's, `AgentEditors`). Opening the agent is what this pick is mostly for, so it's named
/// for it. Shells and scripts (dev servers' installs, logging in) always need a terminal: the picked
/// one, or the first installed while an editor is picked. Only installed ones can be picked; a picked
/// one that has been removed since falls back to Automatic's.
struct TerminalPicker: View {
    @ObservedObject private var status = AgentStatus.shared

    static var title: String { "Open \(AgentStatus.shared.info.name) in" }

    var body: some View {
        Picker(Self.title, selection: $status.terminalChoice) {
            Text("Automatic (\(status.automaticTerminalName))").tag(CodingAgents.automatic)
            Divider()
            ForEach(status.installedTerminals, id: \.self) { id in
                let terminal = Terminals.all.first { $0.id == id }
                PickerItem(terminal?.name ?? id, icon: terminal.flatMap { AppIcon.menu(bundleId: $0.bundleId) }).tag(id)
            }
            if !status.agentEditors.isEmpty {
                Divider()
                ForEach(status.agentEditors, id: \.self) { id in
                    let editor = AgentEditors.all.first { $0.id == id }
                    PickerItem(editor?.name ?? id, icon: editor.flatMap { AppIcon.menu(bundleId: $0.bundleId) }).tag(id)
                }
            }
            // An editor picked before its extension or the agent changed: still shown, so the picker
            // isn't blank, while the agent opens in Automatic's terminal.
            if let editor = AgentEditors.all.first(where: { $0.id == status.terminalChoice }), !status.agentEditors.contains(editor.id) {
                Text("\(editor.name) (needs Claude Code's extension)").tag(editor.id)
            }
        }
    }
}

/// A picker's line for an app or agent: its icon before the name, as in "Open in" menus (`AppIcon`).
/// "Automatic" and "None" stay text, as they aren't one app.
private struct PickerItem: View {
    let title: String
    let icon: NSImage?

    init(_ title: String, icon: NSImage?) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        if let icon {
            Label { Text(verbatim: title) } icon: { Image(nsImage: icon) }
        } else {
            Text(verbatim: title)
        }
    }
}

/// An agent's logo (a template image of any size) at a menu item's 16 pt, without resizing the shared copy.
@MainActor private func menuSized(_ image: NSImage) -> NSImage {
    let copy = image.copy() as! NSImage
    copy.size = NSSize(width: 16, height: 16)
    return copy
}

/// Every setting of Bridge on one page of the panel (`PanelPage.settings`), from the ⋯ menu on
/// either tab and from the main window. They used to be spread over the Repos tab's gear menu (about
/// twenty lines, the picks hidden in submenus), the Servers tab's and a separate setup page; the gear
/// menus now keep only what's used often in their tab (fetch or refresh, sorting and filters).
///
/// It's also what a new user sees first (`isFirstRun`), with a line saying what it's for and Done.
/// The checklist of what's missing on the machine shows then, and later only while something is
/// missing, so a set-up Mac doesn't get a page of green ticks.
struct SettingsPage: View {
    @ObservedObject var store: RepoStore
    var isFirstRun = false
    let done: () -> Void
    @ObservedObject private var agent = AgentStatus.shared
    @ObservedObject private var update = AppUpdate.shared
    @ObservedObject private var usagePing = UsagePing.shared
    @ObservedObject private var check = SetupCheck.shared
    @ObservedObject private var accounts = GitHubAccounts.shared

    var body: some View {
        MenuPanelList(maxHeight: 560) {
            VStack(alignment: .leading, spacing: 14) {
                if isFirstRun {
                    Text("Bridge works with the tools you already use. Check what's missing and pick your agent, then find your repositories.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    // First: what's missing decides whether anything else works, and a new user reads
                    // from the top. Below a page of switches it went unseen.
                    section("Before you start", trailing: AnyView(SetupCheckAgainButton())) {
                        SetupCheckRows()
                    }
                }
                section("Coding agent") {
                    row("Agent") { AgentPicker() }
                    // Picking an agent that isn't there is asking for it, so the way to get it shows right
                    // under the pick. In "Needs attention" at the page's end it went unseen, and the check
                    // that would have put it there only ran again while that section showed.
                    // Not installed is known as soon as the pick is looked up (`AgentStatus`); waiting for the
                    // whole checklist (git, the GitHub login) kept the line away for seconds. A login that's
                    // missing only the checklist can tell.
                    if !isFirstRun, ![CodingAgents.none, CodingAgents.automatic].contains(agent.agentChoice), !agent.info.isInstalled {
                        agentFix("\(agent.info.name) isn't installed", isInstalled: false)
                    } else if !isFirstRun, agent.agentChoice != CodingAgents.none, agent.info.isInstalled,
                              case .missing(let detail) = check.claude {
                        agentFix(detail, isInstalled: true)
                    }
                    // The rest only later: a first look is for what has to be decided now, and a page of
                    // switches with good defaults only made it longer.
                    if !isFirstRun, agent.models != nil {
                        row("Model") { ModelPicker() }
                    } else if !isFirstRun, agent.info.isInstalled {
                        // Only an agent that says which models the account has gets a picker (Codex). Without
                        // this line, the picker missing for the others looked like something gone wrong.
                        row("Model") {
                            Text("Picked in \(agent.info.name)").foregroundStyle(.secondary)
                        }
                    }
                    if agent.info.isInstalled {
                        row("Opens in") { TerminalPicker() }
                    }
                    if !isFirstRun, agent.info.can(.skills) {
                        toggle("Show pinned skills on repositories", $store.showSkills)
                    }
                }
                if !isFirstRun, !accounts.logins.isEmpty {
                    section("GitHub accounts", trailing: AnyView(
                        Button("Add account…") {
                            DevWorkspace.runInTerminal("gh auth login --hostname github.com", in: NSHomeDirectory(), kind: "gh-login")
                        }
                        .controlSize(.small)
                    )) {
                        GitHubAccountRows()
                    }
                }
                if !isFirstRun {
                    section("Repositories and servers") {
                        toggle("Fetch every 10 minutes", $store.autoFetch)
                        if let ports = PortModel.shared {
                            ServerToggles(ports: ports)
                        }
                    }
                }
                section("Bridge") {
                    toggle("Launch at login", $store.launchAtLogin)
                    if !isFirstRun {
                        toggle("Shortcuts \(HotKey.repos.displayName) and \(HotKey.servers.displayName)", $store.hotKeyOn)
                        if store.hotKeyOn, let taken = HotKey.taken {
                            Text("\(taken) is taken by another app, so it doesn't open Bridge.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        row("Check for updates") {
                            HStack(spacing: 8) {
                                Button("Check now") {
                                    // The answer comes in the status line, where a notice left standing would hide it.
                                    PanelNotice.shared.message = nil
                                    update.check(byHand: true)
                                }
                                .controlSize(.small)
                                switchControl($update.isEnabled)
                            }
                        }
                    }
                    // Shown on the first look too: it's on unless turned off, so it's said before it's sent.
                    if UsagePing.endpoint != nil {
                        toggle("Send an anonymous daily count", $usagePing.isEnabled)
                    }
                }
                if !isFirstRun, hasMissing {
                    section("Needs attention", trailing: AnyView(SetupCheckAgainButton())) {
                        SetupCheckRows(includesAgent: false)
                    }
                }
                if isFirstRun {
                    // Where Bridge is from now on: someone new has only seen this page, opened for them.
                    Text(MenuBarHint.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    LicenseMenuItem().controlSize(.small)
                    Spacer()
                    if isFirstRun {
                        // On to the step everyone takes next, rather than back to an empty list.
                        Button("Find repositories", action: done)
                            .prominentButton()
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            agent.refresh()
            check.run()
            accounts.refresh()
        }
        // An account is added in a terminal; read gh's logins again when the user comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in accounts.refresh() }
        // Another agent picked: check that one. The checklist's rows do this too, but they aren't on
        // the page while nothing is missing.
        .onChange(of: agent.info) { check.run() }
    }

    /// Something the checklist would show a fix for; still checking counts as nothing missing, so the
    /// section doesn't flash in while the checks run. The agent's fix is under its picker.
    private var hasMissing: Bool {
        [check.git, check.identity, check.gitHub].contains(where: \.isMissing)
    }

    /// What's missing for the picked agent and the way to fix it, under its picker.
    private func agentFix(_ detail: String, isInstalled: Bool) -> some View {
        HStack(spacing: 8) {
            Text(detail).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            AgentSetupFix(isInstalled: isInstalled).controlSize(.small)
        }
    }

    /// A heading in the sidebar's style (sentence case, grey), the rows under it.
    private func section<Content: View>(_ title: String, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if let trailing { trailing }
            }
            content()
        }
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        SettingsRow(title: title, control: control())
    }

    private func toggle(_ title: String, _ isOn: Binding<Bool>) -> some View {
        SettingsRow(title: title) { switchControl(isOn) }
    }

    /// Shown first once, to a new user: someone who already has repositories in Bridge has set it up.
    static let shownKey = "setupShown"
}

/// A setting's name on the left and its control on the right, as in System Settings.
private struct SettingsRow<Control: View>: View {
    let title: String
    let control: Control

    init(title: String, control: Control) {
        self.title = title
        self.control = control
    }

    init(title: String, @ViewBuilder control: () -> Control) {
        self.init(title: title, control: control())
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 8)
            control
                .labelsHidden()
                .fixedSize()
        }
    }
}

/// A small switch with no label of its own: the row says what it is.
private func switchControl(_ isOn: Binding<Bool>) -> some View {
    Toggle("", isOn: isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
}

/// gh's GitHub accounts and the default one (what new repositories, clones and lists use). Which
/// account a repository uses is worked out from its owner, or picked in its right-click menu.
private struct GitHubAccountRows: View {
    @ObservedObject private var accounts = GitHubAccounts.shared

    var body: some View {
        ForEach(accounts.logins) { account in
            let isDefault = account.login == accounts.defaultLogin
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    GitHubAvatar(login: account.login)
                    Text(verbatim: account.login)
                    Spacer(minLength: 8)
                    if !account.works {
                        Text("Needs logging in again").font(.caption).foregroundStyle(.orange)
                    }
                    if accounts.hasSeveral {
                        if isDefault {
                            Text("Default").foregroundStyle(.secondary)
                        } else {
                            Button("Make default") { accounts.setDefault(account.login) }.controlSize(.small)
                        }
                    }
                    Button("Log out…") { accounts.logOut(account.login) }.controlSize(.small)
                }
            }
        }
        if accounts.hasSeveral {
            Text("Each repository uses the account its owner belongs to. Pick another in its right-click menu.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// An account's picture from GitHub, small and round; a person symbol until it loads, or offline.
struct GitHubAvatar: View {
    let login: String
    var size: CGFloat = 18

    var body: some View {
        AsyncImage(url: URL(string: "https://github.com/\(login).png?size=\(Int(size * 2))")) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: "person.crop.circle").resizable().foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// The Servers tab's settings, observing its model only here.
private struct ServerToggles: View {
    @ObservedObject var ports: PortModel

    var body: some View {
        SettingsRow(title: "Start servers in the background") { switchControl($ports.runInBackground) }
        SettingsRow(title: "Notify about new and stopped servers") { switchControl($ports.notificationsOn) }
    }
}
