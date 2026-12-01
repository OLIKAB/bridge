import AppKit
import Shared
import SwiftUI

/// What a listening process is, said the same way in its row and in the usage breakdown: a logo,
/// a name and, for a tool, the folder it runs in. A tool running in a project (Claude Code in a
/// repository) was titled after the project, so three Claude Code sessions in Bridge's folder read
/// "bridge", "bridge", "bridge", and an app's helper read "Discord Helper (Renderer)".
struct ProcessIdentity {
    enum Mark {
        case framework(Framework)
        case agent(any CodingAgent)
        /// The app a process belongs to, by the path of its outermost bundle.
        case app(String)
        /// A part of macOS without an app of its own (rapportd, a daemon in /usr/libexec).
        case system
        case none
    }

    let mark: Mark
    let name: String
    /// Where a tool runs: the folder it was started in, in grey beside the name.
    let place: String?

    @MainActor init(_ process: ListeningProcess) {
        let folder = Self.isProject(process) && process.title != process.name ? process.title : nil
        if let agent = Self.agent(running: process) {
            mark = .agent(agent)
            name = agent.name
            place = folder
        } else if let framework = process.framework {
            mark = .framework(framework)
            name = process.title
            place = nil
        } else if let app = Self.app(containing: process.executable) {
            mark = .app(app)
            name = FileManager.default.displayName(atPath: app).replacingOccurrences(of: ".app", with: "")
            place = nil
        } else if Self.isPartOfMacOS(process.executable) {
            mark = .system
            name = process.name
            place = nil
        } else {
            mark = .none
            name = process.name
            place = folder
        }
    }

    @MainActor private static var projectFolders: [String: Bool] = [:]

    /// Whether the folder a tool runs in is a project worth naming beside it: one with a package, or
    /// a git repository. Steam's helper runs in its bundle's Contents/MacOS, which named it "MacOS".
    /// Looked up once per folder, as rows are drawn on every scan.
    @MainActor private static func isProject(_ process: ListeningProcess) -> Bool {
        if process.packageName != nil { return true }
        guard let root = process.projectRoot, root != "/", root != NSHomeDirectory() else { return false }
        if let known = projectFolders[root] { return known }
        let library = NSHomeDirectory() + "/Library/"
        let isProject = !root.hasPrefix(library) && !root.contains(".app/")
            && FileManager.default.fileExists(atPath: root + "/.git")
        projectFolders[root] = isProject
        return isProject
    }

    /// The coding agent a process is, by its command: the binary itself (Claude Code, Codex) or the
    /// script a runtime runs (Gemini CLI and Copilot CLI are Node scripts, so the process is "node").
    static func agent(running process: ListeningProcess) -> (any CodingAgent)? {
        let words = process.command.split(separator: " ").prefix(2)
            .map { String($0.split(separator: "/").last ?? $0) }
        let names = Set([process.name, URL(fileURLWithPath: process.executable).lastPathComponent] + words)
        return CodingAgents.all.first { names.contains($0.commandName) }
    }

    /// The outermost app bundle around an executable, so a helper deep in Discord.app is Discord. A
    /// bundle needn't end in .app: Steam runs from Steam.AppBundle/Steam, so without one, the folder
    /// holding the executable's Contents/MacOS is the bundle.
    private static func app(containing executable: String) -> String? {
        if let range = executable.range(of: ".app/") {
            return String(executable[..<range.lowerBound]) + ".app"
        }
        guard let range = executable.range(of: "/Contents/MacOS/") else { return nil }
        return String(executable[..<range.lowerBound])
    }

    private static func isPartOfMacOS(_ executable: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/usr/bin/"].contains(where: executable.hasPrefix)
    }
}

/// A process's logo at the size of the rows' logos: the framework's in its brand color, the
/// agent's in its tint, the app's own icon, or a grey terminal for anything else.
struct ProcessMark: View {
    let mark: ProcessIdentity.Mark
    var size: CGFloat = 14

    @MainActor private static var appIcons: [String: NSImage] = [:]

    var body: some View {
        switch mark {
        case let .framework(framework):
            FrameworkLogo(framework: framework, size: size)
        case let .agent(agent):
            Image(nsImage: agent.logo)
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .foregroundStyle(agent.tint)
                .frame(width: size, height: size)
        case let .app(path):
            Image(nsImage: Self.icon(path))
                .resizable()
                .scaledToFit()
                // App icons carry a margin of their own, so they're drawn a little larger to look as big.
                .frame(width: size + 2, height: size + 2)
                .frame(width: size, height: size)
        case .system:
            Image(systemName: "apple.logo")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.secondary)
                .frame(width: size - 2, height: size - 2)
                .frame(width: size, height: size)
        case .none:
            FrameworkLogo(framework: nil, size: size)
        }
    }

    /// The installed app with the bundle's identifier first (Steam's inner bundle has none of its own
    /// to show, and the Finder draws a folder for a bundle without .app), then the icon file the
    /// bundle names, then whatever the Finder shows for it.
    @MainActor private static func icon(_ path: String) -> NSImage {
        if let cached = appIcons[path] { return cached }
        let bundle = Bundle(path: path)
        var icon: NSImage?
        if let id = bundle?.bundleIdentifier, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            icon = NSWorkspace.shared.icon(forFile: app.path)
        } else if let name = bundle?.infoDictionary?["CFBundleIconFile"] as? String,
                  let url = bundle?.url(forResource: name, withExtension: name.hasSuffix(".icns") ? nil : "icns") {
            icon = NSImage(contentsOf: url)
        }
        // Drawn once into a bitmap, at the size the rows draw it (`size` + 2): Icon Services drew the
        // icon again on every update of a row.
        let result = (icon ?? NSWorkspace.shared.icon(forFile: path)).rasterized(16)
        appIcons[path] = result
        return result
    }
}
