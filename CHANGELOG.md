# Changelog

What changed in each version of Bridge, newest first. Bridge updates itself: when a new version is out, its panel offers Update.

Each version is a `## [version] - date` heading with `### New`, `### Improved` and `### Fixed` lists, written for people who use Bridge. `./build.sh --release` publishes the entry as the GitHub release's notes and refuses a version without one; `swift scripts/make-changelog-page.swift` turns this file into bridge.olikab.com/changelog.

## [1.2.7] - 2026-12-16

### New
- Codex conversations open in a terminal now show in their repository's row, with whether Codex is working, waiting for you or idle, just like Claude Code sessions.
- Earlier sessions: a page with a repository's past Claude Code conversations, named and dated. Click one to pick it up again where you left off. Open it from "Earlier sessions…" under a repository's sessions, or "Claude sessions…" in its right-click menu.

### Improved
- Bridge looks for its own updates while it runs, not only when you open the panel, and tries again within 15 minutes after a failed check, so a new version reaches you the same day.
- A working session's logo now breathes gently instead of turning, so it no longer looks like a loading wheel.
- "Open in" actions name the terminal you picked.

## [1.2.6] - 2026-12-14

### New
- Several GitHub accounts, as in GitHub Desktop: add a work and a personal account (Settings › GitHub accounts), and each repository pushes, pulls and opens pull requests as its own account. Bridge works out which account a repository belongs to, shows its picture when it isn't your default account, and lets you filter the list by account. Your terminals' active `gh` account is never switched.
- Claude Code sessions you have open in a terminal or an editor show in their repository's row, with what they are doing and whether they need you. Click one to jump to its terminal tab.
- When a push is refused, Bridge offers another of your accounts that can push to the repository.

## [1.2.5] - 2026-12-14

### New
- Rearrange repositories by dragging them, like a Mac list: grab a row anywhere and drop it where you want it, also into another group.
- Send feedback… in either tab's ⋯ menu.

### Improved
- A repository you just added gets a small dot after its name until you open it, so it's easy to find.

## [1.2.4] - 2026-12-03

### New
- How much usage your agent has left now sits in the panel's header, and Bridge reads it for Codex and Copilot CLI as well as Claude Code. Its menu shows every limit and when it resets.

### Improved
- Pick the agent from the agent button's right-click menu.
- A shell opened from "Open in" opens in the terminal you chose there.
- The Servers tab uses less energy while it watches your processes.

## [1.2.3] - 2026-12-01

### Improved
- The panel redraws less, so it stays quick with many repositories.

## [1.2.2] - 2026-11-29

### New
- The Bridge window now does everything the panel does: Settings, New project, Clone, Find and Clean up repositories open in it directly.
- Servers shows each process's memory, and can sort by it.

### Improved
- Coding agent sessions get one row per agent at the end of the Servers list.
- A first launch opens the panel, so you can see where Bridge lives in the menu bar.
- Find repositories says when macOS refused access to a folder, or when git is missing.
- Repository rows open at once, and the list scrolls an opened row into view.

### Fixed
- Double-clicking the Bridge window's top bar zooms or minimizes it, and dragging it moves the window.
- Actions in the Bridge window that went through the panel, like opening Settings, did nothing.
- Move to Applications works when /Applications can't be written to.

## [1.2.1] - 2026-11-29

### New
- Bridge offers to trust a folder for Claude Code when a background session can't start there.
- Install with Homebrew: `brew install olikab/tap/bridge`.

### Improved
- Switching tabs and changes of state animate smoothly.

## [1.2.0] - 2026-11-27

### New
- Open Claude Code in VS Code, through its Claude Code extension, instead of a terminal.
- Bridge keeps every agent that can update itself up to date (Claude Code, Codex, Gemini CLI, Copilot CLI), not only Claude Code.

### Improved
- The panel says what it has to say in one line at its top, instead of a bar for each thing.
- A new look for the installer window.

## [1.1.0] - 2026-11-27

### New
- Any project starts from play: Bridge installs what's missing (Node packages, Python virtual environments, gems, Composer packages, the right Node version), starts Docker when needed, and tries again once if a start fails on something missing.
- Apps that need a build first (Rust, Swift, Spring, .NET, Phoenix, Node apps that serve a build) get a build button before play.
- The start command opens as a page, where your agent can look through the project and find the command for you.

### Improved
- A starting server says what it's doing (Installing…, Building 42%, Compiling…) and for how long.

## [1.0.0] - 2026-11-27

The first public release: your git repositories, local servers and coding agents in the macOS menu bar. Commit, pull and push, run a repository's dev server, see what's listening on your ports, and open Claude Code or another agent in your terminal, from one panel.
