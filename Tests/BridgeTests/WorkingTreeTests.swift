@testable import Bridge
import Foundation
import Testing

/// Which paths staging and discarding hand to git.
@Suite struct ChangePathsTests {
    private func file(_ xy: String, _ path: String = "b", from original: String? = nil) -> FileChange {
        FileChange(path: path, originalPath: original, index: xy.first!, worktree: xy.last!)
    }

    @Test func stagingSkipsWhatIsStagedAndConflicted() {
        let files = [file("R.", from: "a"), file(".M", "c"), file("AA", "d"), file("UU", "e"), file("??", "f")]
        #expect(ChangePaths.toStage(files) == ["c", "f"])
    }

    @Test func stagingARenamedFileEditedSinceLeavesOutItsOldPath() {
        #expect(ChangePaths.toStage([file("RM", from: "a")]) == ["b"])
        #expect(ChangePaths.toStage([file(".R", from: "a")]) == ["a", "b"])
    }

    @Test func unstagingTakesBackBothEndsOfARename() {
        #expect(ChangePaths.toUnstage([file("R.", from: "a"), file("UU", "c")]) == ["a", "b"])
    }

    @Test func discardLeavesConflictsAlone() {
        for xy in ["AA", "AU", "UA", "UU", "DU", "UD", "DD"] {
            #expect(ChangePaths.toDiscard([file(xy)]) == ChangePaths.Discard())
        }
    }

    @Test func discardKeepsStagedContentsThatDiffer() {
        #expect(ChangePaths.toDiscard([file("MM")]).stagedVersion == ["b"])
        #expect(ChangePaths.toDiscard([file("MD")]).stagedVersion == ["b"])
        #expect(ChangePaths.toDiscard([file("AD")]).stagedVersion == ["b"])
        #expect(ChangePaths.toDiscard([file("M.")]).stagedVersion.isEmpty)
        #expect(ChangePaths.toDiscard([file(".M")]).stagedVersion.isEmpty)
    }
}

@Suite struct RepoStatusTests {
    private func parse(_ lines: [String]) -> RepoStatus { RepoStatus.parse(lines.joined(separator: "\0") + "\0") }

    @Test func upstreamWithoutCountsIsGone() {
        let gone = ["# branch.oid abc", "# branch.head f", "# branch.upstream origin/f"]
        #expect(parse(gone).isUpstreamGone)
        #expect(!parse(gone + ["# branch.ab +2 -1"]).isUpstreamGone)
        #expect(parse(gone + ["# branch.ab +2 -1"]).ahead == 2)
        #expect(!parse(["# branch.oid (initial)", "# branch.head f", "# branch.upstream origin/f"]).isUpstreamGone)
        #expect(!parse(["# branch.oid abc", "# branch.head f"]).isUpstreamGone)
    }

    @Test func aRenamesOldPathIsNotTakenForAFile() {
        let status = parse(["2 R. N... 100644 100644 100644 1 1 R100 new name", "old name", "1 .M N... 100644 100644 100644 1 1 z"])
        #expect(status.files.map(\.path) == ["new name", "z"])
        #expect(status.files.first?.originalPath == "old name")
    }
}

/// Run against a real repository, as it's git's own behavior that decides whether work survives.
@Suite struct WorkingTreeTests {
    /// A repository of its own per test, with a folder standing in for the Trash.
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BridgeTests-\(UUID().uuidString)")
        var repo: URL { root.appendingPathComponent("repo") }
        var trash: URL { root.appendingPathComponent("trash") }
        var tree: WorkingTree {
            let trash = trash
            return WorkingTree(path: repo.path, timeout: 30) { url in
                let folder = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
            }
        }

