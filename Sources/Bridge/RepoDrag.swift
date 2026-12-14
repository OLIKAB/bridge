import AppKit
import Observation
import Shared
import SwiftUI

/// A repository row being dragged in the panel, the way a Mac list rearranges: grab the row anywhere and
/// move it, it lifts and follows the pointer, and the rows around it slide apart where it will land, also
/// in another group. Let go and it settles into that gap; Esc puts it back.
///
/// Drawn by the list itself rather than with the system's drag and drop, which only shows a floating
/// image and a line between rows, after holding the row a moment first. Nothing changes in the layout
/// while dragging: the rows are only offset, so the panel keeps its height, and the order is changed once
/// the row has settled, in one step without animation, when every row already stands where it will be.
///
/// `@Observable` rather than `ObservableObject`, so each row only redraws for what it read: the dragged
/// row for every move of the pointer, the others only when the gap moves.
@MainActor @Observable
final class RepoDrag {
    static let shared = RepoDrag()
    /// The list's coordinate space, in which rows report their frames and the drag its pointer.
    nonisolated static let space = "repoList"
    /// How the rows slide apart and the row settles: quick and without bounce, like a list's.
    nonisolated static let slide = Animation.snappy(duration: 0.26)

    /// The dragged row.
    private(set) var path: String?
    /// How far the dragged row is from its own place.
    private(set) var lift: CGFloat = 0
    /// How far every other row and header stands from its place: up to close the dragged row's own
    /// place, down to open the gap. Keyed by path for rows and `GroupSection.id` for headers.
    private(set) var shifts: [String: CGFloat] = [:]
    /// Why it can't go where it's held, on the row.
    private(set) var hint: String?
    /// The section it would go into when that's another group than its own, whose header lights up.
    private(set) var targetSection: String?
    /// It's going into a folded group: it shrinks away into the header rather than settling in a gap.
    private(set) var vanishing = false
    /// With everything grouped there's no ungrouped section to drag it out to, so one shows while dragging.
    private(set) var showsOutZone = false
    /// The dragged row, drawn again over the list where it's held (`RepoDragGhost`). The row itself
    /// can't follow the pointer far: the lazy stack throws a row away once its place scrolls out of
    /// sight, and the lifted row went with it. The row's own place stays as an empty gap. A picture of
    /// the row was tried first: AppKit's snapshot drew its vibrant text black.
    private(set) var ghost: Repository?
    /// The dragged row's place in the list.
    private(set) var ghostFrame: CGRect = .zero

    func shift(_ key: String) -> CGFloat { shifts[key] ?? 0 }

    /// A click that ends a drag isn't taken for opening the row.
    var suppressesClick: Bool { Date() < suppressClicksUntil }

    @ObservationIgnored private var frames: [String: CGRect] = [:]
    @ObservationIgnored weak var scrollView: NSScrollView?
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var suppressClicksUntil = Date.distantPast
    /// After Esc: keeps the held button from starting the drag again, and keeps the Esc itself from
    /// also closing the panel or clearing the prompt (see `cancelWithEscape`).
    @ObservationIgnored private var cancelMonitor: Any?

    private struct Section {
        let id: String
        let name: String?
        let hasHeader: Bool
        let isFolded: Bool
        /// Without the dragged row.
        let rows: [Repository]
    }

    private enum Target: Equatable {
        case rows(section: Int, landing: Int)
        case folded(section: Int)

        var section: Int {
            switch self {
            case let .rows(section, _), let .folded(section): section
            }
        }
    }

    private struct Session {
        let repo: Repository
        let store: RepoStore
        let groupsShown: Bool
        let ownGroup: String?
        let sections: [Section]
        /// Every header and shown row top to bottom, the dragged one included.
        let flat: [String]
        let index: [String: Int]
        let draggedIndex: Int
        let origin: CGRect
        let bands: [String: Int]
        /// Where the press was, in the list's space.
        let startY: CGFloat
        /// From the scroll view's document to the list's space, so the pointer can be followed while the
        /// list scrolls under it with the mouse standing still.
        let documentOffset: CGFloat?
        var target: Target?
        var monitor: Any?
        var timer: Timer?
    }

    // MARK: Frames

    func setFrame(_ frame: CGRect, for key: String) { frames[key] = frame }
    func forgetFrame(_ key: String) { frames[key] = nil }

    // MARK: Dragging

