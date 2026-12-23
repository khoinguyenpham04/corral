@testable import CorralCore
import CoreServices
import Foundation
import Testing

/// What a listener heard, to wait on.
final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var batch = WorktreeEvents.Batch()
    private var health: [WorktreeEvents.Health] = []

    func add(_ new: WorktreeEvents.Batch) {
        lock.withLock {
            batch.worktrees.formUnion(new.worktrees)
            batch.repositories.formUnion(new.repositories)
            batch.listChanged = batch.listChanged || new.listChanged
            batch.everything = batch.everything || new.everything
            batch.latest = new.latest
        }
    }

    func add(_ new: WorktreeEvents.Health) { lock.withLock { health.append(new) } }
    func clear() { lock.withLock { batch = WorktreeEvents.Batch() } }
    var all: WorktreeEvents.Batch { lock.withLock { batch } }
    var healths: [WorktreeEvents.Health] { lock.withLock { health } }

    func wait(_ limit: TimeInterval = 20, _ test: (Heard) -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(limit)
        while !test(self) {
            guard Date() < end else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}

@Suite(.serialized) struct WorktreeEventsTests {
    /// Folders laid out like a repository with this many worktrees, without git.
    static func worktrees(_ sandbox: Sandbox, _ count: Int) throws -> [LinkedWorktree] {
        try (0..<count).map { index in
            let path = try sandbox.directory("work/w\(index)")
            _ = try sandbox.directory("work/w\(index)/src")
            let entry = try sandbox.directory("repo/dot-git/worktrees/w\(index)")
            _ = try sandbox.directory("repo/dot-git/refs/heads")
            return LinkedWorktree(
                path: path, adminDir: entry, repoPath: sandbox.root + "/repo", repoName: "repo", name: "w\(index)", branch: "w\(index)", detached: false
            )
        }
    }

    static func listen(_ sandbox: Sandbox, _ heard: Heard, extraFlags: Int = 0, latency: TimeInterval = 0.2, patience: TimeInterval = 15) -> WorktreeEvents {
        WorktreeEvents(
            canary: sandbox.root + "/canary", latency: latency, patience: patience, extraFlags: extraFlags,
            deliver: { heard.add($0) }, healthChanged: { heard.add($0) }
        )
    }

    /// Which worktree a change belongs to: by its files, or by git's entry for it. A branch
    /// moving belongs to the repository, and a new entry to the list.
    @Test func saysWhatChanged() async throws {
        let sandbox = try Sandbox()
        let heard = Heard()
        let worktrees = try Self.worktrees(sandbox, 3)
        let events = Self.listen(sandbox, heard)
        events.watch(WatchedFolders(worktrees), since: WorktreeEvents.now)
        #expect(await heard.wait { $0.healths.last == .working })
        heard.clear()

        try sandbox.file("work/w0/src/a.txt", "edited")
        try sandbox.file("repo/dot-git/worktrees/w1/HEAD", "a commit")
        #expect(await heard.wait { $0.all.worktrees == [worktrees[0].path, worktrees[1].path] })
        // A change can be told twice, so the ones above may show up again below.
        #expect(heard.all.repositories.isEmpty && !heard.all.listChanged && !heard.all.everything)
        heard.clear()

        try sandbox.file("repo/dot-git/refs/heads/main", "moved")
        #expect(await heard.wait { $0.all.repositories == [sandbox.root + "/repo"] })
        #expect(!heard.all.worktrees.contains(worktrees[2].path) && !heard.all.listChanged)
        heard.clear()

        try sandbox.file("repo/dot-git/worktrees/new/HEAD", "ref: refs/heads/new")
        #expect(await heard.wait { $0.all.listChanged })
        #expect(!heard.all.worktrees.contains(worktrees[2].path))
        events.stop()
    }

    /// Everything that happened before is delivered by the time catching up is done, without
    /// waiting for FSEvents to hand over what it holds back.
    @Test func catchingUpHearsEverythingSoFar() async throws {
        let sandbox = try Sandbox()
        let heard = Heard()
        let worktrees = try Self.worktrees(sandbox, 40)
        let events = Self.listen(sandbox, heard, latency: 3)
        #expect(await events.catchUp(within: 5) == false)
        events.watch(WatchedFolders(worktrees), since: WorktreeEvents.now)
        #expect(await heard.wait { $0.healths.last == .working })
        for index in 0..<100 {
            heard.clear()
            // A few at once, the last right before.
            let changed = [index % 40, (index * 7 + 3) % 40, (index * 13 + 5) % 40]
            for worktree in changed { try sandbox.file("work/w\(worktree)/src/\(index).txt", "just now") }
            #expect(await events.catchUp(within: 10))
            #expect(heard.all.worktrees.isSuperset(of: changed.map { worktrees[$0].path }))
        }
        events.stop()
        #expect(await events.catchUp(within: 5) == false)
    }

    /// Watching other folders carries on from the last thing heard, so what happens in between
    /// isn't lost; it's never called broken on the way.
    @Test func changesDuringASwapAreHeard() async throws {
        let sandbox = try Sandbox()
        let heard = Heard()
        let worktrees = try Self.worktrees(sandbox, 4)
        let events = Self.listen(sandbox, heard)
        events.watch(WatchedFolders(Array(worktrees.prefix(2))), since: WorktreeEvents.now)
        #expect(await heard.wait { $0.healths.last == .working })
        events.watch(WatchedFolders([]), since: 0)
        try sandbox.file("work/w0/src/a.txt", "while nobody listened")
        events.watch(WatchedFolders(worktrees), since: 0)
        #expect(await heard.wait { $0.all.worktrees.contains(worktrees[0].path) })
        #expect(await heard.wait { $0.healths.last == .working })
        #expect(!heard.healths.contains(.broken))
        events.stop()
    }

    /// A worktree reached through a symlink: FSEvents gives the real path, and the change is
    /// still put down to the worktree as it's listed.
    @Test func symlinksLeadToTheSameWorktree() async throws {
        let sandbox = try Sandbox()
        let heard = Heard()
        var worktree = try #require(try Self.worktrees(sandbox, 1).first)
        try FileManager.default.createSymbolicLink(atPath: sandbox.root + "/link", withDestinationPath: sandbox.root + "/work")
        worktree.path = sandbox.root + "/link/w0"
        let folders = WatchedFolders([worktree])
        #expect(folders.covers(worktree.path))
        let events = Self.listen(sandbox, heard)
        events.watch(folders, since: WorktreeEvents.now)
        try sandbox.file("work/w0/src/a.txt", "edited")
        #expect(await heard.wait { $0.all.worktrees == [worktree.path] })
        events.stop()
    }

    /// Corral's own folder can't be written to, so nothing proves changes are heard.
    @Test func withoutProofItsBroken() async throws {
        let sandbox = try Sandbox()
        let heard = Heard()
        let events = Self.listen(sandbox, heard)
        let folders = WatchedFolders(try Self.worktrees(sandbox, 1))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: sandbox.root)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.root) }
        events.watch(folders, since: WorktreeEvents.now)
        #expect(await heard.wait(5) { $0.healths.last == .broken })
        #expect(await events.catchUp(within: 1) == false)
        // Tried again once it can be.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.root)
        events.watch(folders, since: 0)
        #expect(await heard.wait { $0.healths.last == .working })
        events.stop()
    }

    /// Not heard in time is broken; heard after all, late on a busy Mac, it's working.
    @Test func aLateAnswerStillCounts() async throws {
        let sandbox = try Sandbox()
        let heard = Heard()
        let events = Self.listen(sandbox, heard, patience: 0)
        events.watch(WatchedFolders(try Self.worktrees(sandbox, 1)), since: WorktreeEvents.now)
        #expect(await heard.wait { $0.healths == [.broken, .working] })
        events.stop()
    }

    @Test func eventsAboveAndLost() {
        let worktrees = ["a", "b"].map {
            LinkedWorktree(path: "/none/w/\($0)", adminDir: "/none/r/.git/worktrees/\($0)", repoPath: "/none/r", repoName: "r", name: $0, branch: $0, detached: false)
        }
        let folders = WatchedFolders(worktrees)
        func note(_ path: String, unclear: Bool = false) -> WorktreeEvents.Batch {
            var batch = WorktreeEvents.Batch()
            folders.note(path, isUnclear: unclear, in: &batch)
            return batch
        }
        #expect(note("/none/w/a/src/").worktrees == ["/none/w/a"])
        #expect(note("/none/w/ab/").worktrees.isEmpty && !note("/none/w/ab/").everything)
        #expect(note("/none/w/", unclear: true).worktrees == ["/none/w/a", "/none/w/b"])
        #expect(note("/none/r/.git/worktrees/b/").worktrees == ["/none/w/b"])
        #expect(note("/none/r/.git/worktrees/", unclear: true).worktrees == ["/none/w/a", "/none/w/b"])
        #expect(note("/none/r/.git/worktrees/").worktrees.isEmpty && note("/none/r/.git/worktrees/").listChanged)
        #expect(note("/elsewhere/", unclear: true).everything)
    }

    // MARK: 256 file descriptors

    /// Runs the tests below in a process of its own, limited to the 256 open files an app gets
    /// by default, so running out doesn't take the other tests with it.
    @Test(.enabled(if: !isLimited && Paths.name(CommandLine.arguments[0]) == "corral-tests")) func worksWithin256Descriptors() async throws {
        let result = await Background.run(.utility) { () -> (status: Int32, output: String)? in
            Subprocess.runStatus(
                "/bin/sh", ["-c", "ulimit -n 256 && exec \"$0\" --filter WorktreeEventsLimitTests 2>&1", CommandLine.arguments[0]],
                environment: ["CORRAL_TEST_LIMIT": "1"], timeout: 90
            )
        }
        #expect(result?.status == 0 && result?.output.contains("with 2 tests") == true, "\(result?.output ?? "It ran out of time.")")
    }

    static var isLimited: Bool { ProcessInfo.processInfo.environment["CORRAL_TEST_LIMIT"] != nil }
}