        init() async throws {
            for folder in [repo, trash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            try await git("init", "-q", "-b", "main")
            for (key, value) in ["user.name": "Test", "user.email": "test@example.com", "commit.gpgsign": "false",
                                 "core.hooksPath": ".git/hooks", "merge.conflictstyle": "merge", "rerere.enabled": "false"] {
                try await git("config", key, value)
            }
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func git(_ args: String...) async throws -> String {
            try await Git.output(args, in: repo.path).trimmingCharacters(in: .newlines)
        }

        func write(_ text: String, to path: String) throws {
            try text.write(to: repo.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }

        func read(_ path: String) -> String? { try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8) }

        func save(_ text: String, to path: String) async throws {
            try write(text, to: path)
            try await git("add", path)
            try await git("commit", "-qm", "\(path): \(text)")
        }

        func files() async throws -> [FileChange] {
            RepoStatus.parse(try await Git.output(["status", "--porcelain=v2", "-z", "--untracked-files=all"], in: repo.path)).files
        }

        /// The names and contents of what's in the stand-in Trash.
        var trashed: [String: String] {
            var found: [String: String] = [:]
            for case let url as URL in FileManager.default.enumerator(at: trash, includingPropertiesForKeys: nil)! {
                if let text = try? String(contentsOf: url, encoding: .utf8) { found[url.lastPathComponent] = text }
            }
            return found
        }

        /// A merge stopped by a conflict in `f`.
        func conflict() async throws {
            try await save("base\n", to: "f")
            try await git("switch", "-qc", "other")
            try await save("theirs\n", to: "f")
            try await git("switch", "-q", "main")
            try await save("ours\n", to: "f")
            _ = await Git.run(["merge", "other"], in: repo.path)
        }
    }

    // MARK: Commit

    @Test(arguments: [true, false]) func fixAfterAFailedHookIsCommitted(hasHead: Bool) async throws {
        let f = try await Fixture()
        if hasHead { try await f.save("start\n", to: "start") }
        let hook = f.repo.appendingPathComponent(".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\ngrep -q fixed code\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

        try f.write("broken\n", to: "code")
        await #expect(throws: GitError.self) { try await f.tree.commit(summary: "One", description: "") }
        #expect(try await f.files().allSatisfy { $0.staging == .none })

        try f.write("fixed\n", to: "code")
        try await f.tree.commit(summary: "One", description: "")
        #expect(try await f.git("show", "HEAD:code") == "fixed")
        #expect(try await f.files().isEmpty)
    }

    @Test func aFailedCommitKeepsWhatTheUserStaged() async throws {
        let f = try await Fixture()
        try await f.save("1\n", to: "a")
        try await f.save("1\n", to: "b")
        try f.write("2\n", to: "a")
        try f.write("2\n", to: "b")
        try await f.git("add", "a")
        await #expect(throws: GitError.self) { try await f.tree.commit(summary: "", description: "") }
        #expect(try await f.files().map(\.staging) == [.all, .none])
    }

    // MARK: Stage

    @Test func stageAllWithAStagedRename() async throws {
        let f = try await Fixture()
        try await f.save("one\n", to: "a")
        try await f.save("two\n", to: "c")
        try await f.git("mv", "a", "b")
        try f.write("three\n", to: "c")
        try await Git.output(["add", "--all", "--"] + ChangePaths.toStage(try await f.files()), in: f.repo.path)
        #expect(try await f.files().allSatisfy { $0.staging == .all })
    }

    // MARK: Conflicts

    @Test func aFileWithMarkersIsNotResolved() async throws {
        let f = try await Fixture()
        try await f.conflict()
        let file = try #require(try await f.files().first)
        #expect(file.isConflicted)
        await #expect(throws: GitError.self) { try await f.tree.markResolved([file]) }
        #expect(try await f.files().first?.isConflicted == true)

        try f.write("both\n", to: "f")
        try await f.tree.markResolved([file])
        #expect(try await f.files().contains { $0.isConflicted } == false)
    }

    @Test func markersCountOnlyAtTheStartOfALine() {
        #expect(WorkingTree.hasConflictMarkers(Data("<<<<<<< HEAD\na\n".utf8)))
        #expect(WorkingTree.hasConflictMarkers(Data("a\r\n>>>>>>> other\r\n".utf8)))
        #expect(!WorkingTree.hasConflictMarkers(Data("Title\n=======\n  <<<<<<< HEAD\n".utf8)))
        #expect(!WorkingTree.hasConflictMarkers(Data()))
    }

    @Test(arguments: [true, false]) func abortKeepsACopyOfTheResolution(staged: Bool) async throws {
        let f = try await Fixture()
        try await f.conflict()
        try f.write("resolved by hand\n", to: "f")
        if staged { try await f.git("add", "f") }
        try await f.tree.abort(.merge)
        #expect(f.read("f") == "ours\n")
        #expect(f.trashed["f"] == "resolved by hand\n")
    }

    // MARK: Discard

    @Test func discardLeavesAConflictAsItIs() async throws {
        let f = try await Fixture()
        try await f.conflict()
        let before = f.read("f")
        try await f.tree.discard(try await f.files())
        #expect(f.read("f") == before)
        #expect(try await f.files().first?.isConflicted == true)
    }

    @Test func discardKeepsTheStagedAndTheCurrentVersion() async throws {
        let f = try await Fixture()
        try await f.save("head\n", to: "f.txt")
        try f.write("staged\n", to: "f.txt")
        try await f.git("add", "f.txt")
        try f.write("current\n", to: "f.txt")
        try await f.tree.discard(try await f.files())
        #expect(f.read("f.txt") == "head\n")
        #expect(f.trashed == ["f (staged).txt": "staged\n", "f.txt": "current\n"])
    }

    @Test func discardOfAStagedNewFileDeletedSinceKeepsIt() async throws {
        let f = try await Fixture()
        try await f.save("x\n", to: "x")
        try f.write("new\n", to: "new")
        try await f.git("add", "new")
        try FileManager.default.removeItem(at: f.repo.appendingPathComponent("new"))
        try await f.tree.discard(try await f.files())
        #expect(f.trashed == ["new (staged)": "new\n"])
        #expect(try await f.files().isEmpty)
    }

    @Test func discardOfARenameKeepsANewFileAtTheOldPath() async throws {
        let f = try await Fixture()
        try await f.save("one\n", to: "a")
        try await f.git("mv", "a", "b")
        try f.write("something else\n", to: "a")
        let renamed = try #require(try await f.files().first { $0.path == "b" })
        try await f.tree.discard([renamed])
        #expect(f.read("a") == "one\n")
        #expect(f.read("b") == nil)
        #expect(f.trashed["a"] == "something else\n")
    }

    @Test func discardStopsWhenTheFileWasCommittedMeanwhile() async throws {
        let f = try await Fixture()
        try await f.save("x\n", to: "x")
        try f.write("new\n", to: "new")
        try await f.git("add", "new")
        let shown = try await f.files()
        try await f.git("commit", "-qm", "By an agent")
        await #expect(throws: GitError.self) { try await f.tree.discard(shown) }
        #expect(f.read("new") == "new\n")
        #expect(try await f.files().isEmpty)
    }

    // MARK: A branch deleted on the remote

    @Test func commitsOnADeletedBranchAreCounted() async throws {
        let f = try await Fixture()
        try await f.save("x\n", to: "x")
        try await f.git("update-ref", "refs/remotes/origin/main", "HEAD")
        try await f.git("switch", "-qc", "feature")
        #expect(await f.tree.unpushedCount(remote: "origin") == 0)
        try await f.save("work\n", to: "work")
        #expect(await f.tree.unpushedCount(remote: "origin") == 1)

        // Squash merged: main has the work, as a commit of its own.
        try await f.git("switch", "-q", "main")
        try await f.git("merge", "--squash", "feature")
        try await f.git("commit", "-qm", "Squashed")
        try await f.save("later\n", to: "later")
        try await f.git("update-ref", "refs/remotes/origin/main", "HEAD")
        try await f.git("switch", "-q", "feature")
        #expect(await f.tree.unpushedCount(remote: "origin") == 0)

        try await f.save("more\n", to: "more")
        #expect(await f.tree.unpushedCount(remote: "origin") > 0)
    }
}