    func changed(_ repo: Repository, store: RepoStore, groupsShown: Bool, value: DragGesture.Value) {
        if session == nil {
            // Still settling from the last one, or put back with Esc while the button is still down.
            guard path == nil, cancelMonitor == nil else { return }
            begin(repo, store: store, groupsShown: groupsShown, startY: value.startLocation.y, currentY: value.location.y)
        }
        update(gestureY: value.location.y)
    }

    private func begin(_ repo: Repository, store: RepoStore, groupsShown: Bool, startY: CGFloat, currentY: CGFloat) {
        guard let origin = frames[repo.path] else { return }
        let groups = RepoGroups.shared
        var sections = groups.sections(store.visibleRepos) { groups.group(ofRepo: $0.path) }.map { section in
            Section(id: section.id, name: section.name, hasHeader: !section.isOnly,
                    isFolded: !section.isOnly && groups.isCollapsed(section.name, in: .repos), rows: section.items)
        }
        let needsOutZone = groupsShown && !sections.contains { $0.name == nil }
        if needsOutZone {
            sections.append(Section(id: Self.outZoneID, name: nil, hasHeader: true, isFolded: false, rows: []))
        }
        var flat: [String] = []
        for section in sections {
            if section.hasHeader { flat.append(section.id) }
            if !section.isFolded { flat += section.rows.map(\.path) }
        }
        let index = Dictionary(flat.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        guard let draggedIndex = index[repo.path] else { return }
        sections = sections.map { Section(id: $0.id, name: $0.name, hasHeader: $0.hasHeader, isFolded: $0.isFolded, rows: $0.rows.filter { $0 !== repo }) }

        session = Session(repo: repo, store: store, groupsShown: groupsShown, ownGroup: groups.group(ofRepo: repo.path),
                          sections: sections, flat: flat, index: index, draggedIndex: draggedIndex, origin: origin,
                          bands: store.sortBands(), startY: startY, documentOffset: documentY().map { currentY - $0 })
        // The mouse is followed from here on by the app's events, not the row's gesture: a row in a lazy
        // stack can be thrown away while the list scrolls, and its gesture with it.
        session?.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .leftMouseDragged: self.update(gestureY: nil)
            case .leftMouseUp: self.end(commit: true)
            case .keyDown where event.keyCode == 53:
                self.cancelWithEscape()
                return nil
            default: break
            }
            return event
        }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Esc, read from the keyboard's state: while the mouse is held, a key press only
                // reaches the app once the button is let go.
                if CGEventSource.keyState(.combinedSessionState, key: 53) {
                    self.cancelWithEscape()
                } else {
                    self.autoscroll()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        session?.timer = timer
        ghost = repo
        ghostFrame = origin
        path = repo.path
        lift = 0
        showsOutZone = needsOutZone
    }

    private static let outZoneID = "ungrouped"

    /// The pointer's height in the scroll view's document, from the top.
    private func documentY() -> CGFloat? {
        guard let scroll = scrollView, let document = scroll.documentView, let window = scroll.window else { return nil }
        let point = document.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        return document.isFlipped ? point.y : document.bounds.height - point.y
    }

