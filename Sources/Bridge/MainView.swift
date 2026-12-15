import AppKit
import Shared
import SwiftUI

/// The narrowest each part of the main window can be. The window's minimum is the sum of what's shown,
/// so the content never overflows it: when it did (all the minimums added up to more than the window's
/// own), SwiftUI centered the content and cut it off on both sides.
enum MainLayout {
    static let sidebar: CGFloat = 190
    static let list: CGFloat = 240
    static let detail: CGFloat = 440
    /// The notes pane opens at this width (its ideal, not a smaller minimum), so this is the room it takes.
    static let notes: CGFloat = 260
    /// Without the sidebar or notes.
    static let minWidth = list + detail
    /// The top bar and the sidebar's strip: exactly the title bar's height with the compact toolbar
    /// (`MainWindow`), so they share its row with the traffic lights, centered on the same line, and
    /// what's below starts where the title bar ends. A 52 pt bar under the regular toolbar's 66 pt title
    /// bar left the panes below overlapping it, and each pane then took the overlap as extra inset.
    static let barHeight: CGFloat = 40
    /// The top line of each pane under the bars (Changes/History, the file over the diff, Notes): one
    /// height, so the lines under them run straight across the window. Each sized itself before, and
    /// the line under the tab switch sat 8 pt below the one under the file's name beside it.
    static let paneHeaderHeight: CGFloat = 44
    /// The line under that in the list (stage all, search commits): as tall in both tabs, so the line
    /// under it stays put when switching.
    static let listToolbarHeight: CGFloat = 40
    /// How far a pane's own content (headers, fields, the commit box) sits from its edges.
    static let paneInset: CGFloat = 12
    /// Where a window list's row content starts (`panelListRow`: a 6 pt inset and 8 pt padding), for
    /// anything above the rows that should line up with them.
    static let rowContentInset: CGFloat = 14

    /// The narrowest each shown pane may be in a window `width` wide. The window's own minimum keeps it
    /// wide enough when the user resizes it, but a resize from outside (System Events, window managers,
    /// tiling) skips that minimum; then the panes' minimums shrink in proportion so they still add up
    /// to no more than the window, and notes that don't fit stay closed.
    ///
    /// The panes beside the diff also get a widest size from the room that's left. The split view only
    /// shrinks its last pane when the window narrows and keeps the others as they were dragged, so a
    /// wide sidebar or list pushed the rest out of the window; capped, together they always fit, and
    /// the diff takes what remains.
    struct Widths {
        var sidebar: CGFloat
        var list: CGFloat
        var detail: CGFloat
        var notes: CGFloat?
        var sidebarMax: CGFloat
        var listMax: CGFloat
        var notesMax: CGFloat

        init(width: CGFloat, sidebar showsSidebar: Bool, notes wantsNotes: Bool) {
            let base = (showsSidebar ? MainLayout.sidebar : 0) + MainLayout.minWidth
            let showsNotes = wantsNotes && width >= base + MainLayout.notes
            let total = base + (showsNotes ? MainLayout.notes : 0)
            // A little under the window, so rounding and the split view's dividers still fit.
            let room = max(0, width - 12)
            let scale = min(1, room / total)
            sidebar = (MainLayout.sidebar * scale).rounded(.down)
            list = (MainLayout.list * scale).rounded(.down)
            detail = (MainLayout.detail * scale).rounded(.down)
            notes = showsNotes ? (MainLayout.notes * scale).rounded(.down) : nil
            // Shares of the room above the minimums; they add up to less than all of it, so the diff
            // always keeps at least its minimum.
            let slack = max(0, room - (showsSidebar ? sidebar : 0) - list - detail - (notes ?? 0))
            sidebarMax = min(380, sidebar + (slack * 0.3).rounded(.down))
            listMax = min(520, list + (slack * 0.3).rounded(.down))
            notesMax = min(520, (notes ?? 0) + (slack * 0.25).rounded(.down))
        }

        /// `preferred`, kept between a pane's narrowest and widest, for its ideal width.
        static func ideal(_ preferred: CGFloat, _ least: CGFloat, _ most: CGFloat) -> CGFloat {
            min(max(preferred, least), most)
        }
    }
}

extension EnvironmentValues {
    /// The narrowest the diff side of the main window may be now, for split views inside it (History's).
    @Entry var detailMinWidth: CGFloat = MainLayout.detail
}

/// The main window, laid out like GitHub Desktop: repository, branch and sync along the top,
/// changes or history on the left, and the diff on the right.
struct MainView: View {
    @ObservedObject var store: RepoStore
    /// The page shown in a sheet over the window: the panel's pages, from every menu and row in it.
    @State private var page: PanelPage?
    @AppStorage("showNotes") private var showNotes = false
    /// The sidebar as the user last chose with its button, or nil to follow the window's width
    /// (shown when there's room). Crossing that width hands it back to the automatic choice, like Mail.
    @State private var sidebarChoice: Bool?
    @State private var isNarrow = false
    @State private var windowWidth: CGFloat = 1400
    /// The Changes/History list's width as the split view has it now, so the top bar's first divider
    /// lines up with the split view's (`TopBar`).
    @State private var listWidth: CGFloat?

    private var notesWidth: CGFloat { showNotes && store.selected != nil ? MainLayout.notes : 0 }
    private var widths: MainLayout.Widths {
        .init(width: windowWidth, sidebar: showsSidebar && store.selected != nil, notes: showNotes)
    }
    /// Below this the sidebar hides by itself: the list and diff need the room more.
    private var sidebarThreshold: CGFloat { MainLayout.sidebar + MainLayout.minWidth + notesWidth + 120 }
    /// Without a repository the sidebar is all there is, at its usual widths.
    private var sidebarMin: CGFloat { store.selected == nil ? MainLayout.sidebar : widths.sidebar }
    private var sidebarMax: CGFloat { store.selected == nil ? 380 : widths.sidebarMax }
    /// Without a repository there's nothing but the sidebar to show.
    private var showsSidebar: Bool { store.selected == nil || (sidebarChoice ?? !isNarrow) }

