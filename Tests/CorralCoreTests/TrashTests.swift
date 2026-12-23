@testable import CorralCore
import Darwin
import Foundation
import Testing

extension WorktreeTrash.Outcome {
    var trashed: TrashedWorktree? { if case let .trashed(item) = self { item } else { nil } }
    var kept: WorktreeTrash.Kept? { if case let .kept(kept) = self { kept } else { nil } }
}

/// Moves to the Trash and back in a pretend repository, with what git would say made up.
struct WorktreeTrashTests {
    static let commit = "4f3c2b1a9e8d7c6b5a4f3c2b1a9e8d7c6b5a4f3c"

    /// What git would do to an entry, done to the files, for repos made in the sandbox.
    static func entries(
        unsaved: Int? = 0, staged: Bool? = false, knowsBranch: Bool = true, changes: [String] = [], unreadable: Bool = false
    ) -> WorktreeTrash.Entries {
        let extra = SavedIndex.Entry(path: "staged-in-a-copy.txt", mode: "100644", object: commit)
        return WorktreeTrash.Entries(
            head: { _ in commit },
            state: { admin in
                guard knowsBranch else { return .unknown }
                let head = WorktreeCatalog.read(admin + "/HEAD") ?? ""
                return head.hasPrefix("ref: refs/heads/") ? .branch(String(head.dropFirst("ref: refs/heads/".count))) : .detached
            },
            detach: { admin, commit in (try? (commit + "\n").write(toFile: admin + "/HEAD", atomically: false, encoding: .utf8)) != nil },
            attach: { admin, branch in (try? "ref: refs/heads/\(branch)\n".write(toFile: admin + "/HEAD", atomically: false, encoding: .utf8)) != nil },
            tip: { _, _ in commit },
            checkedOut: { _, _ in false },
            unsaved: { _, _ in unsaved },
            staged: { _ in staged.map { $0 ? [extra] : [] } },
            work: { _ in GitState(changes: changes.count, unsavedCommits: 0, changedBytes: UInt64(changes.count) << 10, checkedAt: Date()) },
            contents: { worktree in
                guard !unreadable else { return nil }
                return WorktreeContents(plan: SavePlan(files: changes.compactMap { path in
                    Found.at(worktree.path + "/" + path).stamp.map {
                        SavePlan.File(path: path, kind: .changed, bytes: $0.bytes, seconds: $0.seconds, nanoseconds: $0.nanoseconds)
                    }
                }))
            }
        )
    }

    /// A repo with a worktree that holds nothing uncommitted, as the panel would list it.
    func setUp(_ sandbox: Sandbox, store name: String = "Corral") throws -> (IdleWorktree, WorktreeStore) {
        let main = try sandbox.repo("meadow", worktrees: [("meadow/.claude/worktrees/iframe-block", "noah/iframe-block"), ("wt/other", "noah/other")])
        try sandbox.file("meadow/.claude/worktrees/iframe-block/src/index.ts", "export {}")
        let worktree = try #require(WorktreeCatalog.worktrees(in: [main + "/" + Sandbox.dotGit], dotGit: Sandbox.dotGit).first { $0.name == "iframe-block" })
        let store = WorktreeStore(url: URL(fileURLWithPath: sandbox.root + "/\(name)/worktrees.json"))
        let git = GitState(changes: 0, unsavedCommits: 0, checkedAt: Date())
        return (IdleWorktree(worktree: worktree, usage: DiskUsage(allocated: 8192, freeable: 4096, files: 2), git: git), store)
    }

