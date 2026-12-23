@testable import CorralCore
import Foundation
import Testing

/// What Corral says is uncommitted in a worktree, asked of real git in a temporary folder.
struct WorktreeGitTests {
    let sandbox: Sandbox
    let real = RealGitTests()

    init() throws { sandbox = try Sandbox() }

    @discardableResult
    func git(_ arguments: String...) throws -> String { try real.git(["-C", sandbox.root + "/feature"] + arguments) }

    /// A worktree on a branch with these files committed.
    func worktree(_ files: [String: String]) throws -> LinkedWorktree {
        let main = try real.repo(sandbox)
        // Not what whoever runs this ignores everywhere.
        try git("config", "core.excludesFile", "/dev/null")
        for (path, text) in files { try sandbox.file("feature/" + path, text) }
        try git("add", ".")
        try git("commit", "-q", "-m", "files")
        return try real.worktree(main) { $0.branch == "feature" }
    }

    func paths(_ worktree: LinkedWorktree) -> [String]? { WorktreeGit.changes(of: worktree)?.map(\.path).sorted() }

    /// An edit behind assume-unchanged or skip-worktree counts, and so does deleting an
    /// assume-unchanged file; one that's only marked, even with a new date, doesn't. The index
    /// is left exactly as it was.
    @Test(.enabled(if: RealGitTests.canUseGit)) func editsGitStatusHidesCount() throws {
        let marked = ["assumed.txt", "gone.txt", "skipped.txt", "both.txt", "same-assumed.txt", "same-skipped.txt"]
        let worktree = try worktree(Dictionary(uniqueKeysWithValues: (marked + ["plain.txt", "dir/with space é.txt"]).map { ($0, "before\n") }))
        #expect(paths(worktree) == [])
        try git("update-index", "--assume-unchanged", "assumed.txt", "gone.txt", "both.txt", "same-assumed.txt", "dir/with space é.txt")
        try git("update-index", "--skip-worktree", "skipped.txt", "both.txt", "same-skipped.txt")
        #expect(paths(worktree) == [])
        for file in ["assumed.txt", "skipped.txt", "both.txt", "dir/with space é.txt"] { try sandbox.file("feature/" + file, "a local edit\n") }
        for file in ["same-assumed.txt", "same-skipped.txt"] { try sandbox.file("feature/" + file, "before\n") }
        try FileManager.default.removeItem(atPath: worktree.path + "/gone.txt")
        let index = URL(fileURLWithPath: worktree.adminDir + "/index")
        let before = try Data(contentsOf: index)
        let signature = WorktreeGit.signature(of: worktree)

        #expect(paths(worktree) == ["assumed.txt", "both.txt", "dir/with space é.txt", "gone.txt", "skipped.txt"])
        let state = WorktreeGit.state(of: worktree)
        #expect(state.changes == 5 && state.work == 5)
        #expect(state.changedBytes == UInt64(4 * "a local edit\n".utf8.count))
        #expect(try Data(contentsOf: index) == before)
        #expect(WorktreeGit.signature(of: worktree) == signature && state.signature == signature)
        #expect(try git("ls-files", "-v", "plain.txt", "assumed.txt", "skipped.txt") == "h assumed.txt\nH plain.txt\nS skipped.txt\n")
    }

    /// The files a sparse checkout leaves out aren't deletions, and neither is a skip-worktree
    /// file someone removed, which git can't tell from one.
    @Test(.enabled(if: RealGitTests.canUseGit)) func aSparseCheckoutHasNothingDeleted() throws {
        let worktree = try worktree(["in/a.txt": "a\n", "out/b.txt": "b\n", "out/c.txt": "c\n"])
        try git("sparse-checkout", "set", "in")
        #expect(!FileManager.default.fileExists(atPath: worktree.path + "/out/b.txt"))
        #expect(paths(worktree) == [])
        try git("update-index", "--assume-unchanged", "in/a.txt")
        try sandbox.file("feature/in/a.txt", "edited\n")
        #expect(paths(worktree) == ["in/a.txt"])
    }

    /// A split index keeps half of itself beside it, where the copy still finds it.
    @Test(.enabled(if: RealGitTests.canUseGit)) func aSplitIndexIsReadToo() throws {
        let worktree = try worktree(["a.txt": "a\n", "b.txt": "b\n"])
        try git("update-index", "--split-index")
        try git("update-index", "--assume-unchanged", "a.txt")
        try sandbox.file("feature/a.txt", "edited\n")
        #expect(paths(worktree) == ["a.txt"])
    }

