import AppKit
import Carbon.HIToolbox
import Shared
import SwiftUI

enum PanelTab: String, CaseIterable {
    case repos
    case servers

    var title: String {
        switch self {
        case .repos: "Repos"
        case .servers: "Servers"
        }
    }
}

/// Which tab the menu bar panel shows. Each tab has its own global shortcut, kept from when they were two apps.
@MainActor
final class PanelState: ObservableObject {
    static let shared = PanelState()

    @Published var tab = PanelTab(rawValue: UserDefaults.standard.string(forKey: "panelTab") ?? "") ?? .repos {
        willSet {
            // The other tab is built anew; content in it that would fade in on a click shows at once.
            if newValue != tab {
                PanelMotion.revealsInstantly()
                switchedAt = Date()
                // The tab going away stays built, hidden; a field in it mustn't keep taking the typing.
                window?.makeFirstResponder(nil)
            }
        }
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: "panelTab") }
    }
    /// When the tab last changed, for a tab built by the switch (`slidesWithTab`).
    var switchedAt: Date?
    /// The panel's window, once it has been shown. MenuBarExtra has no API to tell whether it's open.
    weak var window: NSWindow? {
        didSet {
            guard window !== oldValue else { return }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = window.map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated { PanelState.shared.closedAt = Date() }
                }
            }
        }
    }
    private var resignObserver: NSObjectProtocol?

    /// When the panel last closed (lost the keyboard, which it does when it closes), to tell a quick
    /// look away, after which it should be just as it was, from coming back to it later.
    var closedAt: Date?

    /// Whether the panel has been closed long enough to open it fresh: at the top, nothing open. Within
    /// a minute it's most likely the same task (checking something in another app and coming back),
    /// so it stays where it was.
    var isReturningLater: Bool {
        closedAt.map { Date().timeIntervalSince($0) > 60 } ?? false
    }

    /// A page to show in the Repos tab, asked for from outside the panel (the main window's Settings).
    @Published var requestedPage: PanelPage?

    /// Opens the panel on the Repos tab showing `page`.
    func open(_ page: PanelPage) {
        tab = .repos
        requestedPage = page
        if window?.isVisible != true { MenuBarPanel.toggle() }
    }

    /// Whether the Repos tab shows a page (`PanelPage`) in place of its list.
    @Published var showsPage = false

    /// Asks the Repos tab to go back from its page to the list (the debug hook's "back").
    @Published var backRequests = 0

    /// For development only, and off unless `defaults write com.olikab.bridge debugAutomation -bool true`:
    /// lets a script open and close the panel and its pages, so they can be profiled with xctrace
    /// without someone clicking along. Post a distributed notification named "com.olikab.bridge.debug"
    /// whose object is "toggle", "page:<importRepos|cleanUp|clone|newProject|setup>", "page:startCommand:<repository path>", "back", "tab:<repos|servers>", "expand:<repository path>" (opens or folds that row), "notice:<text>", "notice-clear" (the status line's notice), "agent:<id|auto|none>" (picks the agent, as Settings does), "dump", or the benchmark helpers "click:<status|repos|servers>", "axping" and "axcount" (`DebugBench`).
    ///
    /// "dump" writes what the panel would show to `/tmp/bridge-debug.txt` (`debugDump`), so a change
    /// can be checked without a screenshot: the status line once didn't show for releases, and nothing
    /// looked wrong.
    func installDebugHook(store: RepoStore) {
        guard UserDefaults.standard.bool(forKey: "debugAutomation") else { return }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.olikab.bridge.debug"), object: nil, queue: .main) { note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated {
                let state = PanelState.shared
                switch command {
                case "toggle": MenuBarPanel.toggle()
                case "back": state.backRequests += 1
                case "page:importRepos": state.open(.importRepos)
                case "page:cleanUp": state.open(.cleanUp)
                case "page:clone": state.open(.clone)
                case "page:newProject": state.open(.newProject)
                case "page:setup": state.open(.setup)
                case "page:settings": state.open(.settings)
                case "page:feedback": state.open(.feedback)
                case "tab:repos": state.tab = .repos
                case "tab:servers": state.tab = .servers
                case _ where command.hasPrefix("expand:"):
                    ExpandedRepo.shared.toggle(String(command.dropFirst("expand:".count)))
                case _ where command.hasPrefix("notice:"):
                    PanelNotice.shared.message = String(command.dropFirst("notice:".count))
                case "notice-clear": PanelNotice.shared.message = nil
                case _ where command.hasPrefix("agent:"):
                    AgentStatus.shared.agentChoice = String(command.dropFirst("agent:".count))
                case "dump": Self.debugDump(store: store)
                case _ where command.hasPrefix("reveal:"):
                    // As a click on an interactive session's line: "reveal:<pid of its claude process>".
                    let pid = Int32(command.dropFirst("reveal:".count))
                    if let session = BackgroundClaude.shared.sessions.first(where: { $0.pid == pid }) {
                        BackgroundClaude.shared.showHost(of: session)
                    }
                case "axcount": DebugBench.axCount()
                case "axping": DebugBench.axPing(seconds: 25)
                case _ where command.hasPrefix("click:"): DebugBench.click(String(command.dropFirst("click:".count)))
                case _ where command.hasPrefix("page:startCommand:"):
                    state.open(.startCommand(path: String(command.dropFirst("page:startCommand:".count))))
                case _ where command.hasPrefix("page:sessions:"):
                    state.open(.sessions(path: String(command.dropFirst("page:sessions:".count))))
                default: break
                }
            }
        }
    }

    /// Checks for the agent's update first (it's what the status line most often waits on), then
    /// writes one line per part of the panel.
    private static func debugDump(store: RepoStore) {
        Task { @MainActor in
            await AgentUpdate.shared.check()
            let update = AgentUpdate.shared
            let lines = [
                "status line: " + StatusLineState.current(store: store, usageInHeader: true).summary,
                "agent update: installed \(update.installed ?? "none"), latest \(update.latest ?? "none"), "
                    + "canUpdate \(update.canUpdate), needsUpdate \(update.needsUpdate), error \(update.error ?? "none")",
                "usage: for \(AgentUsageStore.shared.agentID ?? "none"): "
                    + (AgentUsageStore.shared.usage?.windows.map(\.menuLine).joined(separator: "; ") ?? "none"),
                "repositories: \(store.repos.count)",
                "agent sessions: " + BackgroundClaude.shared.sessions
                    .map { "\($0.agentId) \($0.kind) \($0.state) \(($0.cwd as NSString).lastPathComponent) pid \($0.pid.map(String.init) ?? "-") in \($0.host?.name ?? "-"): \($0.summary ?? "-")" }
                    .joined(separator: "; "),
                "tab: \(PanelState.shared.tab), page shown: \(PanelState.shared.showsPage)",
            ]
            try? (lines.joined(separator: "\n") + "\n").write(toFile: "/tmp/bridge-debug.txt", atomically: true, encoding: .utf8)
        }
    }

    /// A shortcut opens the panel on its tab; pressed again it closes it, and with the other tab showing it switches.
    func shortcut(_ target: PanelTab) {
        if window?.isVisible == true && tab != target {
            tab = target
            return
        }
        tab = target
        MenuBarPanel.toggle()
    }
}

