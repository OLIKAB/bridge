import SwiftUI

/// When a repository counts as new: added one at a time (New project, Clone, Add…, a folder dropped
/// in) or by the hourly search, and neither opened since nor older than `lifetime`. Without it a
/// repository just created or cloned landed in its alphabetical place, dimmed as having nothing going
/// on, and was the hardest row in the list to find. Repositories ticked on Find repositories don't
/// count: they were just picked, and a first import of dozens would be a column of dots.
enum RepoNewness {
    /// Long enough to come back to it after a weekend, short enough not to linger unopened for good.
    static let lifetime: TimeInterval = 3 * 24 * 60 * 60

    static func isNew(addedAt: Date?, now: Date = Date()) -> Bool {
        guard let addedAt else { return false }
        return now.timeIntervalSince(addedAt) < lifetime
    }

    static let defaultsKey = "repositoryAddedAt"
}

/// The mark after a new repository's name: a small accent dot, as Launchpad marks a newly installed
/// app until it's opened. A dot rather than a "New" label, which took the name's room and was one
/// more kind of thing on a row built to be scanned.
struct NewRepoDot: View {
    var body: some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: 6, height: 6)
            .accessibilityLabel("New")
    }
}
