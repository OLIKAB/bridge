import AppKit

/// Profiling helpers for the debug hook (`PanelState.installDebugHook`, only with `debugAutomation`
/// on), so a benchmark runs the same way each time without anyone clicking: "click:status|repos|servers"
/// clicks the menu bar item or a tab as a person would (Bridge posts the events itself, with its own
/// Accessibility permission, so the terminal running the benchmark needn't have it), "axping" acts as
/// an accessibility client for 25 s, as Rectangle and the like do, so SwiftUI keeps its accessibility
/// tree current (it costs a quarter of a tab switch then, and almost nothing without a client), and
/// "axcount" writes the size of the panel's accessibility tree to /tmp/bridge-ax.txt.
@MainActor
enum DebugBench {
    static func axCount() {
        guard let window = PanelState.shared.window, window.isVisible else {
            try? "no panel window (trusted \(AXIsProcessTrusted()))\n".write(toFile: "/tmp/bridge-ax.txt", atomically: true, encoding: .utf8)
            return
        }
        var total = 0, offscreen = 0, maxDepth = 0
        var roles: [String: Int] = [:], offRoles: [String: Int] = [:]
        let screenMaxX = (window.screen?.frame.maxX ?? 10000) + 100
        let start = Date()
        func walk(_ element: Any, _ depth: Int) {
            total += 1
            maxDepth = max(maxDepth, depth)
            let object = element as AnyObject
            let role = (object.accessibilityRole?() ).map { $0.rawValue } ?? "?"
            roles[role, default: 0] += 1
            if let frame = object.accessibilityFrame?(), frame.minX > screenMaxX {
                offscreen += 1
                offRoles[role, default: 0] += 1
            }
            for child in (object.accessibilityChildren?() ?? []) { walk(child, depth + 1) }
        }
        walk(window, 0)
        let lines = [
            "total \(total) offscreen \(offscreen) depth \(maxDepth) walk \(Int(Date().timeIntervalSince(start) * 1000)) ms tab \(PanelState.shared.tab)",
            "roles " + roles.sorted { $0.value > $1.value }.map { "\($0.key):\($0.value)" }.joined(separator: " "),
            "offscreen " + offRoles.sorted { $0.value > $1.value }.map { "\($0.key):\($0.value)" }.joined(separator: " "),
        ]
        try? (lines.joined(separator: "\n") + "\n").write(toFile: "/tmp/bridge-ax.txt", atomically: true, encoding: .utf8)
    }

    /// Acts as an accessibility client for `seconds`, as Rectangle and the like do, so SwiftUI keeps its
    /// accessibility tree up to date and a benchmark measures that case every time.
    nonisolated static func axPing(seconds: Double) {
        let pid = ProcessInfo.processInfo.processIdentifier
        Thread.detachNewThread {
            let app = AXUIElementCreateApplication(pid)
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                var value: AnyObject?
                AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
                if let window = value {
                    var children: AnyObject?
                    AXUIElementCopyAttributeValue(window as! AXUIElement, kAXChildrenAttribute as CFString, &children)
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }

    /// "status", "repos", "servers" or "x,y" in global top-left coordinates, with an optional ",hold" in ms.
    static func click(_ spec: String) {
        let parts = spec.split(separator: ",").map(String.init)
        var point: CGPoint?
        var hold = 0.09
        switch parts.first {
        case "status":
            if let button = NSApp.windows.lazy.filter({ $0.className.contains("NSStatusBarWindow") }).compactMap({ findView(NSButton.self, in: $0.contentView) }).first {
                point = center(of: button)
            }
        case "repos", "servers":
            if let window = PanelState.shared.window, let control = findTabs(in: window.contentView) {
                let rect = control.convert(control.bounds, to: nil)
                let half = rect.width / 2
                let local = NSRect(x: rect.minX + (parts.first == "repos" ? 0 : half), y: rect.minY, width: half, height: rect.height)
                point = flipped(window.convertToScreen(local))
            }
        default:
            if parts.count >= 2, let x = Double(parts[0]), let y = Double(parts[1]) { point = CGPoint(x: x, y: y) }
        }
        if parts.count >= 2, let ms = Double(parts.last!), parts.first == "repos" || parts.first == "servers" || parts.first == "status" { hold = ms / 1000 }
        guard let point else { return }
        try? "click \(spec) at \(point)\n".write(toFile: "/tmp/bridge-click.txt", atomically: true, encoding: .utf8)
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
                CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
        }
    }

    private static func findTabs(in view: NSView?) -> NSSegmentedControl? {
        guard let view else { return nil }
        if let control = view as? NSSegmentedControl, control.label(forSegment: 0) == "Repos" { return control }
        for subview in view.subviews { if let match = findTabs(in: subview) { return match } }
        return nil
    }

    private static func center(of view: NSView) -> CGPoint? {
        guard let window = view.window else { return nil }
        return flipped(window.convertToScreen(view.convert(view.bounds, to: nil)))
    }

    /// The center of a Cocoa screen rect in CG's top-left global coordinates.
    private static func flipped(_ rect: NSRect) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: rect.midX, y: primaryHeight - rect.midY)
    }

    private static func findView<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T { return match }
        for subview in view.subviews { if let match = findView(type, in: subview) { return match } }
        return nil
    }
}
