import AppKit
import SwiftUI

/// Small animations that show what a click did: content that opens settles into place, a chevron
/// turns. Never what the pointer does: hover feedback is immediate, as in macOS's own menus. A
/// highlight that glided or faded after the pointer made the panels feel like they lagged behind.
/// And never the panel's height: `MenuBarExtra` resizes its window on its own, and an animated
/// height change there leaves the panel the wrong size (see CLAUDE.md). So each one is scoped to
/// opacity, offset or rotation, which don't change layout.
public enum PanelMotion {
    /// Something opening or turning after a click: short, so it never holds up the next click.
    public static let reveal = Animation.easeOut(duration: 0.15)
    /// Something arriving that no click asked for (`arrives`), and a symbol turning into the next one.
    /// Apple's own `.snappy`, as are `disclose` and `page`: the system's preset for quick changes, not a
    /// curve of our own. Own curves (0.28–0.35 s) felt sluggish beside the system's panels.
    public static let arrive = Animation.snappy
    /// A chart switching what it shows, and a list scrolling an opened row into view. (The row itself
    /// opens and folds at once, see `ExpandedRepo`.)
    public static let disclose = Animation.snappy
    /// A page of the panel pushed in or back.
    public static let page = Animation.snappy
    /// A tab's content sliding in after a switch (`slidesInSideways`), quicker than a page.
    public static let tab = Animation.snappy(duration: 0.25)
    /// Kept clear above and below every highlight, so two lit rows next to each other (one hovered,
    /// one open) read as two shapes rather than merging into one block.
    public static let highlightGap: CGFloat = 1
}

extension PanelMotion {
    /// Writes `text` into a field a few words at a time, as if typed, for text Claude wrote: it reads as
    /// arriving rather than swapped in. Always done within about half a second, however long the text,
    /// so it never holds anyone up. Stops, leaving the field alone, as soon as someone types in it
    /// (`current()` no longer what was last written). At once with Reduce Motion on.
    @MainActor
    public static func typeOut(_ text: String, current: () -> String, set: (String) -> Void) async {
        let words = text.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count > 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            set(text)
            return
        }
        let pause = min(0.04, 0.45 / Double(words.count))
        var written = ""
        for (index, word) in words.enumerated() {
            guard current() == written else { return }
            written += (index == 0 ? "" : " ") + word
            set(written)
            try? await Task.sleep(for: .seconds(pause))
        }
    }
}

public extension View {
    /// Content that a click has just shown (an opened row's details, a group's rows): it fades in and
    /// settles from a few points above, so the eye follows where it came from. It's laid out at once,
    /// only drawn in over a moment. Closing is immediate, as a menu's is.
    func revealsGently() -> some View {
        modifier(Reveal(isOn: true))
    }

    /// `revealsGently` only when `isOn` as it appears: for rows of a lazy list, which appear as they're
    /// scrolled to as well as when a click shows them, and should only settle in for the click.
    func revealsGently(when isOn: Bool) -> some View {
        modifier(Reveal(isOn: isOn))
    }

    /// News arriving on its own rather than opened by a click (the status line's message): like
    /// `revealsGently`, but it comes down further and a little slower, so a message that turns up
    /// while the eye is elsewhere in the panel is noticed. The short reveal went by unseen there.
    func arrives() -> some View {
        modifier(Reveal(isOn: true, distance: 10, animation: PanelMotion.arrive))
    }

    /// A disclosure chevron pointing right while closed and down while open, turning between them.
    func disclosureRotation(_ isOpen: Bool) -> some View {
        animation(PanelMotion.reveal) { $0.rotationEffect(.degrees(isOpen ? 90 : 0)) }
    }

    /// Shown or hidden at once while staying laid out (and taking no clicks while hidden), so what's
    /// beside it doesn't move when it comes and goes.
    func fadesIn(_ isShown: Bool) -> some View {
        opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
    }
}