    private func update(gestureY: CGFloat?) {
        guard var session else { return }
        let y: CGFloat
        if let offset = session.documentOffset, let document = documentY() {
            y = document + offset
        } else if let gestureY {
            y = gestureY
        } else {
            return
        }
        lift = y - session.startY
        let target = target(for: session.origin.midY + lift, in: session)
        guard target != session.target else {
            // Held further past where it can go: say why as soon as it's past.
            if case let .rows(i, _) = target { hint = blockReason(i, session) }
            return
        }
        let changedSection = target?.section != session.target?.section && session.target != nil
        session.target = target
        self.session = session
        apply(target, session)
        if changedSection { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    }

    /// An element's frame with the dragged row's own place closed up.
    private func closed(_ key: String, _ session: Session) -> CGRect? {
        guard let frame = frames[key], let index = session.index[key] else { return nil }
        return index > session.draggedIndex ? frame.offsetBy(dx: 0, dy: -session.origin.height) : frame
    }

    private func target(for y: CGFloat, in session: Session) -> Target? {
        // The section whose header's middle is the last one above the pointer; a section whose header
        // has scrolled out of sight above runs from the top.
        var chosen: Int?
        var firstSeen: Int?
        for (i, section) in session.sections.enumerated() {
            let header = section.hasHeader ? closed(section.id, session) : nil
            let seesRows = !section.isFolded && section.rows.contains { frames[$0.path] != nil }
            if section.hasHeader && header == nil && !seesRows { continue }
            if firstSeen == nil { firstSeen = i }
            if let header {
                if header.midY <= y { chosen = i }
            } else if chosen == nil {
                chosen = i
            }
        }
        guard let i = chosen ?? firstSeen else { return nil }
        let section = session.sections[i]
        if section.isFolded { return .folded(section: i) }
        let reorder = session.store.reorder(session.repo, among: section.rows, bands: session.bands)
        return .rows(section: i, landing: reorder.landing(natural(in: section, at: y, session)))
    }

    /// How many of the section's rows are above `y`. Rows not built (out of sight in the lazy stack)
    /// count by their place: those before the first row seen below are above, those after the last
    /// row seen above are below.
    private func natural(in section: Section, at y: CGFloat, _ session: Session) -> Int {
        var natural = 0
        for (r, row) in section.rows.enumerated() {
            guard let frame = closed(row.path, session) else { continue }
            if frame.midY < y {
                natural = r + 1
            } else {
                return max(natural, r)
            }
        }
        return natural
    }

    /// What the rows show for `target`: the gap, the header that lights up and why it can't go further.
    private func apply(_ target: Target?, _ session: Session) {
        let height = session.origin.height
        var gapIndex: Int?
        var reason: String?
        if case let .rows(i, landing) = target {
            let section = session.sections[i]
            if landing < section.rows.count {
                gapIndex = session.index[section.rows[landing].path]
            } else {
                // After the section's last row: before whatever follows it.
                let last = section.rows.last.map(\.path) ?? (section.hasHeader ? section.id : nil)
                gapIndex = last.flatMap { session.index[$0] }.map { $0 + 1 }
            }
            reason = blockReason(i, session)
        }
        var shifts: [String: CGFloat] = [:]
        for (i, key) in session.flat.enumerated() where i != session.draggedIndex {
            var shift: CGFloat = 0
            if i > session.draggedIndex { shift -= height }
            if let gapIndex, i >= gapIndex { shift += height }
            if shift != 0 { shifts[key] = shift }
        }
        self.shifts = shifts
        hint = reason
        let section = target.map { session.sections[$0.section] }
        targetSection = section.flatMap { session.groupsShown && $0.name != session.ownGroup ? $0.id : nil }
    }

    /// Why it can't go where the pointer is in section `i`, while the gap stays short of it.
    private func blockReason(_ i: Int, _ session: Session) -> String? {
        let section = session.sections[i]
        let natural = natural(in: section, at: session.origin.midY + lift, session)
        let reorder = session.store.reorder(session.repo, among: section.rows, bands: session.bands)
        guard let blocker = reorder.blocker(at: natural), section.rows.indices.contains(blocker) else { return nil }
        return session.store.reorderBlocker(session.repo, nextTo: section.rows[blocker])
    }

    /// Where the dragged row settles for `target`, as its lift.
    private func settledLift(_ target: Target, _ session: Session) -> CGFloat {
        let section = session.sections[target.section]
        switch target {
        case .folded:
            guard let header = closed(section.id, session) else { return lift }
            return header.midY - session.origin.midY
        case let .rows(_, landing):
            let top: CGFloat?
            if landing < section.rows.count, let frame = closed(section.rows[landing].path, session) {
                top = frame.minY
            } else if landing > 0, let frame = closed(section.rows[landing - 1].path, session) {
                top = frame.maxY
            } else if section.hasHeader, let header = closed(section.id, session) {
                top = header.maxY
            } else {
                top = nil
            }
            return top.map { $0 - session.origin.minY } ?? lift
        }
    }

    /// Puts the row back. The button may still be down, and the Esc arrives late: both are swallowed.
    private func cancelWithEscape() {
        guard session != nil else { return }
        end(commit: false)
        if let monitor = cancelMonitor { NSEvent.removeMonitor(monitor) }
        var released = false
        cancelMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }
                if released { self.stopCancelMonitor() }
                return nil
            }
            released = true
            // The Esc, if it's still to come, comes with the release.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.stopCancelMonitor() }
            return event
        }
    }

    private func stopCancelMonitor() {
        if let monitor = cancelMonitor { NSEvent.removeMonitor(monitor) }
        cancelMonitor = nil
    }

    func end(commit: Bool) {
        guard let session else { return }
        self.session = nil
        if let monitor = session.monitor { NSEvent.removeMonitor(monitor) }
        session.timer?.invalidate()
        suppressClicksUntil = Date().addingTimeInterval(0.3)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        guard commit, let target = session.target else {
            withAnimation(reduceMotion ? nil : Self.slide) {
                lift = 0
                shifts = [:]
                hint = nil
                targetSection = nil
            } completion: { self.finish(nil) }
            return
        }
        let settled = settledLift(target, session)
        withAnimation(reduceMotion ? nil : Self.slide) {
            lift = settled
            hint = nil
            if case .folded = target { vanishing = true }
        } completion: {
            self.finish {
                let section = session.sections[target.section]
                let natural: Int? = if case let .rows(_, landing) = target { landing } else { nil }
                session.store.place(session.repo, into: session.groupsShown ? section.name : session.ownGroup,
                                    groupsShown: session.groupsShown, among: section.rows, at: natural)
            }
        }
    }

    /// Changes the order (when dropped) and puts every row back in its place in one step: the rows
    /// already stand where the new order puts them, so nothing moves on screen.
    private func finish(_ change: (() -> Void)?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            change?()
            path = nil
            lift = 0
            shifts = [:]
            hint = nil
            targetSection = nil
            vanishing = false
            showsOutZone = false
            ghost = nil
        }
    }

    /// Scrolls the list while the row is held near its top or bottom edge, faster the closer it is.
    private func autoscroll() {
        guard session != nil, let scroll = scrollView, let document = scroll.documentView, let window = scroll.window else { return }
        let point = scroll.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let fromTop = scroll.isFlipped ? point.y : scroll.bounds.height - point.y
        let fromBottom = scroll.bounds.height - fromTop
        let zone: CGFloat = 36
        var speed: CGFloat = 0
        if fromTop < zone { speed = -min((zone - fromTop) / zone, 1.5) * 9 }
        if fromBottom < zone { speed = min((zone - fromBottom) / zone, 1.5) * 9 }
        guard speed != 0 else { return }
        let clip = scroll.contentView
        let maxY = max(0, document.frame.height - clip.bounds.height)
        var origin = clip.bounds.origin
        let target = min(max(origin.y + (document.isFlipped ? speed : -speed), 0), maxY)
        guard target != origin.y else { return }
        origin.y = target
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        update(gestureY: nil)
    }
}

