@testable import CorralCore
import Foundation
import Testing

/// Which rows may be out of date, and when Corral looks again.
struct FreshnessTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

    /// Git was asked, and the size measured, this long ago.
    func entry(asked: TimeInterval, measured: TimeInterval? = nil, head: String? = "a", work: Int? = 0) -> WorktreeStore.Measured {
        WorktreeStore.Measured(
            usage: DiskUsage(), git: GitState(changes: 0, unsavedCommits: 0, work: work, changedBytes: 0, head: head, checkedAt: Self.ago(asked)),
            measuredAt: Self.ago(measured ?? asked), signature: ""
        )
    }

    @Test func aChangeSinceItWasAskedIsStale() {
        var freshness = WorktreeFreshness()
        let known = entry(asked: 1_000)
        func isStale() -> Bool { freshness.isStale("/w/a", entry: known, landing: nil, now: Self.now) }
        #expect(!isStale())
        freshness.noteChange(["/w/b"], at: Self.ago(10))
        #expect(!isStale())
        // Something ran in it since.
        freshness.noteRunning("/w/a", at: Self.ago(900))
        #expect(isStale())
        #expect(!freshness.isStale("/w/a", entry: entry(asked: 800), landing: nil, now: Self.now))
        freshness.noteChange(["/w/a"], at: Self.ago(700))
        #expect(freshness.isStale("/w/a", entry: entry(asked: 800), landing: nil, now: Self.now))
        // An older event arriving late doesn't undo a newer one.
        freshness.noteChange(["/w/a"], at: Self.ago(5_000))
        #expect(freshness.touched("/w/a") == Self.ago(700))
    }

    /// Git was asked since, but not through its files: when someone last edited it isn't known,
    /// which matters for a day.
    @Test func workedInTodayButNotMeasuredIsStale() {
        var freshness = WorktreeFreshness()
        freshness.noteChange(["/w/a"], at: Self.ago(100))
        #expect(freshness.isStale("/w/a", entry: entry(asked: 50, measured: 1_000), landing: nil, now: Self.now))
        #expect(!freshness.isStale("/w/a", entry: entry(asked: 50, measured: 50), landing: nil, now: Self.now))
        #expect(!freshness.isStale("/w/a", entry: entry(asked: -90_000, measured: 1_000), landing: nil, now: Self.now.addingTimeInterval(90_100)))
    }

    /// An older Corral's answer doesn't say what's work, so it's asked again for someone looking.
    @Test func anOlderCorralsAnswerIsStale() {
        var freshness = WorktreeFreshness()
        let old = entry(asked: 10, work: nil)
        #expect(freshness.isStale("/w/a", entry: old, landing: nil, now: Self.now))
        #expect(freshness.shouldAsk("/w/a", entry: old, isOpen: true, now: Self.now) && !freshness.shouldAsk("/w/a", entry: old, isOpen: false, now: Self.now))
        freshness.noteAsked("/w/a", at: Self.now)
        #expect(!freshness.shouldAsk("/w/a", entry: old, isOpen: true, now: Self.now))
    }

    /// While git's answer and the landing are about different commits, neither is trusted.
    @Test func aCommitNotComparedYetIsStale() {
        let freshness = WorktreeFreshness()
        func record(_ head: String) -> LandingRecord { LandingRecord(head: head, targets: ["m"], landing: .landed(into: "main")) }
        #expect(!freshness.isStale("/w/a", entry: entry(asked: 10), landing: record("a"), now: Self.now))
        #expect(freshness.isStale("/w/a", entry: entry(asked: 10), landing: record("b"), now: Self.now))
    }

    /// While nothing is heard, everything asked before then is stale, and asked again only for
    /// someone looking.
    @Test func losingTrackMakesEverythingStale() {
        var freshness = WorktreeFreshness()
        freshness.lostTrack(at: Self.ago(100))
        let old = entry(asked: 500)
        let fresh = entry(asked: 50)
        #expect(freshness.isStale("/w/a", entry: old, landing: nil, now: Self.now) && !freshness.isStale("/w/a", entry: fresh, landing: nil, now: Self.now))
        #expect(freshness.shouldAsk("/w/a", entry: old, isOpen: true, now: Self.now) && !freshness.shouldAsk("/w/a", entry: fresh, isOpen: true, now: Self.now))
        #expect(!freshness.shouldAsk("/w/a", entry: old, isOpen: false, now: Self.now))
        // It doesn't mean a thousand sizes to measure again.
        #expect(!freshness.shouldMeasure("/w/a", entry: old, isOpen: true, now: Self.now))
        // Asked and git didn't say: not asked over and over.
        freshness.noteAsked("/w/a", at: Self.ago(20))
        #expect(!freshness.shouldAsk("/w/a", entry: old, isOpen: true, now: Self.now))
        #expect(freshness.hasChanged("/w/a", since: Self.ago(200)) && !freshness.hasChanged("/w/a", since: Self.ago(50)))
    }

    /// It's left alone for a while first: ten seconds while the panel is open, a minute and a
    /// half otherwise.
    @Test func waitsUntilItsLeftAlone() {
        var freshness = WorktreeFreshness()
        let known = entry(asked: 1_000)
        freshness.noteChange(["/w/a"], at: Self.ago(5))
        #expect(!freshness.shouldAsk("/w/a", entry: known, isOpen: true, now: Self.now))
        #expect(freshness.shouldAsk("/w/a", entry: known, isOpen: true, now: Self.now.addingTimeInterval(5)))
        #expect(!freshness.shouldAsk("/w/a", entry: known, isOpen: false, now: Self.now.addingTimeInterval(5)))
        #expect(freshness.shouldAsk("/w/a", entry: known, isOpen: false, now: Self.now.addingTimeInterval(85)))
        #expect(freshness.shouldMeasure("/w/a", entry: known, isOpen: false, now: Self.now.addingTimeInterval(85)))
        freshness.noteAsked("/w/a", at: Self.now)
        freshness.noteMeasured("/w/a", at: Self.now)
        #expect(!freshness.shouldAsk("/w/a", entry: known, isOpen: true, now: Self.now.addingTimeInterval(200)))
        #expect(!freshness.shouldMeasure("/w/a", entry: known, isOpen: true, now: Self.now.addingTimeInterval(200)))
    }

    @Test func remembersWhatWasntLookedAt() {
        var freshness = WorktreeFreshness()
        freshness.noteChange(["/w/a", "/w/b", "/w/gone"], at: Self.ago(100))
        #expect(freshness.unasked(["/w/a": entry(asked: 500), "/w/b": entry(asked: 50)]) == ["/w/a"])
        freshness.keep(["/w/b"])
        #expect(freshness.touched("/w/a") == nil && freshness.touched("/w/b") != nil)
    }

    // MARK: Working through a list

    /// No more than four at once, each handed over as it's done.
    @Test func doesAFewAtATime() async {
        let counter = Counter()
        var done: [Int] = []
        await Background.each(0..<20, limit: 4, .userInitiated) { item in
            counter.enter()
            usleep(2_000)
            counter.leave()
            return item * 2
        } done: { item, result in
            #expect(result == item * 2)
            done.append(item)
        }
        #expect(done.sorted() == Array(0..<20))
        #expect(counter.most <= 4 && counter.most > 1)
    }

    /// Cancelled, what's under way finishes and nothing else starts.
    @Test func stopsBetweenTwoWhenCancelled() async {
        let counter = Counter()
        let task = Task {
            var handed = 0
            await Background.each(0..<100, limit: 2, .userInitiated) { _ in
                counter.enter()
                usleep(20_000)
                counter.leave()
            } done: { _, _ in handed += 1 }
            return handed
        }
        while counter.finished < 2 { try? await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        let handed = await task.value
        #expect(counter.running == 0)
        #expect(counter.finished < 10 && handed <= counter.finished)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var running = 0
        private(set) var most = 0
        private var ended = 0
        var finished: Int { lock.withLock { ended } }

        func enter() {
            lock.withLock {
                running += 1
                most = max(most, running)
            }
        }

        func leave() {
            lock.withLock {
                running -= 1
                ended += 1
            }
        }
    }
}