    var body: some View {
        // The window's width, not the content's: measured on the content, a sidebar that made the content
        // too wide for the window kept the content wide enough for the sidebar to stay.
        GeometryReader { window in
            split
                .frame(width: window.size.width, height: window.size.height)
                // Up under the title bar, so the top bar and the sidebar's strip share the row with the
                // window's traffic lights. The reader passes its safe area on to what's inside, so the
                // reader ignoring it (below) wasn't enough: the bar sat under an empty title bar strip.
                .ignoresSafeArea(.container, edges: .top)
                .onChange(of: window.size.width, initial: true) { _, width in
                    windowWidth = width
                    let narrow = width < sidebarThreshold
                    guard narrow != isNarrow else { return }
                    isNarrow = narrow
                    sidebarChoice = nil
                }
        }
        // No minimum height here: the window has one for the user's resizes, and content taller than a
        // window squeezed from outside would be cut off at both ends, like too-wide content was.
        .onChange(of: minContentWidth, initial: true) { _, width in
            MainWindow.shared.requireContentWidth(width)
        }
        // Widened only for what the user switched on. When the sidebar hid by itself because something
        // outside made the window narrow, widening it again undid that resize.
        .onChange(of: showNotes) { _, shown in
            if shown { MainWindow.shared.requireContentWidth(minContentWidth, grow: true) }
        }
        .onChange(of: sidebarChoice) { _, choice in
            if choice == true { MainWindow.shared.requireContentWidth(minContentWidth, grow: true) }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background {
            // ⌘W closes the window, as in every Mac app. The window has no File menu to carry it
            // (Bridge is a menu bar app), so an invisible button does.
            Button("Close window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        // The panel's pages (New project, Clone, Find, Clean up, Settings, Start command) in a sheet, from
        // anything in the window that opens one (`openPage`).
        .windowPages($page, store: store)
    }

    private var split: some View {
        // A split view, so the sidebar's edge can be dragged like any Mac sidebar's; it was a fixed 230.
        HSplitView {
            if showsSidebar {
                RepoSidebar(store: store)
                    .frame(minWidth: sidebarMin, idealWidth: MainLayout.Widths.ideal(230, sidebarMin, sidebarMax), maxWidth: sidebarMax)
                    // Each pane of a split view is hosted on its own and gets the title bar's inset again.
                    .ignoresSafeArea(.container, edges: .top)
            }
            VStack(spacing: 0) {
                if let repo = store.selected {
                    // The panel's order: the prompt first, in the title bar's row with the traffic lights
                    // (as Safari's address field), then the repository's own line, by the changes it's about.
                    PromptBar(store: store, repo: repo, showsSidebar: Binding(get: { showsSidebar }, set: { sidebarChoice = $0 }))
                    Divider()
                    TopBar(repo: repo, branchWidth: repo.isMissing ? nil : listWidth)
                    Divider()
                    if repo.isMissing {
                        Placeholder(title: "Can't find \(repo.name)", detail: "\(repo.path) has been moved or deleted.", systemImage: "questionmark.folder") {
                            HStack {
                                Button("Locate…") { Task { repo.error = await store.locateWithPanel(repo) } }
                                Button("Remove from Bridge") { store.remove(repo) }
                            }
                            RepoNotices(repo: repo).padding(.top, 4).frame(maxWidth: 420)
                        }
                    } else {
                        // What the panel's open row has beside its commit field: what needs dealing
                        // with, pinned skills and notes, background sessions.
                        RepoActivity(store: store, repo: repo)
                        RepoView(repo: repo, widths: widths, listWidth: $listWidth)
                            // A new split view when notes come or go, for the same reason as the sidebar's below.
                            .id("\(repo.path)|\(widths.notes != nil)")
                    }
                } else {
                    // Says where Bridge lives: this window is what someone sees first when the menu bar
                    // item is hidden (behind the notch), and it never pointed at the menu bar.
                    Placeholder(title: "No repositories yet", detail: MenuBarHint.text, systemImage: "folder.badge.plus") {
                        // The panel's first steps; what they come to is said in the sidebar's status line.
                        NoRepositoriesActions(find: { page = .importRepos }, newProject: { page = .newProject },
                                              clone: { page = .clone },
                                              add: { Task { PanelNotice.shared.message = await store.addWithPanel() } })
                        SetupChecklist().padding(.top, 20)
                    }
                }
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        // A new split view whenever a pane comes or goes. The split view kept its panes' old widths when
        // one left while the window shrank (1400 → 900 hid the sidebar and notes at once), so the rest
        // stayed wider than the window until it was resized again.
        .id(showsSidebar)
    }

    private var minContentWidth: CGFloat {
        guard store.selected != nil else { return MainLayout.sidebar + 300 }
        return (showsSidebar ? MainLayout.sidebar : 0) + MainLayout.minWidth + notesWidth
    }
}

/// An empty state, drawn by the system's `ContentUnavailableView` so it looks like the empty states in
/// Apple's own apps: a large symbol, a title, a line of explanation where one is needed and the next step's buttons.
struct Placeholder<Actions: View>: View {
    let title: String
    var detail: String? = nil
    var systemImage = "tray"
    @ViewBuilder var actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            if let detail { Text(detail) }
        } actions: {
            actions
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Top bar

/// The empty parts of the bars in the title bar's row, acting as a title bar: a double-click does what
/// the user picked in System Settings › Desktop & Dock (zoom by default, or minimize), and a drag moves
/// the window. The bars lie over the title bar (`fullSizeContentView`) and took its clicks, so a
/// double-click there did nothing, unlike in every other Mac app. Put behind a bar's content, so its
/// buttons and fields still get their own clicks.
private struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AreaView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class AreaView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                Self.doubleClick(window)
            } else {
                window.performDrag(with: event)
            }
        }

        /// `AppleActionOnDoubleClick` holds the choice: "Maximize" (zoom, the default), "Fill" (zoom fills
        /// the screen too, as the window has no size of its own to zoom to), "Minimize" or "None".
        private static func doubleClick(_ window: NSWindow) {
            let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
            let action = global["AppleActionOnDoubleClick"] as? String
                ?? ((global["AppleMiniaturizeOnDoubleClick"] as? Bool) == true ? "Minimize" : "Maximize")
            switch action {
            case "Minimize": window.performMiniaturize(nil)
            case "None": break
            default: window.performZoom(nil)
            }
        }
    }
}

/// The title bar's row: the sidebar switch and the panel's prompt line (`ClaudeComposer`), sending to
/// this repository, with how the agent opens, "Open in", the terminal and send. Exactly the title bar's
/// height (`MainLayout.barHeight`), so it shares the row with the traffic lights.
private struct PromptBar: View {
    /// Not observed here; the prompt line observes it for its text.
    let store: RepoStore
    @ObservedObject var repo: Repository
    @Binding var showsSidebar: Bool
    @FocusState private var promptFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            // Shows or hides a pane: a switch, the panel's (`PanelToggleBar`), as every on/off is.
            PanelToggleBar([PanelToggleItem(systemImage: "sidebar.left", name: "Repositories\n⌃⌘S", isOn: $showsSidebar)])
                .controlSize(.regular)
                .fixedSize()
                .background {
                    // ⌃⌘S as in Finder and Mail; a segment can't carry a shortcut, so an invisible button does.
                    Button("Repositories") { showsSidebar.toggle() }
                        .keyboardShortcut("s", modifiers: [.control, .command])
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
                // Clear of the traffic lights, with the gap Finder leaves before its own sidebar button.
                // Without the sidebar the window's traffic lights sit on this bar.
                .padding(.leading, showsSidebar ? 0 : 76)
            if repo.isMissing {
                Spacer()
            } else {
                // ↑/↓ pick the repository above or below in the sidebar, as they pick a row in the panel.
                ClaudeComposer(store: store, isFocused: $promptFocused, folder: repo.path, moveSelection: moveSelection,
                               escape: { store.claudePrompt = "" })
            }
        }
        .padding(.horizontal, 10)
        .frame(height: MainLayout.barHeight)
        .background { TitleBarArea() }
        .background(.bar)
    }

    /// The repositories as the sidebar shows them, skipping folded groups.
    private func moveSelection(_ step: Int) {
        let groups = RepoGroups.shared
        let order = groups.sections(store.visibleRepos) { groups.group(ofRepo: $0.path) }
            .filter { $0.isOnly || !groups.isCollapsed($0.name, in: .repos) }
            .flatMap(\.items)
            .map(\.path)
        guard let index = order.firstIndex(of: repo.path) else { return }
        let next = order[min(max(index + step, 0), order.count - 1)]
        if next != repo.path {
            store.selectedPath = next
            store.selected?.markSeen()
        }
    }
}

/// The repository's own line, under the prompt: branch, sync and pull request, then the notes switch
/// and what's done with the repository (its app, the agent, its page on the host).
private struct TopBar: View {
    @ObservedObject var repo: Repository
    /// The list's width below, which the branch button takes, so the line after it continues the split
    /// view's divider, as in GitHub Desktop. A button that sized itself ended 10–20 pt off that line.
    var branchWidth: CGFloat?
    @State private var showBranches = false
    /// The background session form, from the agent button.
    @State private var popover: RepoPopover?
    @AppStorage("showNotes") private var showNotes = false
    @AppStorage(DevWorkspace.agentBrowserKey) private var agentWithBrowser = false
    @ObservedObject private var agent = AgentStatus.shared