    /// What tools leave behind isn't work while git doesn't track it. Everything else is, new
    /// files one by one.
    @Test(.enabled(if: RealGitTests.canUseGit)) func leftoversArentWork() throws {
        let worktree = try worktree(["src/a.txt": "a\n", ".claude/launch.json": "{}\n"])
        try sandbox.file("feature/.claude/settings.local.json", "{}")
        try sandbox.file("feature/.DS_Store", "x")
        try sandbox.file("feature/src/.DS_Store", "x")
        try FileManager.default.createSymbolicLink(atPath: worktree.path + "/node_modules", withDestinationPath: sandbox.root + "/repo/node_modules")
        var state = WorktreeGit.state(of: worktree)
        #expect(state.changes == 4 && state.work == 0)
        #expect(Set(state.changedFiles ?? []) == [".claude/settings.local.json", ".DS_Store", "src/.DS_Store", "node_modules"])

        // Tracked here, so an edit to it is someone's.
        try sandbox.file("feature/.claude/launch.json", "{\"edited\": true}\n")
        try sandbox.file("feature/new/one.txt", "1")
        try sandbox.file("feature/new/two.txt", "2")
        // Packages that aren't a link were installed here, and git isn't ignoring them.
        try sandbox.file("feature/src/node_modules/pkg/index.js", "1")
        state = WorktreeGit.state(of: worktree)
        #expect(state.changes == 8 && state.work == 4)

        // Staged, it's meant to be kept.
        try git("add", ".claude/settings.local.json")
        #expect(WorktreeGit.state(of: worktree).work == 5)
    }

    /// Dates and sizes come from the changed files themselves, and from its folder for one
    /// that's gone; only the first 20 are named.
    @Test(.enabled(if: RealGitTests.canUseGit)) func changesAreDatedAndSized() throws {
        let worktree = try worktree(["a.txt": "a\n", "dir/b.txt": "b\n"])
        let clean = WorktreeGit.state(of: worktree)
        #expect(clean.changes == 0 && clean.work == 0 && clean.changedBytes == 0 && clean.lastChanged == nil && clean.answered)
        #expect(clean.head == (try git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)))

        func date(_ path: String, _ seconds: TimeInterval) throws {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: worktree.path + "/" + path)
        }
        try sandbox.file("feature/.vscode/notes.md", "12345")
        try date(".vscode/notes.md", 1_700_000_000)
        try sandbox.file("feature/a.txt", "1234567890")
        try date("a.txt", 1_600_000_000)
        var state = WorktreeGit.state(of: worktree)
        #expect(state.changedBytes == 15)
        #expect(state.lastChanged == Date(timeIntervalSince1970: 1_700_000_000))

        try FileManager.default.removeItem(atPath: worktree.path + "/dir/b.txt")
        try date("dir", 1_750_000_000)
        state = WorktreeGit.state(of: worktree)
        #expect(state.changes == 3 && state.changedBytes == 15)
        #expect(state.lastChanged == Date(timeIntervalSince1970: 1_750_000_000))

