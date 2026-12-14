@testable import Bridge
import Testing

/// Where a dragged repository lands. A wrong answer doesn't look broken: the gap opens in one place and
/// the row ends up in another once the sorting has its say.
@Suite struct RepoReorderTests {
    /// Sorted by color: two favorites (band 0), three red (band 1000), two without a color (band 1009).
    let section = [0, 0, 1000, 1000, 1000, 1009, 1009]

    @Test func goesWhereHeldWithinItsBand() {
        let reorder = RepoReorder(bands: section, band: 1000)
        #expect(reorder.lowest == 2)
        #expect(reorder.highest == 5)
        #expect(reorder.landing(3) == 3)
        #expect(reorder.blocker(at: 3) == nil)
    }

    @Test func stopsAtTheEdgeOfItsBand() {
        let reorder = RepoReorder(bands: section, band: 1000)
        // Held among the favorites: it stays below them, and the first favorite above says why.
        #expect(reorder.landing(0) == 2)
        #expect(reorder.blocker(at: 0) == 0)
        #expect(reorder.blocker(at: 1) == 1)
        // Held among the uncolored ones: it stays above them.
        #expect(reorder.landing(7) == 5)
        #expect(reorder.blocker(at: 7) == 6)
    }

    @Test func placedBesideARowOfItsBand() {
        let reorder = RepoReorder(bands: section, band: 1000)
        #expect(reorder.neighbor(at: 2)! == (2, false))
        #expect(reorder.neighbor(at: 3)! == (2, true))
        #expect(reorder.neighbor(at: 5)! == (4, true))
    }

    @Test func aBandOfItsOwnIsPlacedBySorting() {
        // Into a group with no repository of its color: it goes where the color puts it, beside nobody.
        let reorder = RepoReorder(bands: [0, 1009], band: 1003)
        #expect(reorder.landing(0) == 1)
        #expect(reorder.landing(2) == 1)
        #expect(reorder.neighbor(at: 1) == nil)
    }

    @Test func sortedByNameHasOnePlace() {
        // Each row its own band: wherever it's held, it lands where the name puts it.
        let reorder = RepoReorder(bands: [0, 1, 3, 4], band: 2)
        #expect(reorder.landing(0) == 2)
        #expect(reorder.landing(4) == 2)
        #expect(reorder.neighbor(at: 2) == nil)
        #expect(reorder.blocker(at: 0) == 0)
        #expect(reorder.blocker(at: 2) == nil)
    }

    @Test func emptySection() {
        let reorder = RepoReorder(bands: [], band: 1000)
        #expect(reorder.landing(0) == 0)
        #expect(reorder.neighbor(at: 0) == nil)
        #expect(reorder.blocker(at: 0) == nil)
    }
}