/// A `TimelineView` for something that moves all the time (a shimmer, a turning logo), paused while its
/// window can't be seen. A closed menu bar panel keeps its views, and an animation timeline in it went on
/// redrawing them: a few turning logos and shimmering lines held Bridge at 40 % of a core with the panel
/// shut. The window's occlusion state says when it's out of sight (ordered out, covered, another Space).
public struct VisibleTimeline<Content: View>: View {
    let minimumInterval: Double?
    let content: (Date) -> Content
    @State private var isVisible = true

    public init(minimumInterval: Double? = nil, @ViewBuilder content: @escaping (Date) -> Content) {
        self.minimumInterval = minimumInterval
        self.content = content
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: minimumInterval, paused: !isVisible)) { context in
            content(context.date)
        }
        .background(WindowVisibilityProbe(isVisible: $isVisible))
    }
}

/// Reports whether the window the view is in can be seen, as it changes.
private struct WindowVisibilityProbe: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = { visible in
            if isVisible != visible { isVisible = visible }
        }
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.onChange = { visible in
            if isVisible != visible { isVisible = visible }
        }
    }

    final class ProbeView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return report(false) }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportWindow() }
            }
            reportWindow()
        }

        private func reportWindow() {
            report(window?.occlusionState.contains(.visible) ?? false)
        }

        private func report(_ visible: Bool) {
            // Not during a view update, where changing state is refused.
            DispatchQueue.main.async { [weak self] in self?.onChange?(visible) }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}

/// Grey text with a faint light passing over it, left to right, every 1.2 seconds: something is
/// being worked on, said in the panel's own greys, as macOS shows a model thinking. Still with Reduce Motion.
public struct ShimmerText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One pass of the light, start to end. Every shimmer runs on the same clock, so passes start at
    /// the same moments everywhere (`untilPassEnds`).
    public static let period: TimeInterval = 1.2

    public init(_ text: String) {
        self.text = text
    }

    /// How long until the light has passed all the way over: what replaces the shimmer (the text Claude
    /// wrote) comes in on that beat, so the rhythm carries on rather than being cut off mid-pass.
    /// Nothing to wait for with Reduce Motion, as the light doesn't move then.
    @MainActor
    public static func untilPassEnds() -> TimeInterval {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return 0 }
        return period - Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
    }

    public var body: some View {
        Text(text)
            .foregroundStyle(.tertiary)
            .overlay {
                if !reduceMotion {
                    VisibleTimeline { date in
                        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
                        GeometryReader { geometry in
                            let width = geometry.size.width
                            LinearGradient(colors: [.clear, .primary.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: width * 0.45)
                                .offset(x: -width * 0.45 + phase * width * 1.45)
                        }
                        .mask(Text(text))
                    }
                }
            }
            .accessibilityLabel(text)
    }
}

/// Whether content is fading in (`revealsGently`, `slidesInSideways`), so controls drawn with the
/// system's materials can stay hidden until it's opaque (`hiddenWhileFadingIn`). An object handed down
/// once rather than a flag in the environment: a changed environment value goes over every view in the
/// content, and with an accessibility client running (Rectangle and the like) SwiftUI then worked out
/// every view's accessibility again, twice for each tab switch, about 30 ms each time. Now only the
/// controls that wait for the fade hear of it.
@MainActor
final class FadeState: ObservableObject {
    @Published var isFadingIn: Bool

    init(isFadingIn: Bool = false) {
        self.isFadingIn = isFadingIn
    }
}

extension EnvironmentValues {
    /// The innermost content fading in around the view, if any.
    @Entry var panelFade: FadeState? = nil
}