        for index in 0..<30 { try sandbox.file("feature/many/\(index).txt", "x") }
        state = WorktreeGit.state(of: worktree)
        #expect(state.changes == 33 && state.changedFiles?.count == 20)
    }

    /// A changed file that can't be looked at leaves its size unknown, which keeps the worktree.
    @Test func whatCantBeSizedIsUnknown() throws {
        let gone = WorktreeGit.Change(path: "missing.txt", isNew: true, isDeleted: false, isStaged: false)
        #expect(WorktreeGit.measure([gone], in: sandbox.root) == nil)
        let worktree = LinkedWorktree(path: "/w/a", adminDir: "/r/.git/worktrees/a", repoPath: "/r", repoName: "r", name: "a", branch: "a", detached: false)
        let git = GitState(changes: 1, unsavedCommits: 0, work: 1, checkedAt: Date())
        #expect(git.answered)
        #expect(IdleWorktrees.holds(worktree, usage: DiskUsage(), git: git, processes: [], hibernated: []) == [.unchecked, .changes(1)])
    }

    /// Without git, or where git fails, everything is unknown rather than nothing.
    @Test(.enabled(if: RealGitTests.canUseGit)) func noAnswerIsUnknown() throws {
        let worktree = try worktree(["a.txt": "a"])
        try Data("not an index".utf8).write(to: URL(fileURLWithPath: worktree.adminDir + "/index"))
        let state = WorktreeGit.state(of: worktree)
        #expect(state.changes == nil && state.work == nil && state.changedBytes == nil && !state.answered)
    }

    /// Files put in a submodule's folder before the submodule was ever fetched: git status says
    /// nothing about them, so the worktree stays.
    @Test(.enabled(if: RealGitTests.canUseGit)) func filesInASubmoduleNeverSetUpKeepIt() throws {
        let worktree = try worktree(["a.txt": "a"])
        let commit = try git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try git("update-index", "--add", "--cacheinfo", "160000,\(commit),vendor/lib")
        try git("commit", "-q", "-m", "a submodule")
        _ = try sandbox.directory("feature/vendor/lib")
        var state = WorktreeGit.state(of: worktree)
        #expect(state.changes == 0 && state.hasSubmoduleFiles == false)
        try sandbox.file("feature/vendor/lib/notes.txt", "mine")
        state = WorktreeGit.state(of: worktree)
        #expect(state.changes == 0 && state.hasSubmoduleFiles == true)
        #expect(IdleWorktrees.holds(worktree, usage: DiskUsage(), git: state, processes: [], hibernated: []) == [.submodules])
    }

    /// A cherry-pick of several commits, stopped between two of them: the commit that clashed
    /// has been made, and the rest haven't been picked.
    @Test(.enabled(if: RealGitTests.canUseGit)) func aCherryPickWithStepsLeftIsBusy() throws {
        let worktree = try worktree(["a.txt": "a\n"])
        try git("checkout", "-q", "-b", "picks")
        for text in ["one\n", "two\n", "three\n"] {
            try sandbox.file("feature/a.txt", text)
            try git("commit", "-q", "-a", "-m", text)
        }
        try git("checkout", "-q", "feature")
        try sandbox.file("feature/a.txt", "mine\n")
        try git("commit", "-q", "-a", "-m", "mine")
        let path = try #require(Subprocess.git)
        func step(_ arguments: [String]) { _ = Subprocess.runStatus(path, ["-c", "user.name=Corral", "-c", "user.email=corral@example.com", "-C", worktree.path] + arguments, timeout: 30) }
        step(["cherry-pick", "picks~2", "picks~1", "picks"])
        #expect(WorktreeCatalog.operation(inAdmin: worktree.adminDir) == "cherry-pick")
        try sandbox.file("feature/a.txt", "one\n")
        step(["commit", "-q", "-a", "-m", "resolved"])
        #expect(!FileManager.default.fileExists(atPath: worktree.adminDir + "/CHERRY_PICK_HEAD"))
        #expect(WorktreeCatalog.operation(inAdmin: worktree.adminDir) == "cherry-pick")
        step(["cherry-pick", "--continue"])
        #expect(WorktreeCatalog.operation(inAdmin: worktree.adminDir) == nil)

        try sandbox.file("repo/.git/worktrees/feature/sequencer/todo", "revert abc123 one\nrevert def456 two\n")
        #expect(WorktreeCatalog.operation(inAdmin: worktree.adminDir) == "revert")
    }

    /// A branch for every line of commits only the worktree keeps, and nothing in it touched.
    @Test(.enabled(if: RealGitTests.canUseGit)) func commitsOnNoBranchGetOne() throws {
        let main = try real.repo(sandbox)
        try real.git(["-C", main, "branch", "review-pr-7"])
        try real.git(["-C", main, "worktree", "add", "-q", "--detach", sandbox.root + "/agent"])
        let inside = ["-C", sandbox.root + "/agent"]
        // One left behind, then two in a line.
        try real.git(inside + ["commit", "-q", "--allow-empty", "-m", "left behind"])
        try real.git(inside + ["checkout", "-q", "--detach", "main"])
        try real.git(inside + ["commit", "-q", "--allow-empty", "-m", "one"])
        try real.git(inside + ["commit", "-q", "--allow-empty", "-m", "two"])
        var agent = try real.worktree(main) { $0.path.hasSuffix("/agent") }
        agent.name = "Review PR #7"
        #expect(WorktreeGit.state(of: agent).unsavedCommits == 3)
        let signature = WorktreeGit.signature(of: agent)

        #expect(WorktreeFix.branch.apply(to: agent) == .branched(["Review-PR-7-2", "Review-PR-7-3"]))
        #expect(WorktreeGit.state(of: agent).unsavedCommits == 0)
        #expect(WorktreeGit.signature(of: agent) == signature)
        #expect(try real.git(["-C", main, "log", "-1", "--format=%s", "Review-PR-7-2"]) == "two\n")
        #expect(try real.git(["-C", main, "log", "-1", "--format=%s", "Review-PR-7-3"]) == "left behind\n")
        // Asked again, there's nothing left to do.
        #expect(WorktreeFix.branch.apply(to: agent) == .branched([]))
    }

    /// Too many to be worth a branch each: none is made, and it says so.
    @Test(.enabled(if: RealGitTests.canUseGit)) func tooManyLinesGetNoBranches() throws {
        let main = try real.repo(sandbox)
        try real.git(["-C", main, "worktree", "add", "-q", "--detach", sandbox.root + "/agent"])
        let inside = ["-C", sandbox.root + "/agent"]
        for number in 0...WorktreeGit.branchLimit {
            try real.git(inside + ["checkout", "-q", "--detach", "main"])
            try real.git(inside + ["commit", "-q", "--allow-empty", "-m", "try \(number)"])
        }
        let agent = try real.worktree(main) { $0.path.hasSuffix("/agent") }
        guard case .failed = WorktreeFix.branch.apply(to: agent) else { Issue.record("made branches"); return }
        #expect(try real.git(["-C", main, "branch", "--format=%(refname:short)"]).split(separator: "\n").filter { !$0.hasPrefix("(") } == ["feature", "main", "other"])
    }

    @Test(.enabled(if: RealGitTests.canUseGit)) func aLockComesOff() throws {
        let main = try real.repo(sandbox)
        try real.git(["-C", main, "worktree", "lock", sandbox.root + "/feature"])
        let feature = try real.worktree(main) { $0.branch == "feature" }
        #expect(feature.locked)
        #expect(WorktreeFix.unlock.apply(to: feature) == .unlocked)
        #expect(try !real.worktree(main) { $0.branch == "feature" }.locked)
        // Twice is as good as once.
        #expect(WorktreeFix.unlock.apply(to: feature) == .unlocked)
    }

    @Test func branchNames() {
        #expect(WorktreeGit.branchName("Fix: the ~login^ page..") == "Fix-the-login-page")
        #expect(WorktreeGit.branchName("codex/ab12") == "codex-ab12")
        #expect(WorktreeGit.branchName("日本語") == "日本語")
        #expect(WorktreeGit.branchName("…") == "worktree")
        #expect(WorktreeGit.freeName("Agent", ["agent", "agent-2/part"]) == "Agent-3")
        #expect(WorktreeGit.freeName("agent", ["agents"]) == "agent")
    }
}

