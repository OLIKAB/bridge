import AppKit
import Foundation
import Shared

/// One of the GitHub CLI's logins on github.com. gh keeps several (`gh auth login` adds another) and
/// one of them is active: the one `gh` uses in a terminal.
struct GitHubLogin: Equatable, Hashable, Sendable, Identifiable {
    let login: String
    let isActive: Bool
    /// False when GitHub refused its token ("error", revoked or expired): the account needs logging in
    /// again. Offline gh's check times out ("timeout"), which says nothing about the token. Either way
    /// the account is still listed: dropping it took its repositories' config out after a launch without
    /// network, and pushes then went as whichever account the keychain had.
    var works = true

    var id: String { login }

    /// `gh auth status --json hosts`, `{"hosts":{"github.com":[{"state":"success","active":true,"login":"…"}]}}`.
    static func parse(statusJSON: String) -> [GitHubLogin]? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(statusJSON.utf8)) as? [String: Any],
              let hosts = json["hosts"] as? [String: Any] else { return nil }
        let entries = hosts["github.com"] as? [[String: Any]] ?? []
        return entries.compactMap { entry in
            guard let login = entry["login"] as? String, !login.isEmpty else { return nil }
            return GitHubLogin(login: login, isActive: entry["active"] as? Bool ?? false, works: entry["state"] as? String != "error")
        }
    }
}

/// Which of the user's GitHub accounts a repository is worked on as. Plain values, so it can be tested:
/// a wrong answer doesn't look broken, the push just fails with a 403 or goes out as the wrong person.
enum GitHubAccountChoice {
    /// The account picked by hand while it's still logged in; else the one the repository's owner is
    /// (a personal repository); else the one in the owner's organization (the default one if several
    /// are); else the default.
    static func account(owner: String?, chosen: String?, logins: [String], organizations: [String: [String]],
                        defaultLogin: String?) -> String? {
        if let chosen, let match = logins.first(where: { same($0, chosen) }) { return match }
        if let owner {
            if let match = logins.first(where: { same($0, owner) }) { return match }
            let members = logins.filter { login in organizations[login]?.contains { same($0, owner) } == true }
            if let defaultLogin, members.contains(where: { same($0, defaultLogin) }) { return defaultLogin }
            if let first = members.first { return first }
        }
        return defaultLogin
    }

    /// The account a repository counts as for the list's account filter and its mark: on GitHub the
    /// account it's worked on as; elsewhere the one it was put in while it's logged in, or the default.
    static func listAccount(gitHubAccount: String?, isOnGitHub: Bool, picked: String?, logins: [String], defaultLogin: String?) -> String? {
        if isOnGitHub { return gitHubAccount }
        if let picked, let match = logins.first(where: { same($0, picked) }) { return match }
        return defaultLogin
    }

    /// Whether a repository of `listAccount`'s shows with the account filter at `shown` (nil: every account).
    static func shows(listAccount: String?, shown: String?) -> Bool {
        guard let shown else { return true }
        return listAccount.map { same($0, shown) } ?? false
    }

    /// The owner in `owner/repo`, an https or SSH URL to github.com, or nil for anything else.
    static func owner(of repository: String) -> String? {
        var text = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("://") || text.hasPrefix("git@") {
            guard let page = Repository.webPage(forRemoteURL: text), page.host?.lowercased() == "github.com" else { return nil }
            text = page.pathComponents.filter { $0 != "/" }.joined(separator: "/")
        }
        let parts = text.split(separator: "/")
        return parts.count == 2 ? String(parts[0]) : nil
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
}

/// What git says when GitHub turns a push, pull or fetch away because the account it went as has no
/// access: worth asking whether another of the user's accounts has.
enum GitHubAccessDenial {
    static func isDenied(_ message: String) -> Bool {
        let text = message.lowercased()
        // Through gh's helper an account without access ends with git asking for a password it can't
        // ask for, rather than with GitHub's "not found".
        return ["denied to ", "error: 403", "repository not found", "authentication failed for",
                "could not read password for 'https://", "could not read username for 'https://"].contains { text.contains($0) }
    }
}

/// The user's GitHub accounts, as the GitHub CLI has them, and which one each repository uses.
///
/// Bridge never switches gh's active account (that would change what `gh` does in every terminal):
/// each `gh` it runs for another account gets that account's token in `GH_TOKEN`, read from gh when
/// needed and kept only in memory. Git itself goes through gh too for those repositories: Bridge
/// writes the account into the repository's own config (`credential.https://github.com.username` and
/// gh as the credential helper, which answers with the token of the account named), so a push from a
/// terminal or an agent goes out as the same account as one from Bridge. That's every repository on
/// GitHub over HTTPS once there are two accounts (see `apply`), and none with one account, where
/// nothing is written at all and what was written is taken out again.
@MainActor
final class GitHubAccounts: ObservableObject {
    static let shared = GitHubAccounts()