extension View {
    /// A repository row that can be grabbed and moved up and down the list, into another group too
    /// (see `RepoDrag`). `group` is the row's section, and `groupsShown` whether the list is in sections.
    func repoDragRow(_ repo: Repository, groupsShown: Bool, store: RepoStore) -> some View {
        modifier(RepoDragRow(repo: repo, groupsShown: groupsShown, store: store, rowState: ExpandedRepo.shared.row(repo.path)))
    }

    /// A group's header (with the room above it) in a list whose rows are dragged: it moves aside with
    /// the rows, and lights up while a row is held over its group.
    func repoDragHeader(_ id: String) -> some View {
        modifier(RepoDragHeader(id: id))
    }
}

private struct RepoDragRow: ViewModifier {
    let repo: Repository
    let groupsShown: Bool
    let store: RepoStore
    /// Whether the row is open, which is when it can't be dragged: it has a text field, where dragging
    /// selects text. The row's own state rather than the list's (see `ExpandedRepo.Row`).
    @ObservedObject var rowState: ExpandedRepo.Row

    func body(content: Content) -> some View {
        let drag = RepoDrag.shared
        let isDragged = drag.path == repo.path
        // Drawn by `RepoDragGhost` while dragged; the row itself only keeps its place (and its gesture).
        let isLifted = isDragged && drag.ghost == nil
        let shift = isDragged ? 0 : drag.shift(repo.path)
        content
            .background { if isLifted { LiftedBackground() } }
            .overlay(alignment: .trailing) {
                if isLifted, let hint = drag.hint {
                    BlockedHint(reason: hint)
                        .padding(.trailing, 14)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isLifted ? drag.hint : nil)
            .scaleEffect(isLifted && drag.vanishing ? 0.92 : 1)
            .opacity(isDragged && (drag.vanishing || !isLifted) ? 0 : 1)
            .offset(y: isLifted ? drag.lift : shift)
            .animation(isDragged ? nil : RepoDrag.slide, value: shift)
            .zIndex(isDragged ? 1 : 0)
            .simultaneousGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named(RepoDrag.space))
                    .onChanged { drag.changed(repo, store: store, groupsShown: groupsShown, value: $0) }
                    .onEnded { _ in drag.end(commit: true) },
                including: rowState.isExpanded ? .subviews : .all
            )
            // Outside the offset, so it's the row's place in the list, not where it's drawn.
            .reportsDragFrame(repo.path)
            .accessibilityAction(named: "Move up") { move(by: -1) }
            .accessibilityAction(named: "Move down") { move(by: 1) }
    }

    /// The same as a drag one place up or down, for VoiceOver.
    private func move(by step: Int) {
        let order = store.sortedRepos
        guard let index = order.firstIndex(where: { $0 === repo }), order.indices.contains(index + step) else { return }
        let target = order[index + step]
        guard store.reorderBlocker(repo, nextTo: target) == nil else { return }
        store.move(repo, nextTo: target, after: step > 0)
    }
}