    var body: some View {
        HStack(spacing: 0) {
            // ⌘B like GitHub Desktop's branch list.
            BarButton(icon: "arrow.triangle.branch", spokenCaption: "Current branch", title: repo.currentBranch, width: branchWidth) { showBranches.toggle() }
                .keyboardShortcut("b", modifiers: .command)
                .panelPopover(isPresented: $showBranches, arrowEdge: .bottom) {
                    BranchPicker(repo: repo) { showBranches = false }
                }
            Divider()
            SyncButton(repo: repo)
            Divider()
            if repo.pullRequest != nil || repo.canCreatePullRequest {
                PullRequestButton(repo: repo)
                Divider()
            }
            Spacer()
            // As the panel's prompt line: the switches in a tray of their own, then the buttons that do
            // something, each glass. One capsule of bare icons mixed the two, so a switch looked like a
            // button and a button like a switch.
            HStack(spacing: 8) {
                PanelToggleBar(toggleItems)
                    .controlSize(.regular)
                    .fixedSize()
                ServerControls(repo: repo)
                // "Open in" is on the prompt line below, beside the terminal (`ClaudeComposer`).
                if agent.info.isInstalled {
                    // The panel rows' button, ⌥-click for a background session included.
                    AgentButton(repo: repo, options: RepoRowOptions(
                        showSkills: false, hasPrompt: false, withChrome: agentWithBrowser && agent.info.can(.browser),
                        agent: agent.info, terminalName: agent.agentPlaceName
                    ), popover: $popover)
                }
                if let page = repo.webPage {
                    // The host's own mark (GitHub, GitLab) where that's where it goes; other hosts are just "the web".
                    if let host = repo.host {
                        IconButton(image: host.logo, help: "View on \(host.name)") {
                            NSWorkspace.shared.open(page)
                        }
                    } else {
                        IconButton(systemName: "safari", help: "View on the web") {
                            NSWorkspace.shared.open(page)
                        }
                    }
                }
            }
            .environment(\.iconButtonsAreGlass, true)
            .repoPopovers($popover, repo: repo)
            .padding(.horizontal, 10)
            // The icons keep their room; the wide buttons on the left give way first.
            .fixedSize()
            .layoutPriority(1)
        }
        .frame(height: MainLayout.barHeight)
        .background(.bar)
        // A failed git command is said under the bar (`RepoActivity`, `RepoNotices`), as in the panel's
        // row, rather than in an alert that stopped everything until dismissed.
    }

