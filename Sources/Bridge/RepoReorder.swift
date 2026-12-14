import Foundation

/// Where a dragged repository lands among the rows of the section it's held over. The list's order
/// comes from the sorting, so a row can only sit among the ones the sorting puts beside it: sorted by
/// color, among those of its color (and favorites or not), in the order dragged into; sorted by name or
/// latest commit, exactly where the sorting puts it. Held anywhere else, it lands at the nearest place
/// it can go, and that's where the gap opens, so the gap never promises a place it won't stay in.
///
/// Each row is reduced to its sort band: rows in the same band can be put in any order by hand, and a
/// section's rows are always in ascending band order (they're `RepoStore.sortedRepos`, split by group).
/// Sorted by name every row has a band of its own, so the range it can land in is a single place.
struct RepoReorder: Equatable {
    /// The section's rows without the dragged one, top to bottom.
    let bands: [Int]
    /// The dragged row's band.
    let band: Int

    /// The first and last place it can go.
    var lowest: Int { bands.filter { $0 < band }.count }
    var highest: Int { bands.filter { $0 <= band }.count }

    /// Where it lands when held at `natural` (the number of rows above the pointer).
    func landing(_ natural: Int) -> Int {
        min(max(natural, lowest), highest)
    }

    /// The row to put it beside in the order kept by hand, or nil when nothing in the section shares its
    /// band and the sorting places it by itself.
    func neighbor(at landing: Int) -> (index: Int, after: Bool)? {
        if landing > 0, landing <= bands.count, bands[landing - 1] == band { return (landing - 1, true) }
        if landing >= 0, landing < bands.count, bands[landing] == band { return (landing, false) }
        return nil
    }

    /// The row it's held beside that it can't go next to, which explains why (`RepoStore.reorderBlocker`),
    /// or nil when it can go where it's held.
    func blocker(at natural: Int) -> Int? {
        if natural < lowest { return natural }
        if natural > highest { return natural - 1 }
        return nil
    }
}

extension RepoStore {
    /// Every repository's sort band (see `RepoReorder`).
    func sortBands() -> [String: Int] {
        if sortOrder == .color {
            return Dictionary(repos.map { repo in
                let color = repo.color.flatMap(RepoColor.allCases.firstIndex) ?? RepoColor.allCases.count
                return (repo.path, (repo.isFavorite ? 0 : 1) * 1000 + color)
            }, uniquingKeysWith: { first, _ in first })
        }
        return Dictionary(sortedRepos.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func reorder(_ repo: Repository, among rows: [Repository], bands: [String: Int]? = nil) -> RepoReorder {
        let bands = bands ?? sortBands()
        return RepoReorder(bands: rows.map { bands[$0.path] ?? .max }, band: bands[repo.path] ?? .max)
    }

    /// Drops `repo` in a section of the list: into `group` when the list shows groups, and at `natural`
    /// among `rows` (the section's rows without it) as far as the sorting allows. nil for a folded group,
    /// where it only changes group. The panel and the main window's sidebar both end a drag here.
    func place(_ repo: Repository, into group: String?, groupsShown: Bool, among rows: [Repository], at natural: Int?) {
        if groupsShown, RepoGroups.shared.group(ofRepo: repo.path) != group {
            RepoGroups.shared.setGroup(group, ofRepo: repo.path)
        }
        guard let natural else { return }
        let reorder = reorder(repo, among: rows)
        if let neighbor = reorder.neighbor(at: reorder.landing(natural)) {
            move(repo, nextTo: rows[neighbor.index], after: neighbor.after)
        }
    }
}