@Suite(.serialized, .enabled(if: WorktreeEventsTests.isLimited)) struct WorktreeEventsLimitTests {
    static var openFiles: Int { (0..<256).count { fcntl(Int32($0), F_GETFD) != -1 } }

    @Test func aThousandWorktreesTakeNoDescriptors() async throws {
        var limit = rlimit()
        #expect(getrlimit(RLIMIT_NOFILE, &limit) == 0 && limit.rlim_cur == 256)
        let sandbox = try Sandbox()
        let heard = Heard()
        let worktrees = try WorktreeEventsTests.worktrees(sandbox, 1_000)
        let before = Self.openFiles
        let events = WorktreeEventsTests.listen(sandbox, heard)
        events.watch(WatchedFolders(worktrees), since: WorktreeEvents.now)
        #expect(await heard.wait { $0.healths.last == .working })
        #expect(Self.openFiles <= before + 2, "\(before) before, \(Self.openFiles) with 1,000 worktrees")
        heard.clear()
        try sandbox.file("work/w999/src/a.txt", "edited")
        #expect(await heard.wait { $0.all.worktrees == [worktrees[999].path] })
        #expect(!heard.healths.contains(.broken))
        events.stop()
    }

    /// The way Corral used to watch goes silent here while saying it started. The canary tells,
    /// and watching without the flag then works.
    @Test func aStreamThatHearsNothingIsBroken() async throws {
        let sandbox = try Sandbox()
        let heard = Heard()
        let worktrees = try WorktreeEventsTests.worktrees(sandbox, 40)
        let deaf = WorktreeEventsTests.listen(sandbox, heard, extraFlags: kFSEventStreamCreateFlagWatchRoot, patience: 4)
        deaf.watch(WatchedFolders(worktrees), since: WorktreeEvents.now)
        #expect(await heard.wait(10) { $0.healths == [.broken] })
        try? sandbox.file("work/w0/src/a.txt", "edited")
        try await Task.sleep(for: .seconds(2))
        #expect(heard.all.worktrees.isEmpty)
        deaf.stop()

        let again = Heard()
        let events = WorktreeEventsTests.listen(sandbox, again)
        events.watch(WatchedFolders(worktrees), since: WorktreeEvents.now)
        #expect(await again.wait { $0.healths == [.working] })
        events.stop()
    }
}