    /// The notes pane. How the agent opens (Chrome, the terminal's switches) is with the prompt above,
    /// as in the panel.
    private var toggleItems: [PanelToggleItem] {
        var items: [PanelToggleItem] = []
        items.append(PanelToggleItem(systemImage: "note.text", name: "Notes", isOn: $showNotes))
        return items
    }
}

/// Under the repository's line, what the panel's open row has besides its commit field, from the same
/// views: what needs dealing with (`RepoNotices`), pinned skills and notes (`ShortcutStrip`) and
/// background sessions (`ClaudeSessionList`). Only while there's any of it, so no empty band.
private struct RepoActivity: View {
    /// Not observed (it changes with every repository); read for the options and the prompt.
    let store: RepoStore
    @ObservedObject var repo: Repository
    @ObservedObject private var claude = BackgroundClaude.shared
    @ObservedObject private var agent = AgentStatus.shared
    @State private var popover: RepoPopover?

    var body: some View {
        let sessions = claude.sessions(in: repo.path)
        let options = RepoRowOptions(store: store, agent: agent, withPrompt: true)
        let showsStrip = (options.showsSkills && !repo.skills.isEmpty) || !repo.notes.isEmpty
        let hasNotices = repo.error != nil || repo.untrustedPrompt != nil || repo.needsAgentLogin
        let showsSessions = ClaudeSessionList.shows(sessions, repoPath: repo.path, agent: agent.info)
        if hasNotices || showsStrip || showsSessions {
            VStack(alignment: .leading, spacing: 8) {
                RepoNotices(repo: repo)
                if showsStrip {
                    ShortcutStrip(repo: repo, options: options, popover: $popover)
                }
                if showsSessions {
                    ClaudeSessionList(sessions: sessions, repoPath: repo.path,
                                      showsHistory: ClaudeSessionList.offersHistory(repoPath: repo.path, agent: agent.info))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .repoPopovers($popover, repo: repo, prompt: { store.pendingClaudePrompt })
            Divider()
        }
    }
}

/// A wide button in the top bar: a title with a small caption above it only when the caption tells
/// something (when it was last fetched, a draft); without one the title sits centered in the same height.
private struct BarButton: View {
    let icon: String
    var caption: String? = nil
    /// What VoiceOver says before the title when there's no caption to read ("Current branch, main").
    var spokenCaption: String? = nil
    let title: String
    var detail: String? = nil
    var isBusy = false
    var showsChevron = true
    /// A width to take exactly (the branch button's, lined up with the list below); otherwise 140–230.
    var width: CGFloat? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // Shrinks (the title truncates) rather than staying 230 wide, and in a very narrow window
            // shows only its icon: three of these at a fixed width pushed the icons at the bar's
            // trailing end out of the window. VoiceOver still reads the title.
            ViewThatFits(in: .horizontal) {
                // Below 140 the title is down to "…", which says less than the icon alone.
                if let width {
                    full.frame(width: width, height: MainLayout.barHeight)
                } else {
                    full.frame(minWidth: 140, idealWidth: 140, maxWidth: 230, minHeight: MainLayout.barHeight, maxHeight: MainLayout.barHeight)
                }
                glyph.frame(width: 44, height: MainLayout.barHeight)
            }
            .background(hovering ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Nothing to click while it's working; the spinner says why.
        .disabled(isBusy)
        .onHover { hovering = $0 }
        // Read as one control, "Current branch, main", rather than three bits of text.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([caption ?? spokenCaption, title, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }

    /// The symbol turns into the next one (`.replace.downUp`, as `IconButton`'s does) and gives way to the
    /// spinner by a fade, so a button whose step changes after a click shows it changing.
    private var glyph: some View {
        ZStack {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .contentTransition(.symbolEffect(.replace.downUp))
                .opacity(isBusy ? 0 : 1)
            if isBusy {
                ProgressView().controlSize(.small).transition(.opacity)
            }
        }
        .frame(width: 18)
        .animation(PanelMotion.arrive, value: icon)
        .animation(PanelMotion.arrive, value: isBusy)
    }

    private var full: some View {
            HStack(spacing: 10) {
                glyph
                VStack(alignment: .leading, spacing: 1) {
                    if let caption {
                        Text(verbatim: caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .contentTransition(.opacity)
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: title).font(.system(.body, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            .contentTransition(.opacity)
                        if let detail {
                            Text(verbatim: detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                    }
                }
                // Text that changes with the step crossfades; only after a change of step, not on every
                // "Last fetched" tick, which would keep it flickering.
                .animation(PanelMotion.arrive, value: title)
                Spacer(minLength: 4)
                if showsChevron {
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
    }
}

/// The open pull (or merge) request for the branch, or GitHub Desktop's Create Pull Request when there's none.
private struct PullRequestButton: View {
    @ObservedObject var repo: Repository

    var body: some View {
        let host = repo.host
        let kind = host?.changeRequest ?? "pull request"
        if let pr = repo.pullRequest {
            BarButton(icon: "arrow.triangle.pull", caption: pr.isDraft ? "Draft" : nil, spokenCaption: kind.prefix(1).uppercased() + kind.dropFirst(),
                      title: "\(host?.numberPrefix ?? "#")\(pr.number)", showsChevron: false) {
                if let url = URL(string: pr.url) { NSWorkspace.shared.open(url) }
            }
        } else {
            BarButton(icon: "arrow.triangle.pull", caption: "Into \(repo.defaultBranch ?? "main")",
                      title: "Create \(kind)", showsChevron: false) {
                Task { await repo.createPullRequest() }
            }
        }
    }
}

/// Fetch, pull, push or publish, whichever is the next useful step.
private struct SyncButton: View {
    @ObservedObject var repo: Repository
    @State private var showPublish = false

    /// What the button shows and does in one state.
    private struct Step {
        var icon: String
        var caption: String?
        var title: String
        var detail: String?
        var isBusy = false
        var action: () -> Void
    }

    /// The first of the steps the panel's row shows as buttons (`SyncStep`), or Fetch when there are none.
    private var step: Step {
        if let activity = repo.activity {
            // The icon it had stays underneath the spinner, so it turns back from the same one.
            return Step(icon: "arrow.triangle.2.circlepath", caption: activity.rawValue, title: repo.remote ?? "remote", isBusy: true) {}
        }
        guard let next = repo.syncSteps.first, let status = repo.status else {
            return Step(icon: "arrow.triangle.2.circlepath", caption: lastFetched, title: titled("Fetch")) { Task { await repo.fetch() } }
        }
        let run = { next.perform(on: repo) }
        switch next {
        case .publishRepository: return Step(icon: "icloud.and.arrow.up", title: "Publish repository") { showPublish = true }
        case .publishBranch: return Step(icon: "icloud.and.arrow.up", title: "Publish branch", action: run)
        case .pull: return Step(icon: "arrow.down", caption: lastFetched, title: titled("Pull"), detail: arrows(status), action: run)
        case .push: return Step(icon: "arrow.up", caption: lastFetched, title: titled("Push"), detail: arrows(status), action: run)
        }
    }

    var body: some View {
        let step = step
        // One button whatever the step, so it turns from one into the next (its symbol replaced, its
        // text crossfaded) rather than being swapped for another button after every click.
        BarButton(icon: step.icon, caption: step.caption, title: step.title, detail: step.detail,
                  isBusy: step.isBusy, showsChevron: false, action: step.action)
        .panelPopover(isPresented: $showPublish, arrowEdge: .bottom) {
            PublishRepositoryForm(repo: repo) { showPublish = false }
        }
        .contextMenu {
            if repo.remote != nil {
                Button("Fetch") { Task { await repo.fetch() } }.keyboardShortcut("r", modifiers: .command)
                Button("Pull") { Task { await repo.pull() } }.keyboardShortcut("p", modifiers: [.command, .shift])
                Button(repo.canPublish ? "Publish branch" : "Push") { Task { await repo.push() } }.keyboardShortcut("p", modifiers: .command)
            }
        }
        // The same three from the keyboard at any time, whichever the button shows: ⌘R to fetch (refresh,
        // as everywhere on the Mac), ⌘P to push and ⌘⇧P to pull (as in GitHub Desktop). The window has no
        // menu bar of its own (Bridge is a menu bar app), so invisible buttons carry the shortcuts.
        .background {
            if repo.remote != nil {
                Group {
                    Button("Fetch") { Task { await repo.fetch() } }.keyboardShortcut("r", modifiers: .command)
                    Button("Pull") { Task { await repo.pull() } }.keyboardShortcut("p", modifiers: [.command, .shift])
                    Button("Push") { Task { await repo.push() } }.keyboardShortcut("p", modifiers: .command)
                }
                .disabled(repo.activity != nil)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
            }
        }
    }

    /// "Push", or "Push upstream" when the remote isn't the usual origin, so the name is only there when it says something.
    private func titled(_ verb: String) -> String {
        guard let remote = repo.remote, remote != "origin" else { return verb }
        return "\(verb) \(remote)"
    }

    private var lastFetched: String {
        repo.lastFetched.map { "Last fetched \($0.relative)" } ?? "Never fetched"
    }

    private func arrows(_ status: RepoStatus) -> String {
        [status.behind > 0 ? "↓\(status.behind)" : nil, status.ahead > 0 ? "↑\(status.ahead)" : nil]
            .compactMap { $0 }
            .joined(separator: " ")
    }
}

// MARK: - Pickers

/// All repositories, always in view on the left, like a mail app's mailboxes.
private struct RepoSidebar: View {
    @ObservedObject var store: RepoStore
    @State private var filter = ""
    @State private var dropTargeted = false
    @Environment(\.openPage) private var openPage
    @FocusState private var filterFocused: Bool
    @ObservedObject private var groups = RepoGroups.shared
    @ObservedObject private var agent = AgentStatus.shared
    /// For each row's sessions, handed down as values as in the panel's list.
    @ObservedObject private var claude = BackgroundClaude.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The window's traffic lights sit on top of this strip.
            HStack(spacing: 2) {
                Spacer()
                if store.isFetchingAll {
                    ProgressView().controlSize(.small).frame(width: 24, height: 22)
                } else {
                    IconButton(systemName: "arrow.triangle.2.circlepath", help: "Fetch all repositories") {
                        Task { await store.fetchAll(quietly: false) }
                    }
                }
                // Their forms and Settings open as the panel's pages, in a sheet (`windowPages`).
                AddRepositoryMenu(store: store)
                SettingsMenu(store: store)
                    .padding(.leading, 4)
            }
            .padding(.horizontal, 10)
            .frame(height: MainLayout.barHeight)
            .background { TitleBarArea() }
            .background {
                // ⌘N and ⌘O as in the panel (⌘R fetches the repository shown, the window's own).
                Group {
                    Button("New project") { openPage(.newProject) }.keyboardShortcut("n", modifiers: .command)
                    Button("Add repository") { Task { PanelNotice.shared.message = await store.addWithPanel() } }
                        .keyboardShortcut("o", modifiers: .command)
                }
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
            }

            // The panel's status line: what the last action came to, Undo after removing, updates, usage.
            StatusLine(store: store)
            // What's being set up, cloned or found, as at the top of the panel's list.
            ForEach(store.settingUp, id: \.self) { path in
                SettingUpRow(path: path) { store.stopWaiting(for: path) }
            }
            ForEach(store.cloning, id: \.self) { path in
                SettingUpRow(path: path, verb: "Cloning")
            }
            ImportProgressRow(showsDivider: false)

            TextField("Filter repositories", text: $filter)
                .focused($filterFocused)
                .panelField()
                // Esc clears the filter, as in a search field.
                .onExitCommand { filter = "" }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .background {
                    // ⌘F, as in any Mac window with a list to search; an invisible button carries it.
                    Button("Filter") { filterFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .accessibilityHidden(true)
                }

            // Picked here, a new repository has been found (`RepoNewness`); not when the store selects it by itself.
            List(selection: Binding(get: { store.selected?.path }, set: { if let path = $0 { store.selectedPath = path; store.selected?.markSeen() } })) {
                let shown = shownRepos
                // The panel's groups as sidebar sections, folded as they are in the panel's Repos tab
                // (the sidebar's own disclosure, shown under the pointer), with the same menu.
                ForEach(groups.sections(shown) { groups.group(ofRepo: $0.path) }, id: \.id) { section in
                    if section.isOnly {
                        rows(section)
                    } else {
                        Section(isExpanded: Binding(get: { !groups.isCollapsed(section.name, in: .repos) }, set: { open in
                            if open == groups.isCollapsed(section.name, in: .repos) { groups.toggleCollapsed(section.name, in: .repos) }
                        })) {
                            rows(section)
                        } header: {
                            SidebarGroupHeader(section: section)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if !filter.isEmpty && shownRepos.isEmpty {
                    ContentUnavailableView.search(text: filter)
                } else if !store.repos.isEmpty && store.visibleRepos.isEmpty {
                    NoMatchingRepos(store: store)
                }
            }
        }
        .background(.bar)
        // Folders dragged in from Finder are added, as on the panel.
        .dropDestination(for: URL.self) { urls, _ in
            Task { PanelNotice.shared.message = await store.addDropped(urls) }
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                Color.clear
                    .panelBackground(Color.accentColor.opacity(0.12))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    private var shownRepos: [Repository] {
        store.visibleRepos.filter { filter.isEmpty || $0.displayName.localizedCaseInsensitiveContains(filter) || $0.name.localizedCaseInsensitiveContains(filter) }
    }

    private func rows(_ section: GroupSection<Repository>) -> some View {
        let options = RepoRowOptions(store: store, agent: agent, withPrompt: false)
        let groupsShown = !section.isOnly
        // The sidebar's own rearranging, as in Finder's and Mail's: drag a row and the others make room.
        // Within a section that's `onMove`; from another section the row brings its path (`itemProvider`)
        // and lands with `onInsert`. Either way it ends where the panel's drag does (`RepoStore.place`),
        // so the sorting decides how far it can go.
        return ForEach(section.items) { repo in
            SidebarRow(repo: repo, store: store, options: options, sessions: claude.sessions(in: repo.path),
                       isStartingSession: claude.isStarting(in: repo.path), isSelected: store.selected?.path == repo.path)
                .itemProvider { GroupDragItem(kind: .repo, key: repo.path).itemProvider }
                .tag(repo.path)
        }
        .onMove { from, to in
            guard let index = from.first else { return }
            let repo = section.items[index]
            let rows = section.items.filter { $0 !== repo }
            store.place(repo, into: section.name, groupsShown: groupsShown, among: rows, at: to > index ? to - 1 : to)
        }
        .onInsert(of: [.bridgeGroupItem]) { index, providers in
            for provider in providers {
                GroupDragItem.load(from: provider) { item in
                    guard item.kind == .repo, let repo = store.repos.first(where: { $0.path == item.key }) else { return }
                    let rows = section.items.filter { $0 !== repo }
                    store.place(repo, into: section.name, groupsShown: groupsShown, among: rows, at: min(index, rows.count))
                }
            }
        }
    }
}

/// A group's heading in the sidebar: the panel's group header (`RepoGroupHeader`) in the sidebar's own
/// style. Folded, it sums up what's inside; its right-click menu starts or stops the group's apps and
/// renames, moves or ungroups it.
private struct SidebarGroupHeader: View {
    let section: GroupSection<Repository>
    @ObservedObject private var groups = RepoGroups.shared
    @State private var renaming = false

    var body: some View {
        HStack {
            Text(verbatim: section.title)
            Spacer(minLength: 6)
            if groups.isCollapsed(section.name, in: .repos) {
                RepoGroupSummary(repos: section.items)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .groupDropTarget(section.name, kind: .repo)
        .contextMenu {
            RepoGroupAppActions(repos: section.items)
            if let name = section.name {
                Divider()
                GroupActions(group: name) { renaming = true }
            }
        }
        .panelPopover(isPresented: $renaming, arrowEdge: .trailing) {
            if let name = section.name {
                GroupNameForm(title: "Rename group", initial: name, action: "Rename") { new in
                    groups.rename(name, to: new)
                    renaming = false
                }
            }
        }
    }
}

/// A repository in the sidebar: the panel's row line (`RepoRowLine`), with its buttons under the
/// pointer and its right-click menu, so a repository looks and acts the same in both. It doesn't open
/// like the panel's row: selecting it shows the rest beside it.
private struct SidebarRow: View {
    let repo: Repository
    let store: RepoStore
    let options: RepoRowOptions
    let sessions: [ClaudeSession]
    let isStartingSession: Bool
    let isSelected: Bool
    @State private var hovering = false
    @State private var atLeadingEdge = false
    @State private var popover: RepoPopover?
    @State private var copied = 0
    @AppStorage("showNotes") private var showNotes = false

    var body: some View {
        RepoRowLine(repo: repo, store: store, options: options, sessions: sessions, isStartingSession: isStartingSession,
                    isActive: hovering || popover != nil, isSelected: isSelected, atLeadingEdge: atLeadingEdge,
                    popover: $popover, buttonsCoverName: true)
            .repoPopovers($popover, repo: repo, arrowEdge: .trailing)
            // The panel's row margins and highlight (`panelListRow`), so the whole row takes the hover,
            // gaps between rows included, and the selection looks like the panel's picked row.
            .panelListRow(isSelected: isSelected)
            .onHover { hovering = $0 }
            .tracksLeadingEdge($atLeadingEdge)
            .copiedConfirmation(copied, alignment: .trailing)
            .contextMenu {
                RepoContextMenu(repo: repo, store: store, agent: options.agent, popover: $popover, copyPath: {
                    Pasteboard.copy(repo.path)
                    copied += 1
                }, inWindow: true) {
                    // The window's notes pane, beside this repository, rather than a popover over it.
                    store.selectedPath = repo.path
                    showNotes = true
                }
            }
    }
}

private struct BranchPicker: View {
    @ObservedObject var repo: Repository
    let dismiss: () -> Void
    @State private var filter = ""
    @State private var newName = ""
    @State private var creating = false
    @FocusState private var nameFocused: Bool
    @FocusState private var filterFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                // Return switches to the first branch the filter finds, so a branch is a few keys away.
                TextField("Filter branches", text: $filter)
                    .focused($filterFocused)
                    .panelField()
                    .onSubmit {
                        if !filter.isEmpty, let first = local.first ?? remote.first { switchTo(first) }
                    }
                Button("New branch") {
                    creating = true
                    newName = filter
                    nameFocused = true
                }
                .fieldRowButton()
            }
            .padding(10)

            if creating {
                HStack(spacing: 8) {
                    TextField("Name", text: $newName)
                        .focused($nameFocused)
                        .onSubmit(create)
                        .onExitCommand { creating = false }
                        .panelField()
                    Button("Cancel") { creating = false }
                        .fieldRowButton()
                    Button("Create", action: create)
                        .fieldRowButton(prominent: true)
                        .disabled(cleanName.isEmpty)
                }
                .padding([.horizontal, .bottom], 10)
                Text("Based on \(repo.currentBranch). Uncommitted changes come along.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding([.horizontal, .bottom], 10)
            }

            Divider()
            List {
                Section("Local") {
                    ForEach(local) { branch in
                        PickerRow(title: branch.name, detail: branch.date.relative, isCurrent: branch.name == repo.status?.branch) {
                            switchTo(branch)
                        }
                        .contextMenu {
                            // No dialog, so no "…": `git branch -d` refuses to delete work that isn't merged.
                            Button("Delete branch") { Task { await repo.deleteBranch(branch) } }
                                .disabled(branch.name == repo.status?.branch)
                        }
                    }
                }
                if !remote.isEmpty {
                    Section("Remote") {
                        ForEach(remote) { branch in
                            PickerRow(title: branch.name, detail: branch.date.relative, isCurrent: false) { switchTo(branch) }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if !filter.isEmpty && local.isEmpty && remote.isEmpty {
                    ContentUnavailableView {
                        Label("No branch matches \u{201C}\(filter)\u{201D}", systemImage: "arrow.triangle.branch")
                    } actions: {
                        Button("Create \(filter.replacingOccurrences(of: " ", with: "-"))") {
                            newName = filter
                            create()
                        }
                    }
                }
            }
        }
        .frame(width: 360, height: 440)
        .task {
            // A popover's window isn't key on its first frame, so focus set in onAppear is lost.
            try? await Task.sleep(for: .milliseconds(50))
            filterFocused = true
        }
    }

    private func matches(_ branch: Branch) -> Bool {
        filter.isEmpty || branch.name.localizedCaseInsensitiveContains(filter)
    }

    /// Current branch first, then the most recently used.
    private var local: [Branch] {
        repo.branches.filter { !$0.isRemote && matches($0) }.sorted {
            if ($0.name == repo.status?.branch) != ($1.name == repo.status?.branch) { return $0.name == repo.status?.branch }
            return $0.date > $1.date
        }
    }

    /// Only remote branches without a local one, like GitHub Desktop.
    private var remote: [Branch] {
        let localNames = Set(repo.branches.filter { !$0.isRemote }.map(\.name))
        return repo.branches
            .filter { $0.isRemote && !localNames.contains($0.nameWithoutRemote) && matches($0) }
            .sorted { $0.date > $1.date }
    }

    /// Branch names can't contain spaces; GitHub Desktop turns them into dashes too.
    private var cleanName: String {
        newName.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
    }

    private func create() {
        let name = cleanName
        guard !name.isEmpty else { return }
        dismiss()
        Task { await repo.createBranch(name) }
    }

    private func switchTo(_ branch: Branch) {
        dismiss()
        Task { await repo.switchTo(branch) }
    }
}

private struct PickerRow: View {
    let title: String
    let detail: String
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").opacity(isCurrent ? 1 : 0).font(.caption.weight(.bold))
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Repository

private struct RepoView: View {
    @ObservedObject var repo: Repository
    @ObservedObject private var state: ViewState
    let widths: MainLayout.Widths
    @Binding var listWidth: CGFloat?

    init(repo: Repository, widths: MainLayout.Widths, listWidth: Binding<CGFloat?>) {
        self.repo = repo
        self.widths = widths
        _listWidth = listWidth
        state = ViewState.shared(for: repo.path)
    }

    private var tab: RepoTab { state.tab }
    /// Switches between Changes and History, for their slide (`slidesInSideways`).
    @State private var tabArrivals = 0

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                // A segmented picker doesn't truncate its labels, so in a narrow list it was cut off at
                // both ends; shorter labels and then icons take over instead.
                ViewThatFits(in: .horizontal) {
                    tabPicker(changes: repo.changeCount > 0 ? "Changes (\(repo.changeCount))" : "Changes", history: "History")
                    tabPicker(changes: "Changes", history: "History")
                    tabPicker(changes: repo.changeCount > 0 ? "\(repo.changeCount)" : "", history: nil)
                }
                .padding(.horizontal, MainLayout.paneInset)
                .frame(maxWidth: .infinity)
                .frame(height: MainLayout.paneHeaderHeight)
                .background {
                    // ⌘1 and ⌘2 as in GitHub Desktop; invisible buttons carry them, as the window has no menu.
                    Group {
                        Button("Changes") { state.tab = .changes }.keyboardShortcut("1", modifiers: .command)
                        Button("History") { state.tab = .history }.keyboardShortcut("2", modifiers: .command)
                    }
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
                }
                Divider()
                // Both stay alive so switching tabs keeps each one's selection.
                // The one switched to slides in from its segment's side, following the switch's lens, as
                // the panel's tabs do.
                ZStack {
                    ChangesView(repo: repo).slidesInSideways(tabArrivals, from: .leading)
                        .opacity(tab == .changes ? 1 : 0).allowsHitTesting(tab == .changes)
                    HistoryView(repo: repo).slidesInSideways(tabArrivals, from: .trailing)
                        .opacity(tab == .history ? 1 : 0).allowsHitTesting(tab == .history)
                }
            }
            .frame(minWidth: widths.list, idealWidth: MainLayout.Widths.ideal(340, widths.list, widths.listMax), maxWidth: widths.listMax)
            // For the top bar's branch button, which lines up with this pane's edge. Measured on the pane,
            // not the content, so the split view's own size for it (dragged or squeezed) is what counts.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
            .layoutPriority(0)

            Group {
                switch tab {
                case .changes: ChangesDetail(repo: repo)
                case .history: HistoryDetail(repo: repo)
                }
            }
            .slidesInSideways(tabArrivals, from: tab == .changes ? .leading : .trailing)
            .onChange(of: tab) { tabArrivals += 1 }
            .frame(minWidth: widths.detail, maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.detailMinWidth, widths.detail)
            .layoutPriority(1)

            // A pane of this split view rather than an `.inspector`: the inspector sat in a split view of
            // its own around this one, which didn't shrink this one's panes for it, so with notes open the
            // content outgrew a narrow window and was cut off on both sides.
            // Shown only while it fits (`widths.notes`), even when switched on.
            if let notes = widths.notes {
                NotesView(repo: repo)
                    .frame(minWidth: notes, idealWidth: MainLayout.Widths.ideal(MainLayout.notes, notes, widths.notesMax),
                           maxWidth: widths.notesMax, maxHeight: .infinity)
                    .background(.background)
            }
        }
        .environmentObject(state)
    }

    /// The Changes/History switch. Without a History title it's down to icons (and the change count).
    private func tabPicker(changes: String, history: String?) -> some View {
        PanelSegments("Show", selection: $state.tab, segments: history.map { history in
            [PanelSegment(changes, value: RepoTab.changes), PanelSegment(history, value: RepoTab.history)]
        } ?? [
            PanelSegment(changes.isEmpty ? nil : changes, systemImage: "pencil.line", value: RepoTab.changes),
            PanelSegment(nil, systemImage: "clock", value: RepoTab.history),
        ])
    }
}

enum RepoTab: String, Hashable {
    case changes, history
}

/// Selections, kept per repository while switching between them. The commit message is the
/// repository's `CommitDraft`, shared with the panel.
@MainActor
final class ViewState: ObservableObject {
    /// Here rather than in the view, so History can send the user to Changes (after Undo commit).
    /// The same for every repository, unlike the selections: someone going through History picks one
    /// repository after another to look at, and was sent back to Changes on each.
    @Published var tab = ViewState.currentTab {
        didSet {
            guard tab != oldValue, !Self.isSyncing else { return }
            Self.currentTab = tab
            Self.isSyncing = true
            for state in Self.byRepo.values where state !== self { state.tab = tab }
            Self.isSyncing = false
        }
    }
    private static var isSyncing = false
    /// The tab last picked, in any repository, kept between launches.
    private static var currentTab = RepoTab(rawValue: UserDefaults.standard.string(forKey: "mainTab") ?? "") ?? .changes {
        didSet { UserDefaults.standard.set(currentTab.rawValue, forKey: "mainTab") }
    }
    @Published var files: Set<String> = []
    @Published var commit: Commit?
    @Published var commitFile: String?

    private static var byRepo: [String: ViewState] = [:]

    static func shared(for path: String) -> ViewState {
        if let existing = byRepo[path] { return existing }
        let state = ViewState()
        byRepo[path] = state
        return state
    }
}