extension HotKey {
    static let repos = HotKey(keyCode: kVK_ANSI_G, modifiers: cmdKey | optionKey, displayName: "⌥⌘G", signature: "BRDG", id: 1) {
        MainActor.assumeIsolated { PanelState.shared.shortcut(.repos) }
    }
    static let servers = HotKey(keyCode: kVK_ANSI_P, modifiers: cmdKey | optionKey, displayName: "⌥⌘P", signature: "BRDG", id: 2) {
        MainActor.assumeIsolated { PanelState.shared.shortcut(.servers) }
    }

    /// The shortcuts another app holds ("⌥⌘G and ⌥⌘P"), while they're switched on; nil when both work.
    @MainActor static var taken: String? {
        let taken = [repos, servers].filter { !$0.isRegistered }.map(\.displayName)
        return taken.isEmpty ? nil : taken.joined(separator: " and ")
    }
}

/// Where Bridge is, said to someone new: the first thing they see is a page or window opened for them,
/// and a menu bar app's place isn't obvious, least of all behind a full menu bar.
@MainActor
enum MenuBarHint {
    static var text: String {
        HotKey.repos.isRegistered
            ? "Bridge lives in the menu bar: click the knot at the top of the screen, or press \(HotKey.repos.displayName) from anywhere."
            : "Bridge lives in the menu bar: click the knot at the top of the screen."
    }
}

/// The menu bar panel: repositories or servers, each with its own header.
struct BridgePanel: View {
    /// Not observed: the panel only hands them on, and each tab observes its own. Observed here, every
    /// `git status` and every server scan (each five seconds, with new CPU figures) went over both tabs.
    let store: RepoStore
    let ports: PortModel
    @ObservedObject private var state = PanelState.shared
    /// The tabs shown so far. A tab once built stays, hidden while the other shows: building one anew
    /// on every switch (every row, laid out and measured) held the main thread for 70–100 ms, a visible
    /// hitch, and ran everything its `onAppear` does for the panel opening again.
    @State private var built: Set<PanelTab> = []

