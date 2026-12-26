import Foundation

/// Which paths go to which git command when files are staged or discarded. Plain values, tested: a path
/// too many made git refuse the whole command, and a file taken for a new one was staged as deleted.
enum ChangePaths {
    /// For `git add`. Conflicted files are left out (staging one marks it resolved, see
    /// `WorkingTree.markResolved`), and so are files with nothing left to stage: after a staged rename the
    /// old path is neither in the index nor on disk, and git then refuses every path it was given.
    static func toStage(_ files: [FileChange]) -> [String] {
        files.filter { !$0.isConflicted && $0.staging != .all }.flatMap { file in
            // A rename that's only in the working tree still has its old path in the index.
            file.index == "." ? [file.originalPath, file.path].compactMap { $0 } : [file.path]
        }
    }

    /// For `git restore --staged`. A rename is taken back at both ends. Unstaging a conflicted file
    /// would drop the other side's version from the index.
    static func toUnstage(_ files: [FileChange]) -> [String] {
        files.filter { !$0.isConflicted }.flatMap { [$0.originalPath, $0.path].compactMap { $0 } }
    }

    struct Discard: Equatable {
        /// In HEAD under this or its original path: restored from there.
        var restore: [String] = []
        /// Not in HEAD but in the index: taken out of the index, and moved to the Trash.
        var unstage: [String] = []
        /// Moved to the Trash: git has nothing to put in their place.
        var move: [String] = []
        /// Copied to the Trash before git writes over them.
        var copy: [String] = []
        /// Staged contents that differ from the file on disk, copied to the Trash as well.
        var stagedVersion: [String] = []
    }

    /// Conflicted files are left out: discarding one would settle the conflict without saying so, and one
    /// added on both sides looks like a new file though HEAD has it.
    static func toDiscard(_ files: [FileChange]) -> Discard {
        var plan = Discard()
        for file in files where !file.isConflicted {
            if file.isUntracked {
                plan.move.append(file.path)
                continue
            }
            if file.worktree != ".", !".D".contains(file.index) { plan.stagedVersion.append(file.path) }
            if file.index == "A" || file.index == "C" {
                plan.unstage.append(file.path)
                plan.move.append(file.path)
            } else {
                // A new file may have been made where a renamed one used to be, and git writes over it.
                let paths = [file.originalPath, file.path].compactMap { $0 }
                plan.restore += paths
                plan.copy += paths
            }
        }
        return plan
    }
}

/// The operations on a repository's files that can lose work, apart from `Repository` so they can be
/// tested in a throwaway repository.
struct WorkingTree {
    let path: String
    /// Killing git halfway through a large checkout or a hook leaves a half-changed tree and a stale lock.
    var timeout: TimeInterval = 600
    /// Replaced in tests, which shouldn't fill the user's Trash.
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    @discardableResult
    private func git(_ args: [String]) async throws -> String {
        try await Git.output(args, in: path, timeout: timeout)
    }

    private func url(_ relativePath: String) -> URL { URL(fileURLWithPath: path).appendingPathComponent(relativePath) }

    /// Whether something is there, a symbolic link to nothing included.
    private func exists(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }

