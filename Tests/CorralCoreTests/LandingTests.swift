@testable import CorralCore
import Foundation
import Testing

/// Whether a worktree's commit is in the default branch, asked of real git in a temporary folder.
/// One at a time: every test waiting on git at once can take all of Swift's threads, leaving
/// none to read git's output.
@Suite(.serialized) struct LandingTests {
    @discardableResult
    func git(_ arguments: [String]) throws -> String {
        let path = try #require(Subprocess.git)
        let output = try #require(Subprocess.run(path, ["-c", "user.name=Corral", "-c", "user.email=corral@example.com"] + arguments, timeout: 30))
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A repository on `main` with a file, and a worktree on `feature` branched from it.
    func repo(_ sandbox: Sandbox, branch: String = "main") throws -> String {
        let main = sandbox.root + "/repo"
        try git(["init", "-q", "-b", branch, main])
        try sandbox.file("repo/readme.md", "hello\n")
        try git(["-C", main, "add", "readme.md"])
        try git(["-C", main, "commit", "-q", "-m", "init"])
        try git(["-C", main, "worktree", "add", "-q", sandbox.root + "/feature", "-b", "feature"])
        return main
    }

    func commit(_ sandbox: Sandbox, _ folder: String, _ file: String, _ text: String) throws {
        try sandbox.file(folder + "/" + file, text)
        try git(["-C", sandbox.root + "/" + folder, "add", file])
        try git(["-C", sandbox.root + "/" + folder, "commit", "-q", "-m", file])
    }

    func worktrees(_ main: String) -> [LinkedWorktree] {
        WorktreeCatalog.worktrees(in: [main + "/.git"])
    }

    func landing(_ main: String, _ name: String) -> Landing? {
        let all = worktrees(main)
        let records = LandingCheck.records(all, cached: [:], run: LandingCheck.git)
        return all.first { $0.path.hasSuffix("/" + name) }.flatMap { records[$0.path]?.landing }
    }

    @Test(.enabled(if: RealGitTests.canUseGit)) func aFastForwardedBranchHasLanded() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try commit(sandbox, "feature", "a.txt", "a")
        try git(["-C", main, "merge", "-q", "--ff-only", "feature"])
        try commit(sandbox, "repo", "b.txt", "main moves on")
        #expect(landing(main, "feature") == .landed(into: "main"))
    }