/// The report the panel asks for every two seconds.
struct ReportIndexTests {
    func worktree(_ path: String) -> LinkedWorktree {
        LinkedWorktree(path: path, adminDir: "/r/.git/worktrees/x", repoPath: "/r", repoName: "r", name: Paths.name(path), branch: nil, detached: true)
    }

    /// The same answers as comparing every process with every worktree: the first process listed
    /// in a folder or below it names it, and a folder whose name only starts the same isn't one.
    @Test func findsWhosInEachFolder() {
        let processes = [
            ProcessRecord(pid: 900_010, ppid: 1, path: "/usr/bin/git", args: ["git", "fsmonitor--daemon", "run"], cwd: "/w/a"),
            ProcessRecord(pid: 900_011, ppid: 1, path: "/bin/zsh", cwd: "/w/ab/src"),
            ProcessRecord(pid: 900_012, ppid: 1, path: "/opt/node", cwd: "/w/b/src/deep"),
            ProcessRecord(pid: 900_013, ppid: 1, path: "/bin/bash", cwd: "/w/b"),
            ProcessRecord(pid: 900_014, ppid: 1, path: "/bin/fish", cwd: nil),
            ProcessRecord(pid: 900_015, ppid: 1, path: "/bin/login", cwd: "/"),
        ]
        func record(_ cwd: String) -> HibernationRecord {
            HibernationRecord(
                harness: .claude, host: AgentHost(kind: .terminal, name: "iTerm"), sessionID: "s", title: "t", cwd: cwd, checkout: nil,
                resume: .command(argv: ["claude"], cwd: cwd), tty: nil, memory: 0, hibernatedAt: Date()
            )
        }
        let report = IdleWorktrees.report(
            ["/w/a", "/w/ab", "/w/b", "/w/c"].map(worktree), measured: [:], running: [], processes: processes,
            hibernated: [record("/w/b/src"), record("/w/c"), record("/w/b")]
        )
        let holds = Dictionary(uniqueKeysWithValues: report.worktrees.map { ($0.worktree.path, $0.holds) })
        #expect(holds == ["/w/a": [], "/w/ab": [.inUse("zsh")], "/w/b": [.inUse("node"), .hibernated], "/w/c": [.hibernated]])
    }

    /// A thousand worktrees and a thousand processes, twenty times over. Release builds take
    /// about 2 ms each; comparing them all, a debug build took seconds.
    @Test func aThousandOfEachIsQuick() {
        let worktrees = (0..<1_000).map { worktree("/Users/me/Developer/repo/.claude/worktrees/some-task-\($0)") }
        let processes = (0..<1_000).map { ProcessRecord(pid: Int32(800_000 + $0), ppid: 1, path: "/bin/zsh", cwd: "/Users/me/Developer/other-\($0)/packages/core") }
        let clock = ContinuousClock()
        let took = clock.measure { for _ in 0..<20 { _ = IdleWorktrees.report(worktrees, measured: [:], running: [], processes: processes, hibernated: []) } }
        #expect(took < .seconds(5))
    }
}
