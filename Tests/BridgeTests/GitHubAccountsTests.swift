@testable import Bridge
import Testing

/// Which GitHub account a repository is worked on as. A wrong answer doesn't look broken until a push
/// fails with a 403, or a commit goes out under the wrong name.
@Suite struct GitHubAccountsTests {
    let logins = ["oliver", "oliver-work"]
    let orgs = ["oliver": ["side-project"], "oliver-work": ["acme", "Acme-Labs"]]

    private func account(owner: String?, chosen: String? = nil, defaultLogin: String? = "oliver") -> String? {
        GitHubAccountChoice.account(owner: owner, chosen: chosen, logins: logins, organizations: orgs, defaultLogin: defaultLogin)
    }

    @Test func personalRepositoryUsesItsOwner() {
        #expect(account(owner: "oliver-work") == "oliver-work")
        #expect(account(owner: "OLIVER") == "oliver")
    }

    @Test func organizationUsesItsMember() {
        #expect(account(owner: "acme") == "oliver-work")
        #expect(account(owner: "acme-labs") == "oliver-work")
        #expect(account(owner: "side-project") == "oliver")
    }

    @Test func organizationOfBothPrefersTheDefault() {
        let shared = ["oliver": ["acme"], "oliver-work": ["acme"]]
        #expect(GitHubAccountChoice.account(owner: "acme", chosen: nil, logins: logins, organizations: shared, defaultLogin: "oliver-work") == "oliver-work")
        #expect(GitHubAccountChoice.account(owner: "acme", chosen: nil, logins: logins, organizations: shared, defaultLogin: "oliver") == "oliver")
    }

    @Test func unknownOwnerUsesTheDefault() {
        #expect(account(owner: "someone-else") == "oliver")
        #expect(account(owner: nil, defaultLogin: "oliver-work") == "oliver-work")
    }

    @Test func pickedByHandWins() {
        #expect(account(owner: "acme", chosen: "oliver") == "oliver")
    }

    @Test func pickOfAnAccountThatIsGoneIsIgnored() {
        #expect(account(owner: "acme", chosen: "old-account") == "oliver-work")
    }

    @Test func repositoryOnGitHubIsInItsAccountsList() {
        #expect(GitHubAccountChoice.listAccount(gitHubAccount: "oliver-work", isOnGitHub: true, picked: "oliver",
                                                logins: logins, defaultLogin: "oliver") == "oliver-work")
    }

    @Test func repositoryOnlyHereIsInTheListItWasPutIn() {
        #expect(GitHubAccountChoice.listAccount(gitHubAccount: nil, isOnGitHub: false, picked: "oliver-work",
                                                logins: logins, defaultLogin: "oliver") == "oliver-work")
        #expect(GitHubAccountChoice.listAccount(gitHubAccount: nil, isOnGitHub: false, picked: nil,
                                                logins: logins, defaultLogin: "oliver") == "oliver")
        // Put in an account that has since logged out: back in the default one's list, not in none.
        #expect(GitHubAccountChoice.listAccount(gitHubAccount: nil, isOnGitHub: false, picked: "gone",
                                                logins: logins, defaultLogin: "oliver") == "oliver")
    }

    @Test func switchedListShowsOnlyThatAccount() {
        #expect(GitHubAccountChoice.shows(listAccount: "oliver-work", shown: nil))
        #expect(GitHubAccountChoice.shows(listAccount: "oliver-work", shown: "Oliver-Work"))
        #expect(!GitHubAccountChoice.shows(listAccount: "oliver", shown: "oliver-work"))
        #expect(!GitHubAccountChoice.shows(listAccount: nil, shown: "oliver"))
    }

    @Test func ownerFromWhatIsCloned() {
        #expect(GitHubAccountChoice.owner(of: "acme/api") == "acme")
        #expect(GitHubAccountChoice.owner(of: "https://github.com/acme/api.git") == "acme")
        #expect(GitHubAccountChoice.owner(of: "git@github.com:acme/api.git") == "acme")
        #expect(GitHubAccountChoice.owner(of: "https://gitlab.com/acme/api") == nil)
        #expect(GitHubAccountChoice.owner(of: "api") == nil)
    }

    /// Every login is kept, a failing one too: offline every check times out, and dropping the accounts
    /// then would take every repository's account out of its config.
    @Test func parsesEveryLogin() {
        let json = #"{"hosts":{"github.com":[{"state":"success","active":true,"login":"oliver"},{"state":"timeout","active":false,"login":"oliver-work"},{"state":"error","active":false,"login":"revoked"}]}}"#
        #expect(GitHubLogin.parse(statusJSON: json) == [
            GitHubLogin(login: "oliver", isActive: true, works: true),
            GitHubLogin(login: "oliver-work", isActive: false, works: true),
            GitHubLogin(login: "revoked", isActive: false, works: false),
        ])
    }

    @Test func loggedOutIsNoLogins() {
        #expect(GitHubLogin.parse(statusJSON: #"{"hosts":{}}"#) == [])
        // An older gh without --json prints no JSON at all, which isn't the same as no logins.
        #expect(GitHubLogin.parse(statusJSON: "") == nil)
    }

    @Test func recognizesGitHubSayingNo() {
        #expect(GitHubAccessDenial.isDenied("remote: Permission to acme/api.git denied to oliver.\nfatal: unable to access 'https://github.com/acme/api.git/': The requested URL returned error: 403"))
        #expect(GitHubAccessDenial.isDenied("remote: Repository not found.\nfatal: repository 'https://github.com/acme/api.git/' not found"))
        // As git says it through gh's helper, for an account without access (seen with two accounts).
        #expect(GitHubAccessDenial.isDenied("fatal: could not read Password for 'https://OLIKAB@github.com': terminal prompts disabled"))
        #expect(!GitHubAccessDenial.isDenied("! [rejected] main -> main (fetch first)"))
        #expect(!GitHubAccessDenial.isDenied("fatal: unable to access 'https://github.com/acme/api.git/': Could not resolve host: github.com"))
    }
}