    /// A whole clean-up, into a Trash folder in the sandbox.
    func trash(
        _ item: IdleWorktree, _ store: WorktreeStore, _ sandbox: Sandbox, processes: [ProcessRecord] = [], running: [String: String] = [:],
        bin: String = "Trash/.Trash", entries: WorktreeTrash.Entries = WorktreeTrashTests.entries()
    ) -> WorktreeTrash.Outcome {
        let folder = sandbox.root + "/" + bin
        return WorktreeTrash.clean(
            WorktreeTrash.Checked(item: item), processes: processes, running: running, store: store, copies: SavedCopies(beside: store),
            dotGit: Sandbox.dotGit, entries: entries,
            trash: { url in
                Result {
                    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    let destination = URL(fileURLWithPath: folder + "/" + url.lastPathComponent)
                    try FileManager.default.moveItem(at: url, to: destination)
                    return destination
                }
            },
            after: { _ in }
        )
    }

    /// What's in Corral's Saved folder.
    func saved(_ store: WorktreeStore) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: SavedCopies(beside: store).folder.path)) ?? []
    }

    func head(_ admin: String) -> String? { WorktreeCatalog.read(admin + "/HEAD") }
    func gitFile(_ item: IdleWorktree) -> String? { try? String(contentsOfFile: item.worktree.path + "/" + Sandbox.dotGit, encoding: .utf8) }
    func lock(_ admin: String) -> String? { WorktreeCatalog.read(admin + "/locked") }

    /// In the Trash, its entry is locked, renamed to a name git never reuses with the folder
    /// pointing at it, and off its branch so the branch can be checked out elsewhere.
    @Test func parksItsEntryWhileItsInTheTrash() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        #expect(!FileManager.default.fileExists(atPath: item.worktree.path))
        #expect(!WorktreeCatalog.isDirectory(item.worktree.adminDir))
        #expect(trashed.adminDir.hasPrefix(item.worktree.adminDir + ".corral-"))
        #expect(WorktreeCatalog.adminDir(ofGitFile: trashed.trashedPath + "/" + Sandbox.dotGit) == trashed.adminDir)
        #expect(head(trashed.adminDir) == Self.commit)
        #expect(lock(trashed.adminDir) == WorktreeTrash.lockReason)
        #expect(store.trashed.first?.parked == true)
        #expect(store.trashed.first?.branch == "noah/iframe-block")
    }

    /// Back where it was, on its branch, its entry under its old name and its .git file as it was.
    @Test func undoPutsItBackWhereItWas() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let before = gitFile(item)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        let back = WorktreeTrash.putBack([trashed.id], store: store, entries: Self.entries(), dotGit: Sandbox.dotGit)
        #expect(back.restored.map(\.id) == [trashed.id])
        #expect(FileManager.default.fileExists(atPath: item.worktree.path + "/src/index.ts"))
        #expect(!WorktreeCatalog.isDirectory(trashed.adminDir))
        #expect(head(item.worktree.adminDir) == "ref: refs/heads/noah/iframe-block")
        #expect(lock(item.worktree.adminDir) == nil)
        #expect(gitFile(item) == before)
        #expect(store.trashed.isEmpty)
    }

    /// Finder's Put Back works too, and so does putting back a Finder duplicate of it: the
    /// next look gives the worktree its entry back.
    @Test func putBackInFinderIsNoticed() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try FileManager.default.copyItem(atPath: trashed.trashedPath, toPath: item.worktree.path)
        #expect(WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit).map(\.worktree.id) == [trashed.id])
        #expect(head(item.worktree.adminDir) == "ref: refs/heads/noah/iframe-block")
        #expect(lock(item.worktree.adminDir) == nil)
        #expect(store.trashed.isEmpty)
    }

    /// Emptying the Trash takes the entry with it, and only that one.
    @Test func emptyingTheTrashRemovesItsEntry() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try FileManager.default.removeItem(atPath: trashed.trashedPath)
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit)
        #expect(!WorktreeCatalog.isDirectory(trashed.adminDir))
        #expect(WorktreeCatalog.isDirectory(Paths.parent(item.worktree.adminDir) + "/other"))
        #expect(store.trashed.isEmpty)
    }

    /// Gone, but a copy committed through its entry: the entry stays, saying why.
    @Test func anEntryWithUnsavedCommitsStays() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try FileManager.default.removeItem(atPath: trashed.trashedPath)
        WorktreeTrash.settle(store: store, entries: Self.entries(unsaved: 1), dotGit: Sandbox.dotGit)
        #expect(WorktreeCatalog.isDirectory(trashed.adminDir))
        #expect(lock(trashed.adminDir) == WorktreeTrash.keptReason)
        #expect(store.trashed.isEmpty)
    }

    /// Dragged out of the Trash somewhere else: it's a worktree there now.
    @Test func aWorktreeDraggedOutOfTheTrashIsAdopted() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        let desktop = sandbox.root + "/Desktop/iframe-block"
        _ = try sandbox.directory("Desktop")
        try FileManager.default.moveItem(atPath: trashed.trashedPath, toPath: desktop)
        // Found by its file ID, so by its real path (/private/tmp rather than /tmp).
        let adopted = WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit).map(\.worktree.path)
        #expect(adopted.count == 1 && WorktreeCatalog.same(adopted[0], desktop))
        let pointer = try #require(WorktreeCatalog.read(item.worktree.adminDir + "/gitdir"))
        #expect(WorktreeCatalog.same(Paths.parent(pointer), desktop) && pointer.hasSuffix("/" + Sandbox.dotGit))
        #expect(lock(item.worktree.adminDir) == nil)
        #expect(store.trashed.isEmpty)
    }

    /// Renamed inside the Trash, Undo still finds it.
    @Test func undoFindsItRenamedInTheTrash() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try FileManager.default.moveItem(atPath: trashed.trashedPath, toPath: trashed.trashedPath + " copy")
        #expect(WorktreeTrash.putBack([trashed.id], store: store, entries: Self.entries(), dotGit: Sandbox.dotGit).restored.count == 1)
        #expect(FileManager.default.fileExists(atPath: item.worktree.path + "/src/index.ts"))
    }

    /// When Corral can't tell where it is (the file system won't say, or its disk was
    /// reattached as another), nothing is removed.
    @Test func notKnowingIsNotGone() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox, bin: "locked/Trash/.Trash").trashed)
        chmod(sandbox.root + "/locked", 0)
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit)
        chmod(sandbox.root + "/locked", 0o755)
        #expect(WorktreeCatalog.isDirectory(trashed.adminDir))
        #expect(store.trashed.count == 1)

        var other = try #require(store.trashed.first)
        other.identity?.volume = "00000000-0000-0000-0000-000000000000"
        other.trashedPath = sandbox.root + "/.Trashes/501/iframe-block"
        store.updateTrashed([other])
        try FileManager.default.removeItem(atPath: trashed.trashedPath)
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit)
        #expect(WorktreeCatalog.isDirectory(trashed.adminDir))
        #expect(store.trashed.count == 1)
    }

    /// Undo never moves anything onto a folder that took its place.
    @Test func leavesSomethingElseAtThePathAlone() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try sandbox.file("meadow/.claude/worktrees/iframe-block/new.txt", "someone else's")
        let back = WorktreeTrash.putBack([trashed.id], store: store, entries: Self.entries(), dotGit: Sandbox.dotGit)
        #expect(back.restored.isEmpty)
        #expect(back.failed.first?.reason.hasPrefix("Something else is at") == true)
        #expect(FileManager.default.fileExists(atPath: trashed.trashedPath + "/src/index.ts"))
        #expect(store.trashed.count == 1)
    }

    /// What git, the process list and the snapshot say right before moving decides. So does
    /// whether everything in it can be copied.
    @Test func checksAgainRightBeforeMoving() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let unreadable = trash(item, store, sandbox, entries: Self.entries(changes: ["src/index.ts"], unreadable: true))
        #expect(unreadable.kept?.reason == WorktreeTrash.unreadableReason)
        let shell = ProcessRecord(pid: 10, ppid: 1, path: "/bin/zsh", cwd: item.worktree.path)
        #expect(trash(item, store, sandbox, processes: [shell]).kept?.reason == Hold.inUse("zsh").reason)
        let started = trash(item, store, sandbox, running: [item.worktree.path: "astro dev :4461"])
        #expect(started.kept?.reason == Hold.inUse("astro dev :4461").reason)
        #expect(FileManager.default.fileExists(atPath: item.worktree.path))
        #expect(WorktreeCatalog.isDirectory(item.worktree.adminDir))
        #expect(store.trashed.isEmpty)
        #expect(saved(store).isEmpty)
    }

    /// The review says what would keep it, from its entry as it is now, and another worktree at
    /// its path since then has to be looked at first.
    @Test func theReviewSaysWhatKeepsIt() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let entries = Self.entries(changes: ["src/index.ts"])
        let checked = WorktreeTrash.check(item, dotGit: Sandbox.dotGit, entries: entries)
        #expect(checked.problem == nil)
        #expect(checked.plan.files.map(\.path) == ["src/index.ts"])
        #expect(checked.item.holds == [.changes(1)])
        #expect(checked.item.git?.changes == 1)

        try "mine".write(toFile: item.worktree.adminDir + "/locked", atomically: false, encoding: .utf8)
        #expect(WorktreeTrash.check(item, dotGit: Sandbox.dotGit, entries: entries).problem == Hold.locked.reason)
        try FileManager.default.removeItem(atPath: item.worktree.adminDir + "/locked")
        try "x".write(toFile: item.worktree.adminDir + "/MERGE_HEAD", atomically: false, encoding: .utf8)
        #expect(WorktreeTrash.check(item, dotGit: Sandbox.dotGit, entries: entries).problem == Hold.busy("merge").reason)
        try FileManager.default.removeItem(atPath: item.worktree.adminDir + "/MERGE_HEAD")

        // The same path and entry, but a folder made since.
        try FileManager.default.moveItem(atPath: item.worktree.path, toPath: item.worktree.path + "-old")
        try FileManager.default.copyItem(atPath: item.worktree.path + "-old", toPath: item.worktree.path)
        let outcome = WorktreeTrash.clean(
            checked, store: store, copies: SavedCopies(beside: store), dotGit: Sandbox.dotGit, entries: entries,
            trash: { .success($0) }, after: { _ in }
        )
        #expect(outcome.kept?.reason.hasPrefix("Another worktree is there now") == true)
        #expect(saved(store).isEmpty)
    }

    /// Measured before another checkout appeared inside it: the look right before moving finds it.
    @Test func findsACheckoutThatAppearedInside() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        try sandbox.file("meadow/.claude/worktrees/iframe-block/node_modules/inner/\(Sandbox.dotGit)/HEAD", "ref: refs/heads/main\n")
        let result = trash(item, store, sandbox)
        #expect(result.trashed == nil)
        #expect(result.kept?.reason == Hold.nested(item.worktree.path + "/node_modules/inner").reason)
        #expect(FileManager.default.fileExists(atPath: item.worktree.path))
    }

    /// Uncommitted changes don't keep it: there's a copy of them, and the record and the log
    /// say where and how many. With nothing to save there's still a copy, to restore it from.
    @Test func changesAreSavedThenItMoves() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox, entries: Self.entries(changes: ["src/index.ts"])).trashed)
        let name = try #require(trashed.saved)
        #expect(saved(store) == [name])
        #expect(trashed.savedChanges == 1 && trashed.savedIgnored == 0 && trashed.unfinished == nil)
        #expect(store.trashed.first?.saved == name)
        #expect(try String(contentsOfFile: SavedCopies(beside: store).folder.path + "/\(name)/files/src/index.ts", encoding: .utf8) == "export {}")
        let entry = ActivityEntry(.trashed, trashed, source: .panel)
        #expect(entry.savedSummary == "saved 1 changed file")
        #expect(entry.saved?.copy == name)
        #expect(ActivityEntry(.restored, trashed, source: .panel).saved == nil)
        let copy = try #require(SavedCopies(beside: store).list(trashed: store.trashed).first)
        #expect(copy.id == trashed.id && copy.isInTrash && copy.folder == name)

        let other = try Sandbox()
        let (clean, cleanStore) = try setUp(other)
        let moved = try #require(trash(clean, cleanStore, other).trashed)
        #expect(saved(cleanStore) == [moved.saved])
        #expect(ActivityEntry(.trashed, moved, source: .panel).savedSummary == nil)
    }

    /// Where macOS won't let Corral look in the Trash, the last look is right before the move.
    @Test func looksBeforeTheMoveWhenTheTrashIsClosed() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let entries = Self.entries(changes: ["src/index.ts", "late.txt"])
        let folder = sandbox.root + "/.Trash"
        func clean(late: Bool, readsTrash: Bool) throws -> WorktreeTrash.Outcome {
            WorktreeTrash.clean(
                WorktreeTrash.Checked(item: item), store: store, copies: SavedCopies(beside: store), dotGit: Sandbox.dotGit, entries: entries,
                readsTrash: readsTrash,
                trash: { url in
                    Result {
                        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                        try FileManager.default.moveItem(atPath: url.path, toPath: folder + "/iframe-block")
                        chmod(folder + "/iframe-block", 0o300)
                        return URL(fileURLWithPath: folder + "/iframe-block")
                    }
                },
                after: { step in
                    if late, step == .renamed { try? "late".write(toFile: item.worktree.path + "/late.txt", atomically: false, encoding: .utf8) }
                }
            )
        }
        // It turned out to be closed only once the worktree was in it: back it goes.
        let outcome = try clean(late: false, readsTrash: true)
        chmod(item.worktree.path, 0o755)
        #expect(outcome.kept?.reason == WorktreeTrash.writtenReason)
        #expect(saved(store).isEmpty && store.trashed.isEmpty)
        #expect(lock(item.worktree.adminDir) == nil)

        let trashed = try #require(try clean(late: true, readsTrash: false).trashed)
        chmod(trashed.trashedPath, 0o755)
        #expect(trashed.unfinished == nil && trashed.savedChanges == 2)
        #expect(FileManager.default.fileExists(atPath: SavedCopies(beside: store).folder.path + "/\(trashed.saved ?? "")/files/late.txt"))
    }

    /// A folder made again above it is all Undo needs when the one it was in is gone.
    @Test func undoMakesItsFolderAgain() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try FileManager.default.removeItem(atPath: sandbox.root + "/meadow/.claude")
        #expect(WorktreeTrash.putBack([trashed.id], store: store, entries: Self.entries(), dotGit: Sandbox.dotGit).restored.count == 1)
        #expect(FileManager.default.fileExists(atPath: item.worktree.path + "/src/index.ts"))
        #expect(saved(store).isEmpty)
    }

    /// Back without its git entry it's only a folder of files, so its copy stays. So does the
    /// copy of a worktree that came back with something missing.
    @Test func theCopyStaysWhenItIsntBackWhole() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let entries = Self.entries(changes: ["src/index.ts"])
        let trashed = try #require(trash(item, store, sandbox, entries: entries).trashed)
        try FileManager.default.removeItem(atPath: trashed.adminDir)
        #expect(WorktreeTrash.putBack([trashed.id], store: store, entries: entries, dotGit: Sandbox.dotGit).unlinked.count == 1)
        #expect(saved(store) == [trashed.saved])

        let other = try Sandbox()
        let (again, againStore) = try setUp(other)
        let half = try #require(trash(again, againStore, other, entries: entries).trashed)
        try FileManager.default.removeItem(atPath: half.trashedPath + "/src/index.ts")
        try FileManager.default.moveItem(atPath: half.trashedPath, toPath: again.worktree.path)
        #expect(WorktreeTrash.settle(store: againStore, entries: entries, dotGit: Sandbox.dotGit).count == 1)
        #expect(saved(againStore) == [half.saved])
        #expect(againStore.trashed.isEmpty)
    }

    /// Copies left half made, or half deleted, go after an hour. One whose move is written down
    /// is that move's business.
    @Test func leftoversAreSweptUp() throws {
        let sandbox = try Sandbox()
        let (_, store) = try setUp(sandbox)
        let copies = SavedCopies(beside: store)
        try sandbox.file("Corral/Saved/20261221-120000-a-11111111.partial/files/x", "x")
        try sandbox.file("Corral/Saved/20261221-120000-b-22222222/files/x", "x")
        copies.sweep(trashed: [])
        #expect(saved(store).count == 2)
        let later = Date().addingTimeInterval(3700)
        copies.sweep(trashed: [TrashedWorktree(
            name: "a", repoName: "meadow", path: "/a", trashedPath: "", adminDir: "/a", repoPath: "/", branch: nil, freeable: 0, trashedAt: Date(),
            saved: "20261221-120000-a-11111111"
        )], now: later)
        #expect(saved(store).count == 2)
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit, now: later)
        #expect(saved(store) == ["20261221-120000-b-22222222"])
    }

    /// Its .git file points at another entry by now.
    @Test func leavesAWorktreeThatMovedAlone() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        try sandbox.file("meadow/.claude/worktrees/iframe-block/\(Sandbox.dotGit)", "gitdir: /elsewhere/.git/worktrees/x\n")
        let result = trash(item, store, sandbox)
        #expect(result.trashed == nil)
        #expect(result.kept != nil)
        #expect(FileManager.default.fileExists(atPath: item.worktree.path))
    }

    /// Another worktree at the old path by the time the Trash is emptied doesn't keep this
    /// worktree's entry around.
    @Test func anotherWorktreeAtThePathDoesntKeepTheEntry() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try sandbox.file("meadow/.claude/worktrees/iframe-block/\(Sandbox.dotGit)", "gitdir: \(item.worktree.adminDir)\n")
        try FileManager.default.removeItem(atPath: trashed.trashedPath)
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit)
        #expect(!WorktreeCatalog.isDirectory(trashed.adminDir))
        #expect(store.trashed.isEmpty)
    }

    /// Gone, but a copy staged changes through its entry: the entry stays, saying why.
    @Test func stagedChangesKeepTheEntry() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try FileManager.default.removeItem(atPath: trashed.trashedPath)
        WorktreeTrash.settle(store: store, entries: Self.entries(staged: true), dotGit: Sandbox.dotGit)
        #expect(lock(trashed.adminDir) == WorktreeTrash.keptReason)
        #expect(store.trashed.isEmpty)
    }

    /// Recovering a cut-short move only touches an entry Corral locked: one git made afresh at
    /// the same name (git worktree add -f -f) is someone else's.
    @Test func recoveryLeavesSomeoneElsesEntryAlone() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let file = item.worktree.path + "/" + Sandbox.dotGit
        let parked = item.worktree.adminDir + ".corral-0dead"
        let record = TrashedWorktree(
            name: item.worktree.name, repoName: "meadow", path: item.worktree.path, trashedPath: "", adminDir: parked,
            originalAdmin: item.worktree.adminDir, gitFile: try String(contentsOfFile: file, encoding: .utf8), repoPath: item.worktree.repoPath,
            branch: "noah/iframe-block", commit: Self.commit, identity: FolderIdentity(item.worktree.path), freeable: 0, trashedAt: Date()
        )
        #expect(store.addTrashed(record))
        #expect(WorktreeTrash.point(file, at: parked))
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit)
        #expect(WorktreeCatalog.adminDir(ofGitFile: file) == parked)
    }

    /// When git can't say whether an entry holds unsaved work, it's asked again next time,
    /// rather than labelled as holding some.
    @Test func gitNotAnsweringMeansAskAgain() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try FileManager.default.removeItem(atPath: trashed.trashedPath)
        let now = Date()
        WorktreeTrash.settle(store: store, entries: Self.entries(unsaved: nil), dotGit: Sandbox.dotGit, now: now)
        #expect(lock(trashed.adminDir) == WorktreeTrash.lockReason)
        #expect(store.trashed.count == 1)
        // Not asked again for a quarter hour; then the answer counts.
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit, now: now.addingTimeInterval(60))
        #expect(WorktreeCatalog.isDirectory(trashed.adminDir))
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit, now: now.addingTimeInterval(16 * 60))
        #expect(!WorktreeCatalog.isDirectory(trashed.adminDir))
        #expect(store.trashed.isEmpty)
    }

    /// If git can't say which branch it's on, it stays where it is.
    @Test func anUnknownBranchStays() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let result = trash(item, store, sandbox, entries: Self.entries(knowsBranch: false))
        #expect(result.kept?.reason.hasPrefix("Git couldn't say which branch") == true)
        #expect(FileManager.default.fileExists(atPath: item.worktree.path))
        #expect(store.trashed.isEmpty)
    }

    /// A move cut short after the .git file pointed at the entry's new name, but before the
    /// entry took it: the next look puts both back.
    @Test func aMoveCutShortIsPutRight() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let file = item.worktree.path + "/" + Sandbox.dotGit
        let before = try String(contentsOfFile: file, encoding: .utf8)
        let parked = item.worktree.adminDir + ".corral-0dead"
        let record = TrashedWorktree(
            name: item.worktree.name, repoName: "meadow", path: item.worktree.path, trashedPath: "", adminDir: parked,
            originalAdmin: item.worktree.adminDir, gitFile: before, repoPath: item.worktree.repoPath, branch: "noah/iframe-block",
            commit: Self.commit, identity: FolderIdentity(item.worktree.path), freeable: 0, trashedAt: Date()
        )
        #expect(store.addTrashed(record))
        #expect(WorktreeTrash.lock(item.worktree.adminDir, WorktreeTrash.lockReason))
        #expect(WorktreeTrash.point(file, at: parked))
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit)
        #expect(gitFile(item) == before)
        #expect(lock(item.worktree.adminDir) == nil)
        #expect(store.trashed.isEmpty)
    }

    /// `git worktree repair` run on the copy in the Trash points the entry there; put back,
    /// it's this folder's entry again, and unlocked.
    @Test func aRepairedEntryIsLetGoWhenItComesBack() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox)
        let trashed = try #require(trash(item, store, sandbox).trashed)
        try sandbox.file(String(trashed.adminDir.dropFirst(sandbox.root.count + 1)) + "/gitdir", trashed.trashedPath + "/\(Sandbox.dotGit)\n")
        try FileManager.default.moveItem(atPath: trashed.trashedPath, toPath: item.worktree.path)
        WorktreeTrash.settle(store: store, entries: Self.entries(), dotGit: Sandbox.dotGit)
        #expect(lock(item.worktree.adminDir) == nil)
        #expect(WorktreeTrash.pointsAt(item.worktree.adminDir, item.worktree.path))
        #expect(store.trashed.isEmpty)
    }

    /// Without a record of where it went, Undo couldn't find it, so it doesn't go, and its
    /// entry is left exactly as it was.
    @Test func whatCantBeWrittenDownStays() throws {
        let sandbox = try Sandbox()
        let (item, store) = try setUp(sandbox, store: "Locked")
        _ = store.measured
        // The copy can be made, and the move can't be written down.
        _ = try sandbox.directory("Locked/Saved")
        chmod(sandbox.root + "/Locked", 0o555)
        defer { chmod(sandbox.root + "/Locked", 0o755) }
        let result = trash(item, store, sandbox)
        #expect(result.trashed == nil)
        #expect(result.kept?.reason.hasPrefix("Corral couldn't write down") == true)
        #expect(saved(store).isEmpty)
        #expect(FileManager.default.fileExists(atPath: item.worktree.path + "/src/index.ts"))
        #expect(WorktreeCatalog.adminDir(ofGitFile: item.worktree.path + "/" + Sandbox.dotGit) == item.worktree.adminDir)
        #expect(lock(item.worktree.adminDir) == nil)
    }
}
