@testable import CorralCore
import Foundation
import Testing

/// Whether a worktree's commit is in the default branch, asked of real git in a temporary folder.
/// One at a time: every test waiting on git at once can take all of Swift's threads, leaving
/// none to read git's output.
struct LandingTests {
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
        let store = WorktreeStore(url: URL(fileURLWithPath: Paths.parent(main) + "/Landings/worktrees.json"))
        let records = LandingCheck.landings(all, store: store)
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

    /// A merge driver can throw away what the branch changed, which isn't having it.
    @Test(.enabled(if: RealGitTests.canUseGit)) func aMergeDriverDoesntMakeItLanded() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try commit(sandbox, "repo", ".gitattributes", "config.xml merge=ours\n")
        try commit(sandbox, "repo", "config.xml", "base\n")
        try git(["-C", sandbox.root + "/feature", "merge", "-q", "main"])
        try git(["-C", main, "config", "merge.ours.driver", "true"])
        try commit(sandbox, "feature", "config.xml", "work\n")
        try commit(sandbox, "repo", "config.xml", "main's own\n")
        #expect(landing(main, "feature") == .open(commits: 1, base: "main"))
    }

    @Test(.enabled(if: RealGitTests.canUseGit)) func aBranchWithWorkOfItsOwnIsOpen() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try commit(sandbox, "feature", "a.txt", "a")
        try git(["-C", main, "merge", "-q", "--ff-only", "feature"])
        try commit(sandbox, "feature", "b.txt", "not merged")
        #expect(landing(main, "feature") == .open(commits: 1, base: "main"))
    }

    /// A detached worktree's commits land too, and one that never made any is empty.
    @Test(.enabled(if: RealGitTests.canUseGit)) func aDetachedHeadInMainHasLanded() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try git(["-C", main, "worktree", "add", "-q", "--detach", sandbox.root + "/agent"])
        #expect(landing(main, "agent") == .empty(base: "main"))
        try commit(sandbox, "agent", "a.txt", "a")
        try git(["-C", main, "merge", "-q", "--ff-only", git(["-C", sandbox.root + "/agent", "rev-parse", "HEAD"])])
        #expect(landing(main, "agent") == .landed(into: "main"))
    }

    /// Nothing was ever committed in it, whatever else it was moved to; once something was,
    /// that stays true even after the branch goes back to where it started.
    @Test(.enabled(if: RealGitTests.canUseGit)) func aBranchNothingWasCommittedToIsEmpty() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        let feature = sandbox.root + "/feature"
        #expect(landing(main, "feature") == .empty(base: "main"))
        // Catching up with main, by a fast-forward or a rebase with nothing to replay, commits nothing.
        try commit(sandbox, "repo", "a.txt", "main moves on")
        try git(["-C", feature, "merge", "-q", "main"])
        try commit(sandbox, "repo", "b.txt", "and on")
        try git(["-C", feature, "rebase", "-q", "main"])
        #expect(landing(main, "feature") == .empty(base: "main"))
        // The same commit as before, so what's remembered about it still stands, but it's not empty.
        try commit(sandbox, "feature", "c.txt", "tried something")
        try git(["-C", feature, "reset", "-q", "--hard", "HEAD~1"])
        #expect(landing(main, "feature") == .landed(into: "main"))
    }

    /// Commits made on the branch before this worktree had it count too.
    @Test(.enabled(if: RealGitTests.canUseGit)) func commitsMadeOnTheBranchElsewhereCount() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        try commit(sandbox, "feature", "a.txt", "a")
        try git(["-C", main, "merge", "-q", "--ff-only", "feature"])
        try git(["-C", main, "worktree", "remove", sandbox.root + "/feature"])
        try git(["-C", main, "worktree", "add", "-q", sandbox.root + "/again", "feature"])
        #expect(landing(main, "again") == .landed(into: "main"))
    }

    @Test func readsWhatALogEntryDid() {
        for made in ["commit: x", "commit (initial): x", "commit (amend): x", "commit (merge): x", "cherry-pick: x", "revert: x", "am: x",
                     "merge main: Merge made by the 'ort' strategy.", "pull: Merge made by the 'ort' strategy.", "rebase (pick): x",
                     "rebase (squash): x", "rebase (continue): x", "pull --rebase origin main (pick): x", "commit: say so: Fast-forward"] {
            #expect(LandingCheck.madeCommit(made[...]), "\(made)")
        }
        for moved in ["", "branch: Created from HEAD", "checkout: moving from main to feature", "reset: moving to HEAD~1", "merge main: Fast-forward",
                      "pull: Fast-forward", "pull origin main: Fast-forward", "cherry-pick: fast-forward", "rebase (start): checkout main",
                      "rebase (finish): returning to refs/heads/feature", "rebase (abort): updating HEAD", "pull --rebase (start): checkout abc",
                      "clone: from git@example.com:x/y.git", "Branch: renamed refs/heads/a to refs/heads/b"] {
            #expect(!LandingCheck.madeCommit(moved[...]), "\(moved)")
        }
    }

    /// Two branches, neither with a name that says it's the default one: Corral says it can't
    /// compare, rather than that it hasn't yet, and writes nothing an older Corral can't read.
    @Test(.enabled(if: RealGitTests.canUseGit)) func noDefaultBranchSaysSo() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox, branch: "trunk")
        // Whatever this Mac starts repositories on.
        try git(["-C", main, "config", "init.defaultBranch", "no-such-branch"])
        try commit(sandbox, "feature", "a.txt", "a")
        #expect(landing(main, "feature") == .noBase)
        #expect(WorktreeStore(url: URL(fileURLWithPath: sandbox.root + "/Landings/worktrees.json")).landings.isEmpty)
        // The branch git is told to start repositories on is the default one.
        try git(["-C", main, "config", "init.defaultBranch", "trunk"])
        #expect(landing(main, "feature") == .open(commits: 1, base: "trunk"))
    }

    /// The only branch is the default one, unless it's the worktree's own, which would always
    /// have everything the worktree does.
    @Test(.enabled(if: RealGitTests.canUseGit)) func theOnlyBranchIsTheDefault() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox, branch: "trunk")
        try git(["-C", main, "config", "init.defaultBranch", "no-such-branch"])
        try git(["-C", main, "worktree", "add", "-q", "--detach", sandbox.root + "/agent"])
        try git(["-C", main, "worktree", "remove", sandbox.root + "/feature"])
        try git(["-C", main, "branch", "-q", "-D", "feature"])
        #expect(landing(main, "agent") == .empty(base: "trunk"))
        try git(["-C", main, "checkout", "-q", "--detach"])
        try git(["-C", sandbox.root + "/agent", "checkout", "-q", "trunk"])
        try commit(sandbox, "agent", "a.txt", "work")
        #expect(landing(main, "agent") == .noBase)
    }

    /// What an older Corral wrote down for a worktree nothing was committed in, that it landed,
    /// doesn't stand; and what's written back is still something it can read.
    @Test(.enabled(if: RealGitTests.canUseGit)) func olderAnswersAreReadAgain() throws {
        let sandbox = try Sandbox()
        let main = try repo(sandbox)
        let store = WorktreeStore(url: URL(fileURLWithPath: sandbox.root + "/Landings/worktrees.json"))
        let feature = try #require(worktrees(main).first)
        let head = try git(["-C", main, "rev-parse", "main"])
        store.saveLandings([feature.path: LandingRecord(head: head, targets: [head], landing: .landed(into: "main"))], checked: [feature.path])
        #expect(landing(main, "feature") == .empty(base: "main"))
        #expect(store.landings[feature.path]?.landing == .landed(into: "main"))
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

        #expect(LandingCheck.landings(all, store: store, run: counting)[path]?.landing == .open(commits: 1, base: "main"))
        #expect(calls.count("merge-tree") == 1)
        #expect(store.landings[path]?.landing == .open(commits: 1, base: "main"))

        calls.reset()
        #expect(LandingCheck.landings(all, store: store, run: counting)[path]?.landing == .open(commits: 1, base: "main"))
        #expect(calls.count("merge-tree") == 0 && calls.count("rev-list") == 0)
        #expect(calls.total == 2)

        // Main takes the change: asked again.
        try git(["-C", main, "merge", "-q", "--squash", "feature"])
        try git(["-C", main, "commit", "-q", "-m", "squashed"])
        calls.reset()
        #expect(LandingCheck.landings(all, store: store, run: counting)[path]?.landing == .landed(into: "main"))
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