private struct RepoDragHeader: ViewModifier {
    let id: String

    func body(content: Content) -> some View {
        let drag = RepoDrag.shared
        let shift = drag.shift(id)
        content
            .offset(y: shift)
            .animation(RepoDrag.slide, value: shift)
            .reportsDragFrame(id)
    }
}

extension View {
    /// Keeps `RepoDrag` told where this row or header is in the list. Read again whenever it appears:
    /// the panel's views stay alive while it's closed and disappear and appear again with it, and a
    /// frame that didn't change since isn't reported again by `onGeometryChange`, so rows forgotten on
    /// closing stayed unknown and couldn't be dragged.
    fileprivate func reportsDragFrame(_ key: String) -> some View {
        background {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .named(RepoDrag.space))
                Color.clear
                    .onAppear { RepoDrag.shared.setFrame(frame, for: key) }
                    .onChange(of: frame) { _, frame in RepoDrag.shared.setFrame(frame, for: key) }
                    .onDisappear { RepoDrag.shared.forgetFrame(key) }
            }
        }
    }
}

extension View {
    /// The header's own line lit while a row is held over its group, as a sidebar lights a drop target.
    func repoDragTarget(_ id: String) -> some View {
        modifier(RepoDragTargetHighlight(id: id))
    }
}

private struct RepoDragTargetHighlight: ViewModifier {
    let id: String

    func body(content: Content) -> some View {
        content.background {
            if RepoDrag.shared.targetSection == id {
                Color.clear
                    .panelBackground(Color.accentColor.opacity(0.18))
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Where a row is dragged out of its group while every repository is in one: the ungrouped section's
/// header, with a line where the row will go.
struct RepoDragOutZone: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 14)
                Text("Other")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                    .padding(.vertical, 4)
                    .repoDragTarget("ungrouped")
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
            }
            .repoDragHeader("ungrouped")
            Text("Drop here to take it out of its group")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 14)
                .padding(.vertical, 9)
        }
    }
}

/// Finds the scroll view the list is in, for scrolling it while a row is held at its edge.
struct RepoDragScrollFinder: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {}

    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let scroll = enclosingScrollView { RepoDrag.shared.scrollView = scroll }
        }
    }
}

/// Why a row can't go where it's held, on the row: small, in a capsule.
private struct BlockedHint: View {
    let reason: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "nosign")
                .foregroundStyle(.secondary)
            Text(reason)
        }
        .font(.caption)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .glassCapsule()
        .fixedSize()
    }
}

/// Under a lifted row: the panel's own highlight shape, filled, with a shadow. A material here made the
/// whole panel's glass look different while dragging.
private struct LiftedBackground: View {
    var body: some View {
        Color.clear
            .panelBackground(Color(nsColor: .windowBackgroundColor))
            .overlay { Color.clear.panelBackground(.quaternary) }
            .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
            .padding(.horizontal, 6)
            .padding(.vertical, PanelMotion.highlightGap)
    }
}

/// The dragged row where it's held, over the list (see `RepoDrag.ghost`): its top line, as under the
/// pointer, drawn by `line`. Only this view reads the pointer's every move.
struct RepoDragGhost<Line: View>: View {
    @ViewBuilder let line: (Repository) -> Line

    var body: some View {
        let drag = RepoDrag.shared
        if let repo = drag.ghost {
            let frame = drag.ghostFrame
            line(repo)
                // As `RepoRow` pads its top line.
                .padding(.leading, 8)
                .padding(.trailing, 6)
                .padding(.vertical, 7)
                .padding(.horizontal, 6)
                .frame(width: frame.width, height: frame.height, alignment: .top)
                .background { LiftedBackground() }
                .overlay(alignment: .trailing) {
                    if let hint = drag.hint {
                        BlockedHint(reason: hint)
                            .padding(.trailing, 14)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.12), value: drag.hint)
                .scaleEffect(drag.vanishing ? 0.92 : 1)
                .opacity(drag.vanishing ? 0 : 1)
                .offset(x: frame.minX, y: frame.minY + drag.lift)
                .allowsHitTesting(false)
        }
    }
}