    @Test(.enabled(if: RealGitTests.canUseGit)) func aSquashMergedBranchHasLanded() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        for (file, text) in [("a.txt", "one"), ("b.txt", "two"), ("a.txt", "three")] { try commit(sandbox, "feature", file, text) }
        try commit(sandbox, "repo", "c.txt", "main moves on")
        try git(["-C", main, "merge", "-q", "--squash", "feature"])
        try git(["-C", main, "commit", "-q", "-m", "feature, squashed"])
        try commit(sandbox, "repo", "d.txt", "and on")
        #expect(landing(main, "feature") == .landed(into: "main"))
    }

    @Test(.enabled(if: RealGitTests.canUseGit)) func aRebaseMergedBranchHasLanded() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try commit(sandbox, "feature", "a.txt", "a")
        try commit(sandbox, "feature", "b.txt", "b")
        try commit(sandbox, "repo", "c.txt", "main moves on")
        try git(["-C", main, "cherry-pick", "main..feature"])
        #expect(landing(main, "feature") == .landed(into: "main"))
    }

    @Test(.enabled(if: RealGitTests.canUseGit)) func aBranchWithWorkOfItsOwnIsOpen() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try commit(sandbox, "feature", "a.txt", "a")
        try git(["-C", main, "merge", "-q", "--ff-only", "feature"])
        try commit(sandbox, "feature", "b.txt", "not merged")
        #expect(landing(main, "feature") == .open(commits: 1, base: "main"))
    }

    @Test(.enabled(if: RealGitTests.canUseGit)) func aDetachedHeadInMainHasLanded() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try commit(sandbox, "repo", "a.txt", "a")
        try git(["-C", main, "worktree", "add", "-q", "--detach", sandbox.root + "/agent", "main~1"])
        try commit(sandbox, "repo", "b.txt", "b")
        #expect(landing(main, "agent") == .landed(into: "main"))
    }

    @Test(.enabled(if: RealGitTests.canUseGit)) func noDefaultBranchMeansNoAnswer() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox, branch: "trunk")
        try commit(sandbox, "feature", "a.txt", "a")
        #expect(worktrees(main).count == 1)
        #expect(landing(main, "feature") == nil)
    }

    /// origin/HEAD names the default branch; the local one is stale, so the remote's has it.
    @Test(.enabled(if: RealGitTests.canUseGit)) func theRemotesDefaultBranchCounts() throws {
        let sandbox = try Sandbox()
        let upstream = try repo(sandbox, branch: "develop")
        try git(["clone", "-q", upstream, sandbox.root + "/clone"])
        let clone = sandbox.root + "/clone"
        try git(["-C", clone, "worktree", "add", "-q", sandbox.root + "/work", "-b", "work"])
        try commit(sandbox, "work", "a.txt", "a")
        try git(["-C", upstream, "fetch", "-q", clone, "work"])
        try git(["-C", upstream, "merge", "-q", "--ff-only", "FETCH_HEAD"])
        try git(["-C", clone, "fetch", "-q"])
        #expect(landing(clone, "work") == .landed(into: "origin/develop"))
        try git(["-C", clone, "merge", "-q", "--ff-only", "origin/develop"])
        #expect(landing(clone, "work") == .landed(into: "develop"))
    }

    /// While neither commit moves, what was found is reused and no trial merge runs.
    @Test(.enabled(if: RealGitTests.canUseGit)) func unchangedCommitsAreNotAskedAgain() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try commit(sandbox, "feature", "a.txt", "a")
        let store = WorktreeStore(url: URL(fileURLWithPath: sandbox.root + "/Corral/worktrees.json"))
        let calls = GitCalls()
        let counting: LandingCheck.Run = { repo, arguments, environment in
            calls.add(arguments.first ?? "")
            return LandingCheck.git(repo, arguments, environment)
        }
        let all = worktrees(main)
        let path = try #require(all.first?.path)

        #expect(LandingCheck.landings(all, store: store, run: counting)[path] == .open(commits: 1, base: "main"))
        #expect(calls.count("merge-tree") == 1)
        #expect(store.landings[path]?.landing == .open(commits: 1, base: "main"))

        calls.reset()
        #expect(LandingCheck.landings(all, store: store, run: counting)[path] == .open(commits: 1, base: "main"))
        #expect(calls.count("merge-tree") == 0 && calls.count("rev-list") == 0)
        #expect(calls.total == 2)

        // Main takes the change: asked again.
        try git(["-C", main, "merge", "-q", "--squash", "feature"])
        try git(["-C", main, "commit", "-q", "-m", "squashed"])
        calls.reset()
        #expect(LandingCheck.landings(all, store: store, run: counting)[path] == .landed(into: "main"))
        #expect(calls.count("merge-tree") == 1)

        // Gone, it's forgotten.
        try git(["-C", main, "worktree", "remove", "--force", path])
        _ = LandingCheck.landings([], store: store, run: counting)
        #expect(store.landings.isEmpty)
    }

    /// The trial merge leaves the repository's objects as they were.
    @Test(.enabled(if: RealGitTests.canUseGit)) func lookingWritesNothingToTheRepository() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try commit(sandbox, "feature", "a.txt", "feature's")
        try commit(sandbox, "repo", "b.txt", "main's")
        func objects() throws -> String { try git(["-C", main, "count-objects"]) }
        let before = try objects()
        #expect(landing(main, "feature") == .open(commits: 1, base: "main"))
        #expect(try objects() == before)
    }

    @Test func readsWorktreeList() {
        let sha = String(repeating: "a", count: 40)
        let output = "worktree /r\0HEAD \(sha)\0branch refs/heads/main\0\0worktree /r/w one\0HEAD \(String(repeating: "0", count: 40))\0detached\0\0"
            + "worktree /r/w two\0HEAD \(sha)\0detached\0locked\0\0"
        #expect(LandingCheck.heads(inPorcelain: output) == ["/r": sha, "/r/w two": sha])
    }

    @Test func oldStoresDecodeWithoutLandings() throws {
        let json = #"{"schema": 3, "repositories": [], "measured": {}, "trashed": []}"#
        let state = try JSONDecoder().decode(WorktreeStore.State.self, from: Data(json.utf8))
        #expect(state.landings.isEmpty && !state.lossy)
    }
}

/// Git commands a test's runner saw, by subcommand.
final class GitCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []

    func add(_ command: String) { lock.withLock { seen.append(command) } }
    func reset() { lock.withLock { seen.removeAll() } }
    func count(_ command: String) -> Int { lock.withLock { seen.filter { $0 == command }.count } }
    var total: Int { lock.withLock { seen.count } }
}