    /// Asked of git again right before something is thrown away: an agent may have committed or staged
    /// the file while the dialog was open.
    private func status() async throws -> RepoStatus {
        RepoStatus.parse(try await git(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"]))
    }

    // MARK: Committing

    /// Commits what is staged, or everything if nothing is.
    func commit(summary: String, description: String) async throws {
        // Ask git rather than trust the last status: something staged in Terminal a moment ago isn't in it yet.
        let stagesAll = await Git.run(["diff", "--cached", "--quiet"], in: path).status == 0
        if stagesAll { try await git(["add", "--all"]) }
        var args = ["commit", "-m", summary]
        if !description.isEmpty { args += ["-m", description] }
        do {
            // Hooks like lint-staged can take a while, and stash and restore the working tree meanwhile.
            try await git(args)
        } catch {
            // Left staged, the next try would find something staged and commit just that: the version the
            // hook turned down, without the fix made since.
            if stagesAll { await unstageAll() }
            throw error
        }
    }

    /// Not `git reset`, which would also forget a merge in progress.
    private func unstageAll() async {
        let hasHead = await Git.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: path).succeeded
        _ = await Git.run(hasHead ? ["restore", "--staged", "--", "."] : ["rm", "--cached", "-r", "-q", "--", "."],
                          in: path, timeout: timeout)
    }

    // MARK: Conflicts

    /// Whether the text still has a conflict's opening or closing marker at the start of a line. The
    /// `=======` between them isn't looked for, as it's also an underlined heading.
    static func hasConflictMarkers(_ data: Data) -> Bool {
        ["<<<<<<< ", ">>>>>>> "].contains { marker in
            let marker = Data(marker.utf8)
            return data.starts(with: marker) || data.range(of: Data("\n".utf8) + marker) != nil
        }
    }

    /// Stages a conflicted file, which is how git is told it's resolved. A file that was deleted to
    /// resolve it is staged as deleted.
    func markResolved(_ files: [FileChange]) async throws {
        for file in files {
            let url = url(file.path)
            guard exists(url) else { continue }
            // Neither a submodule's folder nor a link has text to look through.
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            if Self.hasConflictMarkers(try Data(contentsOf: url, options: .mappedIfSafe)) {
                throw GitError(message: "\(file.fileName) still has conflict markers (<<<<<<<, >>>>>>>). Resolve them in your editor first.")
            }
        }
        try await git(["add", "--all", "--"] + files.map(\.path))
    }

    /// Aborts the merge or rebase, after copying what was resolved or edited during it to the Trash: git
    /// throws that away, and has no copy of what wasn't staged.
    func abort(_ operation: RepoOperation) async throws {
        let edited = try await status().files.filter { !$0.isUntracked && ($0.isConflicted || $0.worktree != ".") }.map(\.path)
        // Conflicts already marked resolved. The other staged files are what git merged by itself, which
        // it can do again. Each entry is "mode sha stage<tab>path".
        let resolved = try await git(["ls-files", "--resolve-undo", "-z"]).split(separator: "\0")
            .compactMap { $0.split(separator: "\t", maxSplits: 1).last.map(String.init) }
        try copyToTrash(Array(Set(edited + resolved)).sorted(), named: "Aborted \(operation.rawValue.lowercased())")
        try await git(operation.abortArgs)
    }

    /// Copies the files in one folder, at their paths in the repository, so many are found together.
    private func copyToTrash(_ paths: [String], named name: String) throws {
        let files = FileManager.default
        let present = paths.filter { exists(url($0)) }
        guard !present.isEmpty else { return }
        let folder = try temporaryFolder().appendingPathComponent("\(name) in \((path as NSString).lastPathComponent)")
        for path in present {
            let target = folder.appendingPathComponent(path)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: url(path), to: target)
        }
        try trash(folder)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: Discarding

    /// Throws away local changes. The current contents go to the Trash first, the staged ones too where
    /// they differ, so nothing is lost for good.
    func discard(_ files: [FileChange]) async throws {
        let now = Dictionary(try await status().files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        if let changed = files.first(where: { now[$0.path] != $0 }) {
            throw GitError(message: "\(changed.fileName) has changed since. Nothing was discarded; look at it again first.")
        }
        let plan = ChangePaths.toDiscard(files)
        // Copies first: if one fails, everything is still where it was.
        for path in plan.stagedVersion { try await trashStagedVersion(of: path) }
        for path in plan.copy where exists(url(path)) {
            let target = try temporaryFolder().appendingPathComponent((path as NSString).lastPathComponent)
            try FileManager.default.copyItem(at: url(path), to: target)
            try trash(target)
        }
        for path in plan.move where exists(url(path)) { try trash(url(path)) }
        if !plan.unstage.isEmpty { try await git(["rm", "--cached", "-r", "-q", "--force", "--"] + plan.unstage) }
        if !plan.restore.isEmpty { try await git(["restore", "--source=HEAD", "--staged", "--worktree", "--"] + plan.restore) }
    }

    /// Written out by git, so binary files and line endings come out as a checkout would write them.
    private func trashStagedVersion(of path: String) async throws {
        let folder = try temporaryFolder()
        try await git(["checkout-index", "--prefix=\(folder.path)/", "--", path])
        let written = folder.appendingPathComponent(path)
        guard exists(written) else { return }
        let name = written.deletingPathExtension().lastPathComponent + " (staged)"
        let ext = written.pathExtension
        let target = written.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
        try FileManager.default.moveItem(at: written, to: target)
        try trash(target)
    }

    // MARK: A branch deleted on the remote

    /// How many commits on HEAD are on no remote, for a branch whose upstream is gone: git gives no count
    /// then. None when merging HEAD into the remote's default branch would change nothing: a squash
    /// merge puts the work there as a new commit, and every merged branch would otherwise look unpushed.
    func unpushedCount(remote: String) async -> Int {
        let list = await Git.run(["rev-list", "--count", "HEAD", "--not", "--remotes"], in: path)
        guard let count = Int(list.stdout.trimmingCharacters(in: .whitespacesAndNewlines)), count > 0 else { return 0 }
        for base in ["HEAD", "main", "master"].map({ "refs/remotes/\(remote)/\($0)" }) {
            let tree = await Git.run(["rev-parse", "--verify", "--quiet", "\(base)^{tree}"], in: path)
            guard tree.succeeded else { continue }
            let merged = await Git.run(["merge-tree", "--write-tree", base, "HEAD"], in: path)
            return merged.succeeded && merged.stdout == tree.stdout ? 0 : count
        }
        return count
    }
}
