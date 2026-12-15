import Shared
import SwiftUI

/// A form shown as a page of the menu bar panel, in place of the list, the way Control Center opens
/// Wi-Fi or Bluetooth in its own panel rather than in a window over it. A popover from a menu bar panel
/// is a window over a window: it could open off screen, and Esc and focus went to the wrong one.
enum PanelPage: Hashable {
    case newProject, clone, importRepos, cleanUp, settings
    /// The settings page as a new user first sees it (`SettingsPage.isFirstRun`).
    case setup
    /// How the repository at `path` is started (`StartCommandEditor`). A page rather than a popover on its
    /// row: a field in a popover is drawn dark, unlike the panel's on its glass, and the form had grown
    /// (apps, scripts, the agent's search) past what a popover holds well.
    case startCommand(path: String)
    /// Send feedback (`FeedbackForm`), from either tab's ⋯ menu.
    case feedback
    /// Every Claude Code conversation in the repository at `path`, earlier ones included
    /// (`SessionHistoryPage`): the open row lists only those going on now.
    case sessions(path: String)

    var title: String {
        switch self {
        case .newProject: "New project"
        case .clone: "Clone repository"
        case .importRepos: "Find repositories"
        case .cleanUp: "Clean up repositories"
        case .settings: "Settings"
        case .setup: "Set up Bridge"
        // The repository's name, as the page is about that one and says so nowhere else.
        case .startCommand(let path): "Start \((path as NSString).lastPathComponent)"
        case .feedback: "Send feedback"
        case .sessions(let path): "Sessions in \((path as NSString).lastPathComponent)"
        }
    }
}

extension PanelPage: Identifiable {
    var id: Self { self }
}

/// Opens a page wherever the view is: the menu bar panel shows it in place of its list, the main window
/// in a sheet over itself (`openPage` in the environment). Asking the panel to open a page from the window
/// did nothing while the window was in front, and the window's own popovers for the same forms differed.
struct OpenPageAction {
    let handler: @MainActor (PanelPage) -> Void

    @MainActor func callAsFunction(_ page: PanelPage) { handler(page) }
}

extension EnvironmentValues {
    @Entry var openPage = OpenPageAction { PanelState.shared.open($0) }
}

/// What each page shows, the same in the panel and in the window's sheet. `close` goes back (or closes
/// the sheet); `go` moves on to another page (from the first-run settings to finding repositories).
struct PanelPageContent: View {
    let page: PanelPage
    let store: RepoStore
    let close: () -> Void
    let go: (PanelPage) -> Void

    var body: some View {
        switch page {
        case .newProject: NewProjectForm(store: store, dismiss: close)
        case .clone: CloneRepositoryForm(store: store, dismiss: close)
        case .importRepos:
            ImportRepositoriesForm(store: store) { result in
                close()
                if let result { PanelNotice.shared.message = result }
            }
        case .cleanUp:
            CleanUpRepositoriesForm(store: store) { failure in
                close()
                if let failure { PanelNotice.shared.message = failure }
            }
        case .settings: SettingsPage(store: store, done: close)
        // On to finding repositories in place: back to an empty list first was one more click.
        case .setup: SettingsPage(store: store, isFirstRun: true) { go(.importRepos) }
        case .startCommand(let path):
            if let repo = store.repos.first(where: { $0.path == path }) {
                StartCommandEditor(repo: repo, dismiss: close)
            }
        case .feedback: FeedbackForm(store: store, dismiss: close)
        case .sessions(let path): SessionHistoryPage(repoPath: path)
        }
    }
}

extension View {
    /// The main window's pages: each in a sheet, laid out as in the panel (`PanelPageContent`) with the
    /// title on top and a way out where a sheet has it. Sets `openPage` for everything inside.
    func windowPages(_ page: Binding<PanelPage?>, store: RepoStore) -> some View {
        environment(\.openPage, OpenPageAction { page.wrappedValue = $0 })
            .sheet(item: page) { shown in
                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        // Esc closes it too, as it backs out of a page in the panel.
                        Button(shown == .settings ? "Done" : "Cancel") { page.wrappedValue = nil }
                            .keyboardShortcut(.cancelAction)
                    }
                    .overlay { Text(shown.title).font(.headline).allowsHitTesting(false) }
                    .padding(12)
                    PanelDivider()
                    PanelPageContent(page: shown, store: store, close: { page.wrappedValue = nil },
                                     go: { page.wrappedValue = $0 })
                }
                .frame(width: 460)
                .glassButtons()
            }
    }
}

extension View {
    /// Gives a page's field the keyboard as the page comes up, so typing starts there without a click.
    /// A moment after it appears rather than in `onAppear`: pages open from a menu (+, a row's right-click
    /// menu), and as a menu closes macOS gives the keyboard back to the view that had it, the panel's
    /// prompt field, which undid a focus set in `onAppear`.
    func focusesWhenShown(_ focus: @escaping @MainActor () -> Void) -> some View {
        task {
            try? await Task.sleep(for: .milliseconds(80))
            focus()
        }
    }
}

/// The top of a page: back to the list on the left, where Control Center's back arrow is, and the
/// page's title in the middle. It takes the place of the tabs, so it's clear the list is one step back.
struct PanelPageHeader: View {
    let title: String
    let back: () -> Void

    var body: some View {
        HStack {
            Button(action: back) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Repos")
                }
                .padding(.horizontal, 6)
                .frame(height: 24)
            }
            .buttonStyle(.panel)
            // Esc goes back too, as it backs out of everything else in the panel.
            .keyboardShortcut(.cancelAction)
            Spacer()
        }
        .overlay {
            Text(title)
                .font(.headline)
                .allowsHitTesting(false)
        }
        .padding(12)
    }
}