/// `corral disk`, which looks for itself each time it runs.
struct WorktreeReportTests {
    /// An edit deep in a worktree, which nothing about its top folder or its git files gives
    /// away, is in the next report; a locked one isn't asked about and says it's stale.
    @Test(.enabled(if: RealGitTests.canUseGit)) func everythingItWouldCallReadyIsAskedAgain() throws {
        let sandbox = try Sandbox()
        let real = RealGitTests()
        let main = try real.repo(sandbox)
        for (path, text) in [("src/deep/a.txt", "a\n"), ("old.txt", "x\n")] { try sandbox.file("feature/" + path, text) }
        try real.git(["-C", sandbox.root + "/feature", "add", "."])
        try real.git(["-C", sandbox.root + "/feature", "commit", "-q", "-m", "files"])
        try real.git(["-C", main, "merge", "-q", "--ff-only", "feature"])
        try real.git(["-C", main, "worktree", "add", "-q", "--lock", sandbox.root + "/locked", "-b", "locked"])
        let store = WorktreeStore(url: URL(fileURLWithPath: sandbox.root + "/Corral/worktrees.json"))
        let monitor = WorktreeMonitor(store: store, home: sandbox.root + "/home")
        let checkout = Checkout(path: main, name: "repo", repoName: "repo", repoPath: main, kind: .main)
        func report(_ now: Date = Date()) -> [String: IdleWorktree] {
            let report = monitor.report(monitor.discover([checkout]), running: [main], processes: [], hibernated: [], now: now)
            return Dictionary(uniqueKeysWithValues: report.worktrees.map { (Paths.name($0.worktree.path), $0) })
        }
        let tomorrow = Date().addingTimeInterval(2 * 86_400)
        // A day on it's measured again; measured just now or not, nobody touched it since.
        #expect(report()["feature"]?.landing == .landed(into: "main"))
        #expect(report()["feature"]?.tier(now: tomorrow) == .finished)

        let path = try #require(report()["feature"]?.id)
        let before = try #require(store.measured[path])
        try sandbox.file("feature/src/deep/a.txt", "edited\n")
        #expect(!monitor.isSizeStale(try #require(monitor.discover([checkout]).first { $0.branch == "feature" }), entry: before))
        let after = report()
        #expect(after["feature"]?.git?.work == 1)
        #expect(after["feature"]?.isStale == false)
        #expect(after["feature"]?.tier(now: tomorrow) == .unfinished)
        #expect(store.measured[path]?.git.work == 1)
        #expect(store.measured[path]?.measuredAt == before.measuredAt)
        #expect(after["locked"]?.isStale == true && after["locked"]?.tier() == .blocked)
        // Sizes last a day here.
        #expect(monitor.isSizeStale(try #require(after["feature"]?.worktree), entry: store.measured[path], limit: WorktreeMonitor.unheardBackstop, now: tomorrow))
    }
}