    @Published private(set) var logins: [GitHubLogin] = []
    /// Each account's organizations, for telling whose a repository is.
    /// Kept between launches, so a launch without network still knows them.
    @Published private(set) var organizations: [String: [String]] = UserDefaults.standard.dictionary(forKey: "gitHubAccountOrganizations") as? [String: [String]] ?? [:] {
        didSet { UserDefaults.standard.set(organizations, forKey: "gitHubAccountOrganizations") }
    }
    /// The account picked by hand for a repository, by path.
    @Published private(set) var chosen: [String: String] = UserDefaults.standard.dictionary(forKey: "repositoryGitHubAccounts") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(chosen, forKey: "repositoryGitHubAccounts") }
    }
    /// The account new repositories, clones and lists use, picked in Settings; gh's active one until then.
    @Published private(set) var preferredDefault = UserDefaults.standard.string(forKey: "gitHubDefaultAccount") {
        didSet { UserDefaults.standard.set(preferredDefault, forKey: "gitHubDefaultAccount") }
    }
    @Published private(set) var isLoading = false
    /// The list's account filter ("Show only" in the ⋯ menu): only its repositories show, and Clone and
    /// Publish start from it. Nil shows every account's.
    @Published var shownAccount = UserDefaults.standard.string(forKey: "shownGitHubAccount") {
        didSet { UserDefaults.standard.set(shownAccount, forKey: "shownGitHubAccount") }
    }
    /// Each account's picture, round and small enough for a menu line.
    @Published private(set) var avatars: [String: NSImage] = [:]
    /// Whether gh's logins have been read: until then nothing is written or taken out of a config, as
    /// the repositories' remotes come in before gh answers.
    private var hasLoaded = false

    weak var store: RepoStore?
    private var tokens: [String: (token: String, at: Date)] = [:]
    /// Repositories whose config Bridge wrote an account into, so only those are looked at again
    /// when it's no longer needed there (the account went, or became the default).
    private var configured = Set(UserDefaults.standard.stringArray(forKey: "gitHubConfiguredRepositories") ?? []) {
        didSet { UserDefaults.standard.set(Array(configured), forKey: "gitHubConfiguredRepositories") }
    }
    private init() {}

    var hasSeveral: Bool { logins.count > 1 }

    var defaultLogin: String? {
        if let preferredDefault, let match = logins.first(where: { $0.login.caseInsensitiveCompare(preferredDefault) == .orderedSame }) {
            return match.login
        }
        return (logins.first(where: \.isActive) ?? logins.first)?.login
    }

    private var activeLogin: String? { logins.first(where: \.isActive)?.login }
    private var refreshAgain = false

    // MARK: Loading

    /// Reads gh's logins and, with more than one, each one's organizations; then puts the right account
    /// in each repository's config.
    func refresh() {
        // One asked for while another runs goes again after it: the one running may have read gh before
        // a logout, which would otherwise leave the account listed and in its repositories' config.
        guard !isLoading else { return refreshAgain = true }
        isLoading = true
        Task {
            defer {
                isLoading = false
                if refreshAgain {
                    refreshAgain = false
                    refresh()
                }
            }
            let cli = await Task.detached { HostCLI(host: GitHosts.gitHub) }.value
            guard cli.isInstalled else {
                logins = []
                return
            }
            let result = await cli.run(["auth", "status", "--hostname", "github.com", "--json", "hosts"], timeout: 15)
            // Exits non-zero when one of the logins fails, and still prints the JSON.
            guard let found = GitHubLogin.parse(statusJSON: result.stdout) else { return }
            if found != logins {
                logins = found
                tokens = tokens.filter { key, _ in found.contains { $0.login == key } }
            }
            // The default is pinned as soon as it's known: `gh auth login` makes the account it adds the
            // active one, and following that would move every repository with an owner of no account's
            // (and new clones and lists) over to the account just added.
            if preferredDefault == nil, let first = found.count == 1 ? found.first : found.first(where: \.isActive) {
                preferredDefault = first.login
            }
            loadAvatars(for: found.map(\.login))
            if hasSeveral {
                var orgs: [String: [String]] = [:]
                for login in found {
                    let cli = await self.cli(for: login.login)
                    let fetched = await GitHosts.gitHub.groups(cli)
                    // An empty answer is also what a failed one looks like (offline): the last known ones
                    // stay, or every organization's repository would be moved to the default account.
                    orgs[login.login] = fetched.isEmpty ? organizations[login.login] ?? [] : fetched
                }
                organizations = orgs
                loadAvatars(for: orgs.values.flatMap { $0 })
            }
            hasLoaded = true
            applyToAll()
        }
    }

    /// `gh` set up to act as `login` (the default account when nil). With one account, or for the
    /// active one, it's plain `gh`, as before there were accounts.
    /// When that account's token can't be had, every command fails saying so, rather than going out as
    /// gh's active account: a repository created, organizations read or push access checked as the
    /// wrong account looked like it worked.
    func cli(for login: String?) async -> HostCLI {
        var cli = await Task.detached { HostCLI(host: GitHosts.gitHub) }.value
        guard hasSeveral, let login = login ?? defaultLogin, login != activeLogin else { return cli }
        if let token = await token(for: login, cli: cli) {
            cli.extraEnvironment = ["GH_TOKEN": token]
        } else {
            cli.failure = "Couldn't get \(login)'s login from the GitHub CLI. Log in again with `gh auth login`."
        }
        return cli
    }

    /// A host's command line as the account of `repo` (GitLab's as it is).
    func cli(for host: any GitHost, repo: Repository) async -> HostCLI {
        guard host.id == GitHosts.gitHub.id else { return await Task.detached { HostCLI(host: host) }.value }
        return await cli(for: account(for: repo))
    }

    /// gh refreshes a token that's about to expire when asked, so it's asked again after a while.
    private func token(for login: String, cli: HostCLI) async -> String? {
        if let cached = tokens[login], Date().timeIntervalSince(cached.at) < 30 * 60 { return cached.token }
        let result = await cli.run(["auth", "token", "--hostname", "github.com", "--user", login], timeout: 15)
        let token = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.succeeded, !token.isEmpty else { return nil }
        tokens[login] = (token, Date())
        return token
    }

    // MARK: The list

    /// The account filtered to, while it's still logged in and there's more than one.
    var shownLogin: String? {
        guard hasSeveral, let shownAccount else { return nil }
        return logins.first { $0.login.caseInsensitiveCompare(shownAccount) == .orderedSame }?.login
    }

    /// The account a form acts as to begin with: the one filtered to, else the default.
    var startingLogin: String? { shownLogin ?? defaultLogin }

    /// The account whose list a repository is in: on GitHub the one it's worked on as; elsewhere (only on
    /// this Mac, GitLab) the one it was put in, or the default.
    func listAccount(for repo: Repository) -> String? {
        let onGitHub = repo.host?.id == GitHosts.gitHub.id
        return GitHubAccountChoice.listAccount(gitHubAccount: onGitHub ? account(for: repo) : nil, isOnGitHub: onGitHub,
                                               picked: chosen[repo.path], logins: logins.map(\.login), defaultLogin: defaultLogin)
    }

    /// A repository added by hand while the list is filtered to an account goes in that account, so it
    /// doesn't vanish from the list it was added to, unless it's on GitHub, where its owner decides.
    /// One on GitHub that belongs to another account clears the filter instead, as it would vanish too.
    func placeNew(_ repo: Repository) async {
        guard let shown = shownLogin, chosen[repo.path] == nil else { return }
        let urls = await Git.run(["config", "--get-regexp", #"^remote\..*\.url$"#], in: repo.path).stdout
            .split(separator: "\n").compactMap { $0.split(separator: " ").last.map(String.init) }
        guard let gitHubURL = urls.first(where: { $0.lowercased().contains("github.com") }) else {
            chosen[repo.path] = shown
            return
        }
        if account(forRepository: gitHubURL) != shown { shownAccount = nil }
    }

    /// The pictures of accounts and organizations (GitHub serves both at github.com/<name>.png), each
    /// asked for once a session; one that doesn't load keeps the person symbol.
    func loadAvatars(for names: [String]) {
        for name in names where avatarsRequested.insert(name.lowercased()).inserted {
            guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://github.com/\(encoded).png?size=64") else { continue }
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data) else { return }
                avatars[name] = Self.round(image, side: 16)
            }
        }
    }

    private var avatarsRequested = Set<String>()

    /// A bitmap, so a menu and the header draw it as it is rather than scaling the original each time.
    private static func round(_ image: NSImage, side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(ovalIn: rect).addClip()
            image.draw(in: rect)
            return true
        }.rasterized(side)
    }

    // MARK: Which account

    /// The account a repository on GitHub is worked on as, or nil when it isn't on GitHub or there are no accounts.
    func account(for repo: Repository) -> String? {
        guard repo.host?.id == GitHosts.gitHub.id else { return nil }
        let owner = repo.hostedName.flatMap { $0.split(separator: "/").first.map(String.init) }
        return account(owner: owner, path: repo.path)
    }

    /// The account for a repository with this owner (from `owner/repo` or a URL), for cloning.
    func account(forRepository repository: String) -> String? {
        account(owner: GitHubAccountChoice.owner(of: repository), path: nil)
    }

    private func account(owner: String?, path: String?) -> String? {
        GitHubAccountChoice.account(owner: owner, chosen: path.flatMap { chosen[$0] }, logins: logins.map(\.login),
                                    organizations: organizations, defaultLogin: defaultLogin)
    }

    /// Whether the account was picked by hand for this repository rather than worked out.
    func isChosen(_ repo: Repository) -> Bool { chosen[repo.path] != nil }

    /// The account the repository would get without a pick.
    func automaticAccount(for repo: Repository) -> String? {
        let owner = repo.hostedName.flatMap { $0.split(separator: "/").first.map(String.init) }
        return GitHubAccountChoice.account(owner: owner, chosen: nil, logins: logins.map(\.login),
                                           organizations: organizations, defaultLogin: defaultLogin)
    }

    /// Picks the account for a repository (nil goes back to working it out) and writes it into its config.
    func choose(_ login: String?, for repo: Repository) async {
        chosen[repo.path] = login
        await apply(to: repo)
    }

    /// Before a repository is on GitHub (publishing) or in Bridge (cloning): the account it's made with,
    /// written into its config already when the folder is there, as publishing ends with a push.
    func prepare(_ login: String, forPath path: String) async {
        chosen[path] = login
        guard hasSeveral, FileManager.default.fileExists(atPath: path + "/.git") else { return }
        let helper = await Self.localValue("\(Self.section).helper", in: path)
        let written = await Self.localValue(Self.accountMarker, in: path)
        let ownSetup = await Self.hasOwnSetup(in: path, helper: helper)
        if written != nil || !ownSetup {
            await Self.writeAccount(login, in: path)
            configured.insert(path)
        }
    }

    func setDefault(_ login: String) {
        preferredDefault = login
        applyToAll()
    }

    // MARK: The repository's config

    // Commit identity is left to git (`includeIf` per folder, or the global one). An email per account,
    // written into each repository, was tried and dropped: it had to be typed for every account, and
    // in a repository it overrode `includeIf`, which those with a work and a personal account often have.
    private static let section = "credential.https://github.com"
    private static let accountMarker = "bridge.githubAccount"

    func applyToAll() {
        guard let store else { return }
        let repos = store.repos.filter { $0.webPage != nil && ($0.host?.id == GitHosts.gitHub.id || configured.contains($0.path)) }
        Task {
            for repo in repos { await apply(to: repo) }
        }
    }

    /// Repositories on GitHub pushed to over SSH, where the key decides who pushes, not the account.
    private(set) var overSSH = Set<String>()

    /// Puts the repository's account in its config, with several accounts, and takes out what Bridge
    /// wrote there before once it's no longer needed. Leaves alone a repository whose config
    /// already has a credential helper for GitHub that Bridge didn't write, and one pushed to over SSH,
    /// where the key decides who it is.
    func apply(to repo: Repository) async {
        guard hasLoaded else { return }
        let wanted: String? = {
            // Written for the default account's repositories too: the keychain's one GitHub login, which
            // git uses otherwise, is whichever account last logged in. Adding a second account with
            // `gh auth login` put that one in the keychain, and every repository left to it lost access.
            guard hasSeveral else { return nil }
            return account(for: repo)
        }()
        guard wanted != nil || configured.contains(repo.path) else { return }
        let path = repo.path
        let written = await Self.localValue(Self.accountMarker, in: path)
        guard let wanted else {
            if written != nil { await Self.removeAccount(in: path) }
            configured.remove(path)
            return
        }
        guard let remote = repo.remote,
              let url = (try? await repo.git(["remote", "get-url", remote]))?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return }
        // Parsed, so `https://name@github.com/…` counts as HTTPS too.
        guard let parsed = URL(string: url), parsed.scheme?.lowercased() == "https", parsed.host?.lowercased() == "github.com" else {
            overSSH.insert(path)
            return
        }
        overSSH.remove(path)
        let helper = await Self.localValue("\(Self.section).helper", in: path)
        if written == nil, await Self.hasOwnSetup(in: path, helper: helper) { return }
        // The pick may have changed while git answered (Use account…, the right-click menu): this pass
        // then leaves the writing to the one that change started, or it would put the old account back.
        guard account(for: repo) == wanted, hasSeveral else { return }
        // The helper compared too, so one written by an earlier version is replaced.
        if written != wanted || helper != Self.helper(for: wanted) {
            await Self.writeAccount(wanted, in: path)
        }
        configured.insert(path)
    }

    /// A credential helper or username for GitHub in the repository's own config that Bridge didn't
    /// write: the user's own setup for this repository (a username over the keychain is the usual way
    /// to use a second account by hand), which Bridge neither overwrites nor later takes out.
    private static func hasOwnSetup(in path: String, helper: String?) async -> Bool {
        if helper != nil { return true }
        return await localValue("\(section).username", in: path) != nil
    }

    /// Takes what Bridge wrote out of a repository leaving Bridge: nothing would look after it any more,
    /// and its helper answers only while that account is logged in to gh.
    func forget(_ paths: [String]) {
        let ours = paths.filter { configured.contains($0) }
        guard !ours.isEmpty else { return }
        for path in ours { configured.remove(path) }
        Task {
            for path in ours where await Self.localValue(Self.accountMarker, in: path) != nil {
                await Self.removeAccount(in: path)
            }
        }
    }

    /// Shell lines for New project's script, run in the new repository before `gh repo create`: the
    /// same config `writeAccount` writes, so the push that creating ends with already goes as `login`.
    /// Nothing with one account.
    func configLines(for login: String) -> [String] {
        guard hasSeveral, let helper = Self.helper(for: login) else { return [] }
        let q = DevWorkspace.quoted
        return [
            "git config \(q("\(Self.section).username")) \(q(login))",
            "git config --add \(q("\(Self.section).helper")) ''",
            "git config --add \(q("\(Self.section).helper")) \(q(helper))",
            "git config \(Self.accountMarker) \(q(login))",
        ]
    }

    /// Logs `login` out of gh after asking, as it's gh's login, used in every terminal too, and not
    /// Bridge's. Its repositories then go to the account their owner belongs to among those left, or
    /// the default one, and their config follows.
    func logOut(_ login: String) {
        let left = logins.map(\.login).filter { $0 != login }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Log out of \(login)?"
        alert.informativeText = "This logs \(login) out of the GitHub CLI, in your terminals too."
            + (left.isEmpty ? " Publishing, cloning from a list and pull requests need a login again."
                : " Its repositories push as \(left.count == 1 ? left[0] : "your other accounts") until you log in again.")
        alert.addButton(withTitle: "Log Out").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            let cli = await Task.detached { HostCLI(host: GitHosts.gitHub) }.value
            let result = await cli.run(["auth", "logout", "--hostname", "github.com", "--user", login], timeout: 15)
            if !result.succeeded {
                PanelNotice.shared.message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            tokens[login] = nil
            if preferredDefault?.caseInsensitiveCompare(login) == .orderedSame { preferredDefault = left.first }
            refresh()
        }
    }

    /// For a terminal or agent opened in a repository of an account other than gh's active one: `gh`
    /// there acts as active, whatever the folder (it has no setting per folder), so an agent's
    /// `gh pr create` went out as the wrong account though its pushes didn't. `GH_TOKEN` is read from gh
    /// when the line runs, never written into the script file, and stays for the shell in that tab.
    func terminalLines(for folder: String) -> [String] {
        guard hasSeveral, let store,
              let repo = store.repos.filter({ folder == $0.path || folder.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }),
              let login = account(for: repo), login != activeLogin,
              let gh = HostCLI(host: GitHosts.gitHub).executable else { return [] }
        let command = DevWorkspace.quoted(gh)
        return ["export GH_TOKEN=\"$(\(command) auth token --hostname github.com --user \(DevWorkspace.quoted(login)))\""]
    }

    /// `gh` in a script as `login`: its token read when the line runs, so it's never written into the
    /// script file, and only for that one command. Plain `gh` with one account, or for gh's active one.
    func ghCommand(for login: String) -> String {
        guard hasSeveral, login != activeLogin else { return "gh" }
        return "GH_TOKEN=\"$(gh auth token --hostname github.com --user \(DevWorkspace.quoted(login)))\" gh"
    }

    /// A credential helper that answers with `login`'s token from gh, with gh's full path, as a terminal's
    /// PATH may not have it. Not gh's own `gh auth git-credential` (what `gh auth setup-git` writes):
    /// that only answers for gh's active account and says nothing for any other username, so every
    /// repository of another account failed with "could not read Password". It reads git's request
    /// first, so git never writes into a closed pipe. GitHub logins are letters, digits and dashes, so
    /// the login needs no quoting.
    private static func helper(for login: String) -> String? {
        guard let gh = HostCLI(host: GitHosts.gitHub).executable,
              login.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        let command = gh.contains(" ") ? "'\(gh)'" : gh
        // Says nothing when gh has no token for it (logged out): an empty password was taken as the
        // answer, and git failed with "Authentication failed" instead of asking.
        return "!f() { cat >/dev/null; test \"$1\" = get || exit 0; "
            + "t=$(\(command) auth token --hostname github.com --user \(login) 2>/dev/null) && test -n \"$t\" || exit 0; "
            + "echo username=\(login); echo \"password=$t\"; }; f"
    }

    private static func localValue(_ key: String, in path: String) async -> String? {
        let result = await Git.run(["config", "--local", "--get", key], in: path)
        let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.succeeded && !value.isEmpty ? value : nil
    }

    /// The empty helper first clears the list (osxkeychain from Xcode's git config), so only gh answers,
    /// with the token of the account in `username`.
    private static func writeAccount(_ login: String, in path: String) async {
        guard let helper = helper(for: login) else { return }
        _ = await Git.run(["config", "--local", "--unset-all", "\(section).helper"], in: path)
        for args in [
            ["config", "--local", "\(section).username", login],
            ["config", "--local", "--add", "\(section).helper", ""],
            ["config", "--local", "--add", "\(section).helper", helper],
            ["config", "--local", accountMarker, login],
        ] {
            _ = await Git.run(args, in: path)
        }
    }

    private static func removeAccount(in path: String) async {
        for key in ["\(section).username", accountMarker] {
            _ = await Git.run(["config", "--local", "--unset", key], in: path)
        }
        _ = await Git.run(["config", "--local", "--unset-all", "\(section).helper"], in: path)
    }

    // MARK: When GitHub says no

    /// Another account that can push to the repository, after GitHub turned the current one away.
    func accountWithAccess(to repo: Repository) async -> String? {
        guard hasSeveral, let name = repo.hostedName else { return nil }
        let current = account(for: repo)
        for login in logins.map(\.login) where login != current {
            let cli = await cli(for: login)
            let result = await cli.run(["api", "repos/\(name)", "--jq", ".permissions.push"], timeout: 15)
            if result.succeeded, result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" { return login }
        }
        return nil
    }
}