public extension View {
    /// Content that slides in a few points sideways and fades in each time `arrival` changes, from the
    /// side `edge` names: a tab switched to, coming from the side its segment is on, so the content
    /// follows the tab switch's lens rather than snapping in after it. Shorter than a page's push, as
    /// a tab is a neighbour, not something opened from the one before. Offset and opacity only, both
    /// always applied (at rest 0 and 1), so a switch changes no layout and adds or drops no layers;
    /// fields and glass buttons in it stay hidden until it's opaque (`hiddenWhileFadingIn`). At once
    /// with Reduce Motion.
    func slidesInSideways(_ arrival: Int, from edge: HorizontalEdge) -> some View {
        modifier(SidewaysArrival(arrival: arrival, edge: edge))
    }
}

private struct SidewaysArrival: ViewModifier {
    let arrival: Int
    let edge: HorizontalEdge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var opacity: Double = 1
    /// Until the fade has finished, not as it starts: it isn't animated, so the fields would otherwise
    /// come back at once, into content still partly transparent.
    @StateObject private var fade = FadeState()
    @State private var runs = 0

    static let distance: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .environment(\.panelFade, fade)
            .opacity(opacity)
            .offset(x: offset)
            .onChange(of: arrival) {
                guard !reduceMotion else { return }
                // The starting place first, unanimated and drawn, then the move from there.
                var start = Transaction()
                start.disablesAnimations = true
                withTransaction(start) {
                    offset = edge == .trailing ? Self.distance : -Self.distance
                    opacity = 0
                    fade.isFadingIn = true
                }
                runs += 1
                let run = runs
                DispatchQueue.main.async {
                    withAnimation(PanelMotion.tab) {
                        offset = 0
                        opacity = 1
                    } completion: {
                        // Not one cut short by a switch straight back.
                        if run == runs { fade.isFadingIn = false }
                    }
                }
            }
    }
}

public extension View {
    /// For a control drawn with the system's materials (a text field, a glass button): hidden while
    /// the content around it fades in, and there at once when that's done. Those materials draw black
    /// while their layer is partly transparent, so fading them in flashed them black. `panelField`,
    /// `fieldRowButton` and `prominentButton` already do this.
    func hiddenWhileFadingIn() -> some View {
        modifier(HiddenWhileFadingIn())
    }
}

private struct HiddenWhileFadingIn: ViewModifier {
    @Environment(\.panelFade) private var fade

    func body(content: Content) -> some View {
        if let fade {
            content.modifier(FadeFollower(fade: fade))
        } else {
            content
        }
    }
}

/// Observes the fade around it, so only the controls waiting for it update when it ends.
private struct FadeFollower: ViewModifier {
    @ObservedObject var fade: FadeState

    func body(content: Content) -> some View {
        content.opacity(fade.isFadingIn ? 0 : 1)
    }
}

extension PanelMotion {
    @MainActor private static var instantUntil = Date.distantPast

    /// Content that appears in the next moment is there at once rather than fading in: a whole page or
    /// tab built anew (Bridge switching tabs) isn't something a click opened, and every group and open
    /// row in it fading in made the switch flicker.
    @MainActor
    public static func revealsInstantly() {
        instantUntil = Date().addingTimeInterval(0.25)
    }

    @MainActor static var isRevealingInstantly: Bool {
        Date() < instantUntil
    }
}

private struct Reveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Bool
    /// Fields and glass buttons in it wait until it's opaque (`hiddenWhileFadingIn`).
    @StateObject private var fade: FadeState
    private let distance: CGFloat
    private let animation: Animation

    init(isOn: Bool, distance: CGFloat = 4, animation: Animation = PanelMotion.reveal) {
        let instantly = PanelMotion.isRevealingInstantly || !isOn
        _shown = State(initialValue: instantly)
        _fade = StateObject(wrappedValue: FadeState(isFadingIn: !instantly))
        self.distance = distance
        self.animation = animation
    }

    func body(content: Content) -> some View {
        content
            .environment(\.panelFade, fade)
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : -distance)
            // Only this view's own state changes in the transaction, so nothing around it is animated.
            .onAppear {
                guard !shown else { return }
                withAnimation(animation) { shown = true } completion: { fade.isFadingIn = false }
            }
    }
}