    var body: some View {
        VStack(spacing: 0) {
            StatusLine(store: store, usageInHeader: true)
            // The panel takes the new tab's height at once. It used to ease there, but MenuBarExtra
            // follows an animated height by resizing its window on every frame, and each resize laid out
            // the whole panel, both tabs, on the spot (with `fitsMenuBarPanel` cutting it back in between):
            // over a quarter of the main thread's time while switching tabs, the lag that was felt.
            TabStack(shown: state.tab) {
                if built.contains(.repos) || state.tab == .repos {
                    MenuPanel(store: store).tabPage(isShown: state.tab == .repos)
                        .layoutValue(key: TabStack.Tab.self, value: .repos)
                }
                if built.contains(.servers) || state.tab == .servers {
                    ServersPanel(model: ports).tabPage(isShown: state.tab == .servers)
                        .layoutValue(key: TabStack.Tab.self, value: .servers)
                }
            }
            .onChange(of: state.tab, initial: true) { _, tab in
                built.insert(tab)
            }
        }
        .frame(width: 460)
        .overlayPreferenceValue(PanelTabsAnchor.self) { anchor in
            if #available(macOS 27, *) {
                // One control for both tabs, laid over the place each tab's header keeps for it. A
                // control in each header was torn down mid-animation on every switch, and the new one
                // came up under the pointer enlarged, as if pressed, a few points off.
                GeometryReader { proxy in
                    let rect = anchor.map { proxy[$0] } ?? .zero
                    TabSegments(selection: $state.tab)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        // A page of the Repos tab has no tabs.
                        .fadesIn(anchor != nil)
                }
            }
        }
        // Here rather than on each tab, or the update bar above the tab would count as empty space and be cut away.
        .fitsMenuBarPanel()
        .background(PanelWindowReader())
        // Not gated on `AgentStatus.info`, which is looked up as the panel opens and may still be
        // the previous agent's: the check itself goes by the agent in use. On becoming key as well as
        // on appear, as the panel stays in memory while closed and `onAppear` runs once per launch.
        // Bridge's own update is checked by `AppUpdate.start`.
        .onAppear { AgentUpdate.shared.checkIfDue() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            AgentUpdate.shared.checkIfDue()
        }
    }
}

private extension View {
    /// A tab kept while the other shows (`TabStack` puts it outside the window): nothing in it to click,
    /// and its place for the tab switch withdrawn, or the switch would be drawn over its header.
    /// Not `.disabled`, `.accessibilityHidden` or `.opacity`: flipped on a whole tab, they had SwiftUI
    /// update every control's environment and accessibility element, or drop and rebuild every layer,
    /// which cost most of a switch. Shortcuts are turned off where they are (`TabShortcuts`), and
    /// `PanelState` takes the keyboard from a field in the tab going away.
    func tabPage(isShown: Bool) -> some View {
        allowsHitTesting(isShown)            .transformPreference(PanelTabsAnchor.self) { if !isShown { $0 = nil } }
    }
}

/// The panel's tabs, all laid out alike, as large as the one shown, the others placed outside the
/// window. Being offered the same size whether shown or not, a tab keeps its layout and its layers
/// through a switch, so switching only moves it. The stack is as tall as the tab shown.
private struct TabStack: Layout {
    let shown: PanelTab

    struct Tab: LayoutValueKey {
        static let defaultValue: PanelTab? = nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first { $0[Tab.self] == shown }?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let isShown = subview[Tab.self] == shown
            // Well past the panel's right edge, where nothing of it is drawn.
            let origin = isShown ? bounds.origin : CGPoint(x: bounds.minX + 4000, y: bounds.minY)
            subview.place(at: origin, proposal: proposal)
        }
    }
}

extension View {
    /// A tab's content, sliding in from its segment's side when the open panel switches to it
    /// (`slidesInSideways`): Repos from the left, Servers from the right, the way the lens moves.
    /// Not when the panel opens on it. Received rather than observed, so nothing else in
    /// `PanelState` redraws the tab.
    func slidesWithTab(_ tab: PanelTab) -> some View {
        modifier(TabArrival(tab: tab))
    }
}

private struct TabArrival: ViewModifier {
    let tab: PanelTab
    @State private var arrivals = 0

    func body(content: Content) -> some View {
        let edge: HorizontalEdge = PanelTab.allCases.first == tab ? .leading : .trailing
        content
            .slidesInSideways(arrivals, from: edge)
            // `$tab` sends the new value as it's set.
            .onReceive(PanelState.shared.$tab.dropFirst().removeDuplicates()) { shown in
                if shown == tab, PanelState.shared.window?.isVisible == true { arrivals += 1 }
            }
            // A tab first shown by a switch is built by it, too late to receive it.
            .onAppear {
                let state = PanelState.shared
                if state.tab == tab, state.window?.isVisible == true,
                   let switched = state.switchedAt, Date().timeIntervalSince(switched) < 0.3 {
                    arrivals += 1
                }
            }
    }
}

