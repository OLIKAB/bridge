// The parts of scripts/panel.sh a shell can't do: posting to Bridge's debug hook (`PanelState.installDebugHook`),
// finding its windows and moving the pointer. Compiled by panel.sh into .build/, so it isn't written anew each time.
//
//   panel-tool post <command>          e.g. click:status, tab:servers, page:newProject, back, dump
//   panel-tool windows                 one line per window on screen: <panel|window> <x> <y> <width> <height>
//   panel-tool move <x> <y>            global points from the top left, as `windows` prints them
//   panel-tool permissions             what macOS lets this terminal do, a line for each
import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

switch arguments.first {
case "post" where arguments.count == 2:
    DistributedNotificationCenter.default().postNotificationName(
        .init("com.olikab.bridge.debug"), object: arguments[1], userInfo: nil, deliverImmediately: true)

case "windows":
    let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.olikab.bridge").map(\.processIdentifier))
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for info in list {
        guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds),
              // The menu bar item is a window too, and tooltips are small ones of their own.
              rect.height > 60, rect.width > 200 else { continue }
        let layer = info[kCGWindowLayer as String] as? Int ?? 0
        print(layer == 0 ? "window" : "panel", Int(rect.minX), Int(rect.minY), Int(rect.width), Int(rect.height))
    }

case "move" where arguments.count == 3:
    guard let x = Double(arguments[1]), let y = Double(arguments[2]) else { fail("move needs two numbers") }
    guard AXIsProcessTrusted() else { fail("This terminal needs Accessibility (System Settings › Privacy & Security) to move the pointer.") }
    let source = CGEventSource(stateID: .hidSystemState)
    // Two moves: a view that has just appeared under a still pointer only notices it once it moves.
    for point in [CGPoint(x: x - 3, y: y), CGPoint(x: x, y: y)] {
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(40_000)
    }

case "permissions":
    print("terminal, Screen Recording (shot):", CGPreflightScreenCaptureAccess() ? "yes" : "NO")
    print("terminal, Accessibility (hover):", AXIsProcessTrusted() ? "yes" : "NO")

default:
    fail("usage: panel-tool post <command> | windows | move <x> <y> | permissions")
}
