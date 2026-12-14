@testable import Bridge
import Foundation
import Testing

/// When a repository's "new" dot shows. A wrong answer doesn't look broken: the dot is just missing,
/// or stays on every row.
@Suite struct RepoNewnessTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func notAddedIsNotNew() {
        #expect(!RepoNewness.isNew(addedAt: nil, now: now))
    }

    @Test func justAddedIsNew() {
        #expect(RepoNewness.isNew(addedAt: now, now: now))
        #expect(RepoNewness.isNew(addedAt: now.addingTimeInterval(-2 * 24 * 60 * 60), now: now))
    }

    @Test func newEndsAfterItsLifetime() {
        #expect(!RepoNewness.isNew(addedAt: now.addingTimeInterval(-RepoNewness.lifetime), now: now))
        #expect(!RepoNewness.isNew(addedAt: now.addingTimeInterval(-30 * 24 * 60 * 60), now: now))
    }
}