/// A tab's keyboard shortcuts, working only while it shows: both tabs stay built, and both have ⌘R.
struct TabShortcuts<Content: View>: View {
    let tab: PanelTab
    @ViewBuilder let content: Content
    @ObservedObject private var state = PanelState.shared

    var body: some View {
        // Off too while the Repos tab shows a page: its list stays built under the page (`PageStack`).
        content.disabled(state.tab != tab || (tab == .repos && state.showsPage))
    }
}

/// Switches between the tabs; sits where the app name used to be in each tab's header.
struct PanelTabs: View {
    @ObservedObject private var state = PanelState.shared

    var body: some View {
        // The system's own segmented control. Drawn imitations of Liquid Glass's lens on it were tried
        // and looked home-made. macOS 27 gives a segmented control the lens (dragged from one segment
        // to the other) and the grey selection of the system's tab switchers when its role is tabs,
        // which SwiftUI's segmented picker has no way to ask for, so AppKit's control is used there.
        if #available(macOS 27, *) {
            // Only the place for it: `BridgePanel` draws the control there.
            Color.clear
                .frame(width: TabSegments.size.width, height: TabSegments.size.height)
                .anchorPreference(key: PanelTabsAnchor.self, value: .bounds) { $0 }
        } else if #available(macOS 26, *) {
            // Glass without the tabs role: a glass switch of Shared's own rather than the flat picker.
            GlassSegments("Show", selection: $state.tab,
                          segments: PanelTab.allCases.map { PanelSegment($0.title, value: $0) })
        } else {
            Picker("Show", selection: $state.tab) {
                ForEach(PanelTab.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }
}

/// Where the current tab's header keeps room for the tab switch.
private struct PanelTabsAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// An `NSSegmentedControl` in the tabs role, one segment per `PanelTab`.
@available(macOS 27, *)
private struct TabSegments: NSViewRepresentable {
    @Binding var selection: PanelTab

    /// Its own size, for the room the headers keep for it.
    @MainActor static let size = makeControl().fittingSize

    private static func makeControl() -> PressSegmentedControl {
        let control = PressSegmentedControl(labels: PanelTab.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        control.role = .tabs
        // Equal segments, so the one under a press can be told from where it is (`PressSegmentedControl`).
        control.segmentDistribution = .fillEqually
        control.setAccessibilityLabel("Show")
        return control
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = Self.makeControl()
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        control.onPress = { [coordinator = context.coordinator] index in coordinator.pressed(index) }
        return control
    }

    /// Switches on the press rather than the release. The lens is drawn on the main thread, and it
    /// glides to its segment as the button is let go; a switch started then (a tab's worth of layout,
    /// 100 ms and more) stalled it on its way. Started on the press, that work is done while the
    /// button is held and the lens only swells in place, and the tab answers a click sooner too.
    /// The release still sends the action as before, which also covers a press dragged to the other
    /// segment and keyboard or VoiceOver presses, which have no mouse-down.
    final class PressSegmentedControl: NSSegmentedControl {
        var onPress: ((Int) -> Void)?

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if let onPress, segmentCount > 0, bounds.width > 0 {
                onPress(min(segmentCount - 1, max(0, Int(point.x / (bounds.width / CGFloat(segmentCount))))))
            }
            super.mouseDown(with: event)
        }
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        let index = PanelTab.allCases.firstIndex(of: selection) ?? 0
        if control.selectedSegment != index { control.selectedSegment = index }
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<PanelTab>
        init(selection: Binding<PanelTab>) { self.selection = selection }

        /// The segment pressed (`PressSegmentedControl`).
        func pressed(_ index: Int) {
            let tabs = PanelTab.allCases
            guard tabs.indices.contains(index), selection.wrappedValue != tabs[index] else { return }
            selection.wrappedValue = tabs[index]
        }

        @objc func changed(_ control: NSSegmentedControl) {
            let tabs = PanelTab.allCases
            guard tabs.indices.contains(control.selectedSegment) else { return }
            selection.wrappedValue = tabs[control.selectedSegment]
        }
    }
}

private struct PanelWindowReader: NSViewRepresentable {
    func makeNSView(context: Context) -> ReaderView { ReaderView() }
    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { PanelState.shared.window = window }
        }
    }
}

extension View {
    /// A popover whose buttons are glass, like the window it opens from (`glassButtons`): a popover
    /// doesn't take its button style from the view it's anchored to. Here rather than in Shared: there,
    /// inlined into Bridge in a release build, it referred to a SwiftUI symbol the linker can't reach.
    func panelPopover<PopoverContent: View>(isPresented: Binding<Bool>, arrowEdge: Edge = .top,
                                            @ViewBuilder content: @escaping () -> PopoverContent) -> some View {
        popover(isPresented: isPresented, arrowEdge: arrowEdge) {
            content().glassButtons()
        }
    }
}
