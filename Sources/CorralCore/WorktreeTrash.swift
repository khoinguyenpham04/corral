import Darwin
import Foundation

/// A folder as the file system knows it, to recognise it wherever it's moved on its disk:
/// the disk's UUID (its BSD number changes when it's reattached), the folder's file ID, and
/// when it was made, which tells it from a later folder given the same ID.
public struct FolderIdentity: Codable, Sendable, Hashable {
    var volume: String
    var inode: UInt64
    var bornSeconds: Int
    var bornNanoseconds: Int

    init?(_ path: String) {
        var status = stat()
        guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR, let volume = Self.volume(of: path) else { return nil }
        self.volume = volume
        inode = status.st_ino
        bornSeconds = status.st_birthtimespec.tv_sec
        bornNanoseconds = status.st_birthtimespec.tv_nsec
    }

    /// The UUID of the disk `path` is on.
    static func volume(of path: String) -> String? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
    }
}

/// A worktree Corral moved to the Trash.
public struct TrashedWorktree: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var repoName: String
    /// Where it was, and where Undo puts it back.
    public var path: String
    /// Where it is in the Trash; empty while the move is under way.
    public var trashedPath: String
    /// Its git entry, renamed so git never gives the name to another worktree.
    public var adminDir: String
    /// The entry's name before, and the worktree's `.git` file as it was, both put back with it.
    public var originalAdmin: String?
    public var gitFile: String?
    public var repoPath: String
    /// The branch it was on, read from git when it moved.
    public var branch: String?
    /// The commit HEAD was on, where its entry waits while it's in the Trash.
    public var commit: String?
    public var identity: FolderIdentity?
    public var freeable: UInt64
    public var trashedAt: Date
    /// Its entry's HEAD is off the branch, so the branch can be checked out elsewhere.
    public var parked: Bool?
    /// Git couldn't say whether its entry holds unsaved work, or a last look at it in the Trash
    /// didn't work: tried again from then.
    public var retryAt: Date?
    /// The folder its SavedCopy is in, under Corral's Saved folder.
    public var saved: String?
    /// How many changed files, and files git ignores, that copy has.
    public var savedChanges: Int?
    public var savedIgnored: Int?
    /// On its way: nothing has looked yet for files written after its copy was made. Still set
    /// when Corral stopped part way, and then the next settle looks.
    public var unfinished: Bool?

    public init(
        id: UUID = UUID(), name: String, repoName: String, path: String, trashedPath: String, adminDir: String,
        originalAdmin: String? = nil, gitFile: String? = nil, repoPath: String, branch: String?, commit: String? = nil,
        identity: FolderIdentity? = nil, freeable: UInt64, trashedAt: Date, parked: Bool? = nil, saved: String? = nil,
        savedChanges: Int? = nil, savedIgnored: Int? = nil, unfinished: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.repoName = repoName
        self.path = path
        self.trashedPath = trashedPath
        self.adminDir = adminDir
        self.originalAdmin = originalAdmin
        self.gitFile = gitFile
        self.repoPath = repoPath
        self.branch = branch
        self.commit = commit
        self.identity = identity
        self.freeable = freeable
        self.trashedAt = trashedAt
        self.parked = parked
        self.saved = saved
        self.savedChanges = savedChanges
        self.savedIgnored = savedIgnored
        self.unfinished = unfinished
    }
}

/// Moves worktrees to the Trash, and back.
///
/// First it saves a copy of what git wouldn't give back: changed and new files, what's staged,
/// and the ignored files no tool makes again (see `SavedCopies`). The copy lives in Corral's own
/// folder, so it outlasts the Trash, and nothing is written into the repository for it.
///
/// Git keeps an entry for each worktree (.git/worktrees/<id>) with its HEAD, its log, its
/// index and any refs of its own, and the worktree's `.git` file names it. Right before a
/// worktree moves, Corral locks its entry, so neither `git worktree prune` nor `git gc` removes
/// it, and renames it to a name git never gives a worktree, pointing the folder's `.git` at the
/// new name. The old name is free for git to reuse, and no copy of the folder, wherever it ends
/// up, can ever attach to another worktree's entry. Once the folder is in the Trash, Corral looks
/// through it once more, for anything written while it was on its way, and the entry's HEAD moves
/// off the branch so the branch can be checked out elsewhere.
///
/// Put back, by Undo or Finder, the entry is unlocked and back on its branch if it can be, and
/// the copy goes, since everything in it is back. Dragged out of the Trash somewhere else, it's a
/// worktree there. Only when the folder is gone for good, the Trash emptied, does the entry go
/// too, and not even then if it has commits no branch has or staged changes the copy hasn't. The
/// copy stays, and `SavedCopies.restore` makes the worktree again from it.
///
/// Each step leaves something the next `settle` can finish or undo, so a crash anywhere loses
/// nothing: the move is written down before anything changes, and written off last.
public enum WorktreeTrash {
    /// Moves, put-backs, settles and restores one at a time; recursive, since a move ends with a settle.
    private static let serial = NSRecursiveLock()
    /// How many times over this process holds `serial`.
    nonisolated(unsafe) private static var depth = 0

    static let lockReason = "In the Trash, moved there by Corral. Put it back and Corral unlocks it; empty the Trash and Corral removes this entry."
    static let keptReason = "Kept by Corral: it holds work found nowhere else, commits no branch has or changes staged in it. Save that work, then remove this entry with git worktree remove --force --force."
    static let unreadableReason = "Corral couldn’t work out everything in it that needs a copy, so it stayed."
    static let saveFailedReason = "Corral couldn’t save a copy of what’s in it, so it stayed."
    static let changedReason = "There’s new work in it since you looked, so it stayed. Review it again."
    static let writtenReason = "Something changed in it while it was moving and Corral couldn’t save that, so it’s back where it was."

    /// Whether an entry's lock is one of Corral's.
    static func isCorrals(_ reason: String) -> Bool {
        reason == keptReason || reason.hasPrefix("In the Trash, moved there by Corral")
    }

    static func releasedReason(_ branch: String?) -> String {
        let back = branch.map { "git worktree unlock on it and git switch \($0) in it" } ?? "git worktree unlock on it"
        return "In the Trash, moved there by Corral, which has since been uninstalled. Put it back and run \(back); or remove it with git worktree remove --force --force."
    }

    public struct Result: Sendable {
        public var trashed: [TrashedWorktree] = []
        /// Worktrees that stayed where they were, and why.
        public var kept: [Kept] = []

        public init(trashed: [TrashedWorktree] = [], kept: [Kept] = []) {
            self.trashed = trashed
            self.kept = kept
        }
    }

    public struct Kept: Sendable {
        public var worktree: IdleWorktree
        public var reason: String

        public init(worktree: IdleWorktree, reason: String) {
            self.worktree = worktree
            self.reason = reason
        }
    }

    /// What a careful look at a worktree found, for the review before a clean-up.
    public struct Checked: Sendable, Identifiable {
        /// As it is now: what git says and what holds it are up to date.
        public var item: IdleWorktree
        /// What cleaning it up will keep a copy of.
        public var plan: SavePlan
        /// Why it would stay where it is, or nil when it can go.
        public var problem: String?
        /// Other checkouts inside it, once every folder in it has been looked through.
        var nested: [String]?
        /// The folder this is about, whatever is at its path later, and the commit it was on.
        var identity: FolderIdentity?
        var commit: String?

        public var id: String { item.id }

        public init(item: IdleWorktree, plan: SavePlan = SavePlan(), problem: String? = nil) {
            self.item = item
            self.plan = plan
            self.problem = problem
        }
    }

    /// What became of one worktree.
    public enum Outcome: Sendable {
        case trashed(TrashedWorktree)
        case kept(Kept)
    }

    /// Looks at a worktree carefully before a clean-up: that it's still the same worktree, what
    /// git says now, what would be saved, and every folder in it for other checkouts. Changes
    /// nothing, so it runs while the person reads the review.
    public static func check(_ item: IdleWorktree) -> Checked {
        check(item, dotGit: ".git", entries: .git)
    }

    static func check(_ item: IdleWorktree, dotGit: String, entries: Entries) -> Checked {
        let look = look(at: item, dotGit: dotGit, entries: entries)
        var checked = Checked(item: look.item, plan: look.contents?.plan ?? SavePlan(), problem: look.problem)
        checked.nested = look.nested
        checked.identity = look.identity
        checked.commit = look.commit
        return checked
    }

    /// Everything there is to know about a worktree right before it moves.
    private struct Look {
        var item: IdleWorktree
        var identity: FolderIdentity?
        var nested: [String]?
        var commit: String?
        var contents: WorktreeContents?
        var problem: String?
    }

    /// `known` is what an earlier look found, to be sure it's still the same folder; with
    /// `isUnchanged`, its search for other checkouts still counts.
    private static func look(
        at item: IdleWorktree, known: Checked? = nil, isUnchanged: Bool = false, processes: [ProcessRecord] = [], running: [String: String] = [:],
        hibernated: [HibernationRecord] = [], dotGit: String, entries: Entries
    ) -> Look {
        var look = Look(item: item)
        var worktree = item.worktree
        let admin = worktree.adminDir
        // Still the worktree it was: its .git file and its entry name each other.
        guard Found.at(worktree.path) == .folder, pointsAt(admin, worktree.path),
              WorktreeCatalog.adminDir(ofGitFile: worktree.path + "/" + dotGit).map({ WorktreeCatalog.same($0, admin) }) == true
        else {
            look.problem = "It’s no longer a worktree of \(worktree.repoName) there."
            return look
        }
        look.identity = FolderIdentity(worktree.path)
        guard let identity = look.identity else {
            look.problem = Hold.untrackable.reason
            return look
        }
        if let before = known?.identity, before != identity {
            look.problem = "Another worktree is there now, so Corral has to look at it again first."
            return look
        }
        // The commit before the files: whatever is committed after this shows when it's looked at again.
        look.commit = entries.head(admin)
        let state = entries.state(admin)
        nonisolated(unsafe) var (nested, git, contents) = (isUnchanged ? known?.nested : nil, nil as GitState?, nil as WorktreeContents?)
        DispatchQueue.concurrentPerform(iterations: 3) { [worktree] index in
            switch index {
            case 0: nested = nested ?? DiskScanner.measure(worktree.path, dotGit: dotGit, gitDirs: worktree.gitDirs, sizes: false)?.nested
            case 1: git = entries.work(worktree)
            default: contents = entries.contents(worktree)
            }
        }
        (look.nested, look.contents) = (nested, contents)
        guard let nested else {
            look.problem = "Corral couldn’t look in every folder inside it, so it can’t tell what else would go with it."
            return look
        }

        worktree.locked = access(admin + "/locked", F_OK) == 0
        worktree.hasSubmodules = WorktreeCatalog.isDirectory(admin + "/modules")
        worktree.operation = WorktreeCatalog.operation(inAdmin: admin)
        switch state {
        case let .branch(name): (worktree.branch, worktree.detached) = (name, false)
        case .detached: (worktree.branch, worktree.detached) = (nil, true)
        case .unknown: break
        }
        var usage = item.usage ?? DiskUsage()
        usage.nested = nested
        usage.keepsIDs = DiskUsage.keepsIDs(worktree.path)
        if item.usage != nil { look.item.usage = usage }
        // Every folder in it could be read just now, whatever it was when it was measured.
        usage.incomplete = nil
        look.item.worktree = worktree
        look.item.git = git
        // What was known about its commits is about the commit it was on.
        if let git, git.head != item.git?.head { look.item.landing = nil }
        look.item.holds = IdleWorktrees.holds(worktree, usage: usage, git: git, processes: processes, hibernated: hibernated, running: running)
        // Uncommitted changes get a copy; anything else keeps it.
        if let hold = look.item.holds.first(where: { !$0.isSaveable }) {
            look.problem = hold.reason
        } else if look.contents == nil {
            look.problem = unreadableReason
        } else if look.commit == nil {
            look.problem = "Corral couldn’t tell which commit it’s on, so it can’t promise to bring it back."
        } else if state == .unknown {
            look.problem = "Git couldn’t say which branch it’s on, so it stayed."
        }
        return look
    }

    /// Cleans up one worktree: asks git again, saves a copy of what's in it, moves it to the
    /// Trash, then looks once more for anything written meanwhile and saves that too. One that
    /// has work in it `checked` doesn't know of stays.
    /// `processes` and `running` are what's running right now. `changed` says whether files in it
    /// changed since `check`, or that nobody was watching.
    public static func clean(
        _ checked: Checked, processes: [ProcessRecord], running: [String: String], hibernated: [HibernationRecord], changed: Bool,
        store: WorktreeStore, copies: SavedCopies = .shared
    ) -> Outcome {
        clean(
            checked, processes: processes, running: running, hibernated: hibernated, changed: changed, store: store, copies: copies,
            dotGit: ".git", entries: .git, readsTrash: canReadTrash(of: checked.item.worktree.path),
            trash: { url in Swift.Result { try finderTrash(url) } }, after: { _ in }
        )
    }

    /// The steps of a clean-up, each named for what's just been done. A crash after any of them
    /// leaves something `settle` puts right.
    enum Step: CaseIterable, Sendable {
        /// The copy is made, under its `.partial` name. Nothing else has changed.
        case copied
        /// The move is written down.
        case recorded
        /// The copy has its final name.
        case named
        /// The entry is locked, then the folder points at the entry's new name, then it has it.
        case locked, pointed, renamed
        /// The folder is in the Trash, then where in the Trash is written down.
        case trashed, found
        /// What was written meanwhile is in the copy too.
        case looked
    }

    /// `readsTrash` says whether Corral can look inside the Trash. `after` is called after each
    /// step; tests throw from it to stop right there, as a crash would.
    static func clean(
        _ checked: Checked, processes: [ProcessRecord] = [], running: [String: String] = [:], hibernated: [HibernationRecord] = [], changed: Bool = true,
        store: WorktreeStore, copies: SavedCopies, dotGit: String, entries: Entries, readsTrash: Bool = true,
        trash: (URL) -> Swift.Result<URL, any Error>, after: (Step) throws -> Void
    ) rethrows -> Outcome {
        try locked(store) {
            // What a crash left half done is put right first: it may be this very worktree.
            if store.trashed.contains(where: { $0.unfinished == true }) { settle(store: store, entries: entries, dotGit: dotGit) }
            let look = look(
                at: checked.item, known: checked, isUnchanged: !changed, processes: IdleWorktrees.foreign(processes), running: running,
                hibernated: hibernated, dotGit: dotGit, entries: entries
            )
            let item = look.item
            let worktree = item.worktree
            let admin = worktree.adminDir
            let gitFile = worktree.path + "/" + dotGit
            func keep(_ reason: String) -> Outcome { .kept(Kept(worktree: item, reason: reason)) }
            guard look.problem == nil, let contents = look.contents, let commit = look.commit, let identity = look.identity,
                  let pointer = try? String(contentsOfFile: gitFile, encoding: .utf8)
            else { return keep(look.problem ?? "Corral couldn’t check it.") }
            // Nobody has agreed to what came after the review.
            if let before = checked.commit, before != commit || !checked.plan.covers(contents.plan) { return keep(changedReason) }

            // The copy first, before anything else changes, so nothing in it is lost whatever
            // happens next.
            let id = UUID()
            guard let copy = copies.save(worktree, id: id, branch: worktree.branch, commit: commit, contents: contents) else {
                return keep(saveFailedReason)
            }
            try after(.copied)

            let parked = admin + ".corral-" + String(UInt32.random(in: .min ... .max), radix: 16)
            var record = TrashedWorktree(
                id: id, name: worktree.name, repoName: worktree.repoName, path: worktree.path, trashedPath: "", adminDir: parked,
                originalAdmin: admin, gitFile: pointer, repoPath: worktree.repoPath, branch: worktree.branch, commit: commit,
                identity: identity, freeable: item.usage?.freeable ?? 0, trashedAt: Date(), saved: copy.folder,
                savedChanges: copy.plan.changes, savedIgnored: copy.plan.ignored, unfinished: true
            )
            // Written down before the worktree changes, so a crash part way leaves something to finish from.
            guard store.addTrashed(record) else {
                copies.discard(copy.folder)
                return keep("Corral couldn’t write down the move, so it didn’t start it.")
            }
            try after(.recorded)

            // Back as it was, the copy gone, and written off last. If the old name was taken
            // meanwhile, the entry keeps the new one rather than pointing at someone else's. When
            // its .git file can't be written, on a full disk say, the entry stays where that
            // points, so git goes on working there, and the next settle tries again.
            func undo() {
                if !WorktreeCatalog.isDirectory(parked) || exclusiveRename(parked, admin) {
                    guard FileCopy.replace(gitFile, with: pointer) else {
                        _ = exclusiveRename(admin, parked)
                        return
                    }
                    unlock(admin)
                } else {
                    unlock(parked)
                }
                copies.discard(copy.folder)
                store.removeTrashed([id])
            }
            guard copies.finish(copy.folder) else {
                undo()
                return keep(saveFailedReason)
            }
            try after(.named)

            // Locked, then the .git file points at the new name, then the entry takes it: a crash
            // between leaves a pointer to a name nobody has, never to another worktree's entry.
            func setAside() throws -> Bool {
                guard lock(admin, lockReason) else { return false }
                try after(.locked)
                guard point(gitFile, at: parked) else { return false }
                try after(.pointed)
                guard exclusiveRename(admin, parked) else { return false }
                try after(.renamed)
                return true
            }
            guard try setAside() else {
                undo()
                return keep("Corral couldn’t set aside its git entry, so it stayed.")
            }

            // Without Full Disk Access macOS keeps Corral from looking in the Trash. Then the
            // last look is now, and only the move itself comes after it.
            if !readsTrash {
                guard case let .saved(copy) = lookAgain(record, at: worktree.path, copies: copies, entries: entries) else {
                    undo()
                    return keep(writtenReason)
                }
                (record.savedChanges, record.savedIgnored) = (copy.plan.changes, copy.plan.ignored)
            }
            switch trash(URL(fileURLWithPath: worktree.path)) {
            case let .success(url): record.trashedPath = url.path
            case let .failure(error):
                // It may have moved all the same.
                guard case let .trash(path) = place(of: record, dotGit: dotGit) else {
                    undo()
                    return keep("macOS couldn’t move it: \(error.localizedDescription)")
                }
                record.trashedPath = path
            }
            try after(.trashed)
            // If this can't be saved, the folder is still found by its identity.
            store.updateTrashed([record])
            try after(.found)

            switch lookAgain(record, at: record.trashedPath, copies: copies, entries: entries) {
            case let .saved(copy):
                (record.savedChanges, record.savedIgnored) = (copy.plan.changes, copy.plan.ignored)
                record.unfinished = nil
            case .closed where !readsTrash:
                record.unfinished = nil
            case .closed, .failed:
                // Back where it was, with everything in it. If even that fails, it's all in the
                // Trash, and the next settle looks again.
                if exclusiveRename(record.trashedPath, worktree.path) {
                    undo()
                    return keep(writtenReason)
                }
            }
            store.updateTrashed([record])
            try after(.looked)
            settle(store: store, entries: entries, dotGit: dotGit)
            return .trashed(store.trashed.first { $0.id == id } ?? record)
        }
    }

    private enum LookedAgain {
        /// The copy has everything now.
        case saved(SavedCopy)
        /// macOS won't let Corral look inside the Trash.
        case closed
        case failed
    }

    /// Looks through a worktree that has been saved once more, and saves what has changed.
    /// Anything committed in it since counts as failed: the copy is of another commit then.
    private static func lookAgain(_ record: TrashedWorktree, at path: String, copies: SavedCopies, entries: Entries) -> LookedAgain {
        let folder = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return errno == EPERM || errno == EACCES ? .closed : .failed }
        close(folder)
        let worktree = LinkedWorktree(
            path: path, adminDir: record.adminDir, repoPath: record.repoPath, repoName: record.repoName, name: record.name, branch: record.branch,
            detached: record.branch == nil
        )
        guard let name = record.saved, let contents = entries.contents(worktree) else { return .failed }
        // Off its branch is fine at the same commit: that's how it waits in the Trash.
        let isSameHead = switch entries.state(record.adminDir) {
        case let .branch(branch): branch == record.branch
        case .detached: true
        case .unknown: false
        }
        guard isSameHead, entries.head(record.adminDir) == record.commit, let copy = copies.update(name, with: contents, from: worktree) else { return .failed }
        return .saved(copy)
    }

    /// Whether macOS lets Corral look inside the Trash this path would go to. Only the home
    /// disk's Trash is off limits, and only without Full Disk Access.
    private static func canReadTrash(of path: String) -> Bool {
        let home = NSHomeDirectory()
        guard FolderIdentity.volume(of: path) == FolderIdentity.volume(of: home) else { return true }
        let folder = open(home + "/.Trash", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { return errno != EPERM && errno != EACCES }
        close(folder)
        return true
    }

    public struct PutBack: Sendable {
        public var restored: [TrashedWorktree] = []
        /// Back, but off its branch, with why.
        public var offBranch: [OffBranch] = []
        /// Back, but git no longer has an entry for it, so it's just a folder of files.
        public var unlinked: [TrashedWorktree] = []
        /// Back, without some of the files its copy has: the Trash was being emptied, say.
        public var incomplete: [TrashedWorktree] = []
        public var failed: [Failure] = []
    }

    public struct OffBranch: Sendable {
        public enum Reason: Equatable, Sendable {
            /// The branch has moved on.
            case moved
            /// The branch hasn't, but the worktree has: something was committed in it before Corral
            /// could put it back on its branch.
            case ahead
            /// The branch is checked out in another worktree.
            case taken
            /// The branch was deleted or renamed.
            case gone
            case unknown

            /// Why it isn't on `branch`, the one it was on, and what to do about it if there's
            /// anything to do.
            public func note(branch: String?) -> String {
                let branch = branch ?? "its branch"
                return switch self {
                case .moved: "\(branch) has newer commits now, so it isn’t on that branch. Run git switch \(branch) in it to get them."
                case .ahead: "It has new commits that are on no branch yet. Run git switch -c NAME in it to keep them."
                case .taken: "\(branch) is open in another worktree now, so it isn’t on that branch."
                case .gone: "\(branch) was deleted or renamed, so it isn’t on a branch."
                case .unknown: "Git couldn’t switch it to \(branch)."
                }
            }
        }
        public var worktree: TrashedWorktree
        public var reason: Reason
    }

    public struct Failure: Sendable {
        public var worktree: TrashedWorktree
        public var reason: String
        /// The Trash was emptied since, so only its saved copy can bring it back.
        public var isGone: Bool
    }

    /// Puts worktrees back where they were, and back on their branches when that's possible.
    /// Each one's saved copy goes once everything in it is back.
    public static func putBack(_ ids: Set<UUID>, store: WorktreeStore) -> PutBack {
        putBack(ids, store: store, entries: .git)
    }

    static func putBack(_ ids: Set<UUID>, store: WorktreeStore, entries: Entries, dotGit: String = ".git") -> PutBack {
        locked(store) {
            var result = PutBack()
            for item in store.trashed where ids.contains(item.id) {
                if let reason = moveBack(item, dotGit: dotGit) {
                    result.failed.append(Failure(worktree: item, reason: reason, isGone: place(of: item, dotGit: dotGit) == .gone))
                    continue
                }
                guard let outcome = unpark(item, entries, dotGit: dotGit) else {
                    // Its repository isn't there right now, or can't be written to. It's in place,
                    // and the next settle that can links it again.
                    result.unlinked.append(item)
                    continue
                }
                switch outcome {
                case .onBranch: result.restored.append(item)
                case let .offBranch(reason): result.offBranch.append(OffBranch(worktree: item, reason: reason))
                case .unlinked: result.unlinked.append(item)
                }
                if !letGoOfCopy(item, at: item.path, outcome, store) { result.incomplete.append(item) }
                store.removeTrashed([item.id])
            }
            return result
        }
    }

    /// Moves a worktree out of the Trash to where it was, making the folder it was in again if
    /// that's gone. Returns why it couldn't, with everything left as it was.
    private static func moveBack(_ item: TrashedWorktree, dotGit: String) -> String? {
        switch place(of: item, dotGit: dotGit) {
        case .back: return nil
        case .restored: return "It’s been moved out of the Trash already."
        case .unknown: return "Corral can’t find it right now. If it’s on another disk, connect that disk."
        case .gone: return "It’s no longer in the Trash."
        case let .trash(path):
            guard Found.at(item.path) == .missing else {
                return "Something else is at \(Format.path(item.path)) now, so it’s still in the Trash."
            }
            guard let folders = FileCopy.makeFolders(to: Paths.parent(item.path)) else {
                return "Corral couldn’t make the folder it was in, \(Format.path(Paths.parent(item.path))). It’s still in the Trash."
            }
            guard (try? FileManager.default.moveItem(atPath: path, toPath: item.path)) != nil else {
                FileCopy.removeEmpty(folders)
                return "macOS couldn’t move it back. It’s still in the Trash."
            }
            return nil
        }
    }

    /// Deletes the copy of a worktree that's back whole and has its entry again. When git no
    /// longer has an entry for it, or couldn't say, the copy stays, to be safe. False when some of
    /// its files didn't come back.
    @discardableResult
    private static func letGoOfCopy(_ item: TrashedWorktree, at path: String, _ outcome: Unparked, _ store: WorktreeStore) -> Bool {
        guard let name = item.saved, outcome != .unlinked, outcome != .offBranch(.unknown) else { return true }
        return SavedCopies(beside: store).letGo(name, backAt: path, isOriginal: FolderIdentity(path) == item.identity)
    }

    /// Brings each trashed worktree's entry in line with where its folder is now: parked
    /// while it's in the Trash, unparked once it's back (or adopted wherever it was dragged
    /// to), and removed once it's gone for good. Finishes a clean-up that was cut short, and
    /// deletes copies one left half made. Cheap when nothing changed, so it's run often. Returns
    /// the worktrees that came back.
    @discardableResult
    public static func settle(store: WorktreeStore) -> [Returned] {
        settle(store: store, entries: .git)
    }

    /// A worktree that came back, and how.
    public struct Returned: Sendable {
        public var worktree: TrashedWorktree
        public var outcome: Unparked
    }

    @discardableResult
    static func settle(store: WorktreeStore, entries: Entries, dotGit: String = ".git", now: Date = Date()) -> [Returned] {
        let copies = SavedCopies(beside: store)
        var back: [Returned] = []
        var gone: [TrashedWorktree] = []
        locked(store) {
            var changed: [TrashedWorktree] = []
            let trashed = store.trashed
            for item in trashed {
                let isDue = item.retryAt.map { $0 <= now } ?? true
                switch place(of: item, dotGit: dotGit) {
                case .back:
                    // Tried again each time, for a month: its repository may be on another disk.
                    var outcome = unpark(item, entries, dotGit: dotGit)
                    if outcome == nil, now.timeIntervalSince(item.trashedAt) > 30 * 86_400 { outcome = .unlinked }
                    guard let outcome else { continue }
                    letGoOfCopy(item, at: item.path, outcome, store)
                    store.removeTrashed([item.id])
                    back.append(Returned(worktree: item, outcome: outcome))
                case let .trash(path):
                    var copy = item
                    copy.trashedPath = path
                    if item.unfinished == true, isDue {
                        // Its clean-up was cut short before the last look.
                        switch lookAgain(copy, at: path, copies: copies, entries: entries) {
                        case let .saved(saved):
                            (copy.savedChanges, copy.savedIgnored) = (saved.plan.changes, saved.plan.ignored)
                            (copy.unfinished, copy.retryAt) = (nil, nil)
                        case .closed: (copy.unfinished, copy.retryAt) = (nil, nil)
                        case .failed: copy.retryAt = now.addingTimeInterval(15 * 60)
                        }
                    }
                    if item.parked != true, park(copy, entries) { copy.parked = true }
                    if copy != item { changed.append(copy) }
                case let .restored(path):
                    let returned = adopt(item, at: path, entries, dotGit: dotGit)
                    letGoOfCopy(item, at: path, returned.outcome, store)
                    store.removeTrashed([item.id])
                    back.append(returned)
                case .unknown:
                    continue
                case .gone:
                    if isDue { gone.append(item) }
                }
            }
            store.updateTrashed(changed)
            copies.sweep(trashed: trashed, now: now)
        }
        guard !gone.isEmpty else { return back }
        // Asking git about unsaved work can take a while on a big repository, so it's done
        // without holding up Undo or a move, and the answer is acted on only if it's still gone.
        // Changes a copy of the folder staged through the entry count as work too, unless the
        // saved copy has the very same ones. Each answer stands only if the entry's index and log
        // didn't change while git was asked.
        let answers = gone.map { item in
            let before = touched(item.adminDir)
            let staged = entries.staged(item.adminDir).map { staged in
                !staged.isEmpty && !(item.saved.map { copies.holds(staged, in: $0) } ?? false)
            }
            return (item, entries.unsaved(item.adminDir, item.repoPath), staged, before)
        }
        locked(store) {
            var done = Set<UUID>()
            var changed: [TrashedWorktree] = []
            for (item, unsaved, staged, before) in answers where place(of: item, dotGit: dotGit) == .gone && touched(item.adminDir) == before {
                if removeEntry(of: item, unsaved: unsaved, staged: staged, dotGit: dotGit) == .later {
                    var copy = item
                    copy.retryAt = now.addingTimeInterval(15 * 60)
                    changed.append(copy)
                } else {
                    done.insert(item.id)
                }
            }
            store.updateTrashed(changed)
            store.removeTrashed(done)
        }
        return back
    }

    /// When the entry's index and HEAD log last changed.
    private static func touched(_ admin: String) -> String {
        [admin + "/index", admin + "/logs/HEAD"].map { path in
            var status = stat()
            return stat(path, &status) == 0 ? "\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)" : "-"
        }.joined(separator: ":")
    }

    /// Runs one thing at a time, across the app and the command line too: both can put a worktree
    /// back or settle, and the other might be half way through moving it.
    static func locked<T>(_ store: WorktreeStore, _ body: () throws -> T) rethrows -> T {
        serial.lock()
        depth += 1
        defer {
            depth -= 1
            serial.unlock()
        }
        guard depth == 1 else { return try body() }
        let folder = store.url.deletingLastPathComponent().path
        _ = FileCopy.makeFolders(to: folder)
        let file = open(folder + "/.trash.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if file >= 0 { flock(file, LOCK_EX) }
        defer {
            if file >= 0 {
                // Closing alone isn't enough: a program starting right now still has it open.
                flock(file, LOCK_UN)
                close(file)
            }
        }
        return try body()
    }

    /// Lets go of every trashed worktree, for Uninstall: back ones are unparked, dragged-out
    /// ones adopted, and the entries of ones still in the Trash stay locked, saying Corral is
    /// gone. The copies of those stay.
    public static func release(store: WorktreeStore) {
        locked(store) {
            settle(store: store)
            for item in store.trashed where WorktreeCatalog.read(item.adminDir + "/locked") == lockReason {
                // Kept by git, so whatever comes back still has its entry, and saying who to ask now.
                _ = lock(item.adminDir, releasedReason(item.branch), replacing: true)
            }
            store.removeTrashed(Set(store.trashed.map(\.id)))
            SavedCopies(beside: store).sweep(trashed: [], olderThan: 0)
        }
    }

    /// Dragged out of the Trash somewhere else on its disk: a worktree there now. (Dragged to
    /// another disk, it's a copy with a new file ID, and the original counts as gone.)
    static func adopt(_ item: TrashedWorktree, at path: String, _ entries: Entries, dotGit: String) -> Returned {
        var moved = item
        moved.path = path
        // Under its new name, or its old one again if a put-back was cut short after the rename.
        let entry = WorktreeCatalog.isDirectory(item.adminDir) ? item.adminDir
            : item.originalAdmin.flatMap { WorktreeCatalog.read($0 + "/locked") == lockReason && pointsAt($0, item.path) ? $0 : nil }
        guard let entry, FileCopy.replace(entry + "/gitdir", with: path + "/" + dotGit + "\n") else {
            return Returned(worktree: moved, outcome: .unlinked)
        }
        return Returned(worktree: moved, outcome: unpark(moved, entries, dotGit: dotGit) ?? .unlinked)
    }

    enum Place: Equatable {
        /// Where it was: put back with Undo or Finder.
        case back
        /// In a Trash, at this path.
        case trash(String)
        /// Out of the Trash, at this path.
        case restored(String)
        /// Corral can't tell: its disk isn't connected, or the file system won't say.
        case unknown
        /// Deleted: the Trash was emptied.
        case gone
    }

    /// Where a trashed worktree's folder is now, found by its identity wherever it moved.
    static func place(of item: TrashedWorktree, dotGit: String = ".git") -> Place {
        guard let identity = item.identity else { return .unknown }
        // The folder, or a copy of it that points at this entry, back where it was.
        if FolderIdentity(item.path) == identity || WorktreeCatalog.adminDir(ofGitFile: item.path + "/" + dotGit) == item.adminDir { return .back }
        if !item.trashedPath.isEmpty, FolderIdentity(item.trashedPath) == identity { return .trash(item.trashedPath) }
        // Elsewhere on its disk, found by its file ID, if that disk is the one connected.
        // Its disk, from the nearest folder still there (the one it was in may have been tidied away).
        var near = Paths.parent(item.trashedPath.isEmpty ? item.path : item.trashedPath)
        while !WorktreeCatalog.isDirectory(near), near != "/" { near = Paths.parent(near) }
        var volume = statfs()
        guard FolderIdentity.volume(of: near) == identity.volume, statfs(near, &volume) == 0 else {
            // The home disk's Trash is on a disk that's always there. Another disk in its place, in
            // a new Mac say, either got a copy of the folder or never had it. (Other disks' are
            // called .Trashes, and those can come back.)
            guard item.trashedPath.contains("/.Trash/"), let home = FolderIdentity.volume(of: NSHomeDirectory()), home != identity.volume,
                  FolderIdentity.volume(of: near) == home
            else { return .unknown }
            if Found.at(item.trashedPath) == .missing { return .gone }
            return WorktreeCatalog.adminDir(ofGitFile: item.trashedPath + "/" + dotGit) == item.adminDir ? .trash(item.trashedPath) : .unknown
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        errno = 0
        if fsgetpath(&buffer, buffer.count, &volume.f_fsid, identity.inode) > 0 {
            let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if FolderIdentity(path) == identity { return isInTrash(path) ? .trash(path) : .restored(path) }
        } else if errno != ENOENT {
            return .unknown
        }
        // Not found by its ID, and nothing where it was left: the Trash was emptied.
        var status = stat()
        errno = 0
        return lstat(item.trashedPath, &status) != 0 && errno == ENOENT ? .gone : .unknown
    }

    static func isInTrash(_ path: String) -> Bool {
        path.contains("/.Trash/") || path.contains("/.Trashes/")
    }

    /// Moves the entry's HEAD off the branch, so the branch can be checked out elsewhere, and
    /// makes sure it's still locked. False if that didn't work; it's tried again next time.
    static func park(_ item: TrashedWorktree, _ entries: Entries) -> Bool {
        let admin = item.adminDir
        guard WorktreeCatalog.isDirectory(admin), pointsAt(admin, item.path) else { return true }
        guard lock(admin, lockReason) else { return false }
        switch entries.state(admin) {
        case .detached: return true
        case .unknown: return false
        case .branch:
            guard let commit = item.commit else { return false }
            return entries.detach(admin, commit)
        }
    }

    public enum Unparked: Equatable, Sendable { case onBranch, offBranch(OffBranch.Reason), unlinked }

    /// Unlocks the entry of a worktree that's back, puts it back on its branch if the branch is
    /// where it was and isn't checked out anywhere else, and gives the entry its old name back
    /// when that's free, with the `.git` file as it was. Nil when that has to wait: its
    /// repository isn't there right now, or a file couldn't be written.
    static func unpark(_ item: TrashedWorktree, _ entries: Entries, dotGit: String) -> Unparked? {
        let admin = item.adminDir
        let gitFile = item.path + "/" + dotGit
        if !WorktreeCatalog.isDirectory(admin), let original = item.originalAdmin, WorktreeCatalog.isDirectory(original), pointsAt(original, item.path) {
            if WorktreeCatalog.read(original + "/locked") == lockReason {
                // A move or a put-back cut short with the entry under its old name, which always
                // leaves Corral's lock on it: put the .git file and the lock back.
                let restored = item.gitFile.map { contents in
                    leads(contents, from: gitFile, to: original) && FileCopy.replace(gitFile, with: contents)
                } ?? false
                guard restored || point(gitFile, at: original) else { return nil }
                unlock(original)
                return .onBranch
            }
            // A move that never got as far as the lock: nothing changed.
            if WorktreeCatalog.adminDir(ofGitFile: gitFile).map({ WorktreeCatalog.same($0, original) }) == true { return .onBranch }
        }
        guard WorktreeCatalog.isDirectory(admin) else {
            return WorktreeCatalog.commonDir(forRepo: item.repoPath, dotGit: dotGit) == nil ? nil : .unlinked
        }
        if !pointsAt(admin, item.path) {
            // Pointed elsewhere (git worktree repair on the copy in the Trash, say) while this
            // folder names it: it's this folder's entry again.
            guard WorktreeCatalog.adminDir(ofGitFile: gitFile) == admin else { return .unlinked }
            guard FileCopy.replace(admin + "/gitdir", with: gitFile + "\n") else { return nil }
        }
        let outcome = reattach(item, entries)
        // Renamed back and pointed at before the lock comes off, so a crash part way is still
        // recognisably Corral's to finish.
        var current = admin
        if let original = item.originalAdmin, original != admin, exclusiveRename(admin, original) {
            // The old .git, if it still leads to the entry from here (a relative one may not), else a plain pointer.
            let restored = item.gitFile.map { contents in
                leads(contents, from: gitFile, to: original) && FileCopy.replace(gitFile, with: contents)
            } ?? false
            if restored || point(gitFile, at: original) { current = original } else { _ = exclusiveRename(original, admin) }
        }
        unlock(current)
        return outcome
    }

    private static func reattach(_ item: TrashedWorktree, _ entries: Entries) -> Unparked {
        let admin = item.adminDir
        guard let branch = item.branch else { return .onBranch }
        switch entries.state(admin) {
        case .branch: return .onBranch
        case .unknown: return .offBranch(.unknown)
        case .detached: break
        }
        guard let commit = item.commit, let head = entries.head(admin) else { return .offBranch(.unknown) }
        guard head == commit else { return .offBranch(.ahead) }
        guard let tip = entries.tip(admin, branch) else { return .offBranch(.gone) }
        guard tip == commit else { return .offBranch(.moved) }
        switch entries.checkedOut(item.repoPath, branch) {
        case false?: return entries.attach(admin, branch) ? .onBranch : .offBranch(.unknown)
        case true?: return .offBranch(.taken)
        case nil: return .offBranch(.unknown)
        }
    }

    enum Removal: Equatable { case removed, kept, later, notOurs }

    /// Removes the entry of a worktree whose folder is gone for good: only one Corral locked,
    /// only while it still points at that folder's path, and never one with commits no branch
    /// has (made in a copy of the folder, say), which stays, saying why. Another worktree at
    /// the same path since doesn't stop it. `later` when git couldn't say: tried again next time.
    static func removeEntry(of item: TrashedWorktree, unsaved: Int?, staged: Bool? = false, dotGit: String) -> Removal {
        let admin = item.adminDir
        guard WorktreeCatalog.isDirectory(admin), pointsAt(admin, item.path) || (!item.trashedPath.isEmpty && pointsAt(admin, item.trashedPath)),
              WorktreeCatalog.read(admin + "/locked") == lockReason
        else { return .notOurs }
        // A folder at the path pointing at this entry is this worktree after all.
        if WorktreeCatalog.adminDir(ofGitFile: item.path + "/" + dotGit) == admin { return .later }
        switch (unsaved, staged) {
        case (0?, false?): return (try? FileManager.default.removeItem(atPath: admin)) != nil ? .removed : .later
        case (nil, _), (_, nil): return .later
        default: return lock(admin, keptReason, replacing: true) ? .kept : .later
        }
    }

    /// The entry exists and its `gitdir` points at the worktree's folder.
    static func pointsAt(_ admin: String, _ path: String) -> Bool {
        guard let pointer = WorktreeCatalog.read(admin + "/gitdir"), !pointer.isEmpty else { return false }
        return Paths.parent(Paths.normalize(pointer.hasPrefix("/") ? pointer : admin + "/" + pointer)) == path
    }

    static func lock(_ admin: String, _ reason: String, replacing: Bool = false) -> Bool {
        if !replacing, access(admin + "/locked", F_OK) == 0 { return true }
        return FileCopy.replace(admin + "/locked", with: reason)
    }

    static func unlock(_ admin: String) {
        guard WorktreeCatalog.read(admin + "/locked") == lockReason else { return }
        try? FileManager.default.removeItem(atPath: admin + "/locked")
    }

    /// A rename that fails rather than replace something already there, even an empty folder
    /// git has just made for a new worktree.
    static func exclusiveRename(_ from: String, _ to: String) -> Bool {
        renamex_np(from, to, UInt32(RENAME_EXCL)) == 0
    }

    /// Whether `.git` file contents, read from `gitFile`'s folder, name `admin`.
    static func leads(_ contents: String, from gitFile: String, to admin: String) -> Bool {
        let text = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("gitdir:") else { return false }
        let target = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        return WorktreeCatalog.same(Paths.normalize(target.hasPrefix("/") ? target : Paths.parent(gitFile) + "/" + target), admin)
    }

    /// Points a worktree's `.git` file at its entry.
    static func point(_ gitFile: String, at admin: String) -> Bool {
        FileCopy.replace(gitFile, with: "gitdir: \(admin)\n")
    }

    enum HeadState: Equatable, Sendable {
        case branch(String)
        case detached
        case unknown
    }

    /// What Corral asks of git about a worktree and its entry. Tests swap in their own.
    struct Entries: Sendable {
        /// The commit HEAD is on.
        var head: @Sendable (_ admin: String) -> String?
        /// Whether HEAD is on a branch, detached, or git couldn't say.
        var state: @Sendable (_ admin: String) -> HeadState
        /// Points HEAD at a commit, off any branch.
        var detach: @Sendable (_ admin: String, _ commit: String) -> Bool
        var attach: @Sendable (_ admin: String, _ branch: String) -> Bool
        /// The commit a branch is on.
        var tip: @Sendable (_ admin: String, _ branch: String) -> String?
        /// Whether some worktree has the branch checked out; nil when git can't say.
        var checkedOut: @Sendable (_ repoPath: String, _ branch: String) -> Bool?
        /// Commits only this entry keeps; nil when git can't say.
        var unsaved: @Sendable (_ admin: String, _ repoPath: String) -> Int?
        /// What the entry's index has staged on top of its HEAD; nil when git can't say.
        var staged: @Sendable (_ admin: String) -> [SavedIndex.Entry]?
        /// What git says about the worktree's work, for what holds it.
        var work: @Sendable (_ worktree: LinkedWorktree) -> GitState
        /// Everything in the worktree that needs a copy; nil when that can't be told in full.
        var contents: @Sendable (_ worktree: LinkedWorktree) -> WorktreeContents?

        static let git = Entries(
            head: { admin in run(["--git-dir=" + admin, "rev-parse", "--verify", "HEAD"]) },
            state: { admin in
                guard let git = Subprocess.git, let (status, output) = Subprocess.runStatus(
                    git, quiet + ["--git-dir=" + admin, "symbolic-ref", "-q", "HEAD"], timeout: 30
                ) else { return .unknown }
                switch status {
                case 0:
                    // The whole ref: `--short` makes it "heads/x" when there's a tag x too.
                    let ref = output.trimmingCharacters(in: .whitespacesAndNewlines)
                    return ref.hasPrefix("refs/heads/") ? .branch(String(ref.dropFirst("refs/heads/".count))) : .unknown
                case 1: return .detached
                default: return .unknown
                }
            },
            detach: { admin, commit in
                run(["--git-dir=" + admin, "update-ref", "--no-deref", "-m", "corral: moved to the Trash", "HEAD", commit]) != nil
            },
            attach: { admin, branch in
                run(["--git-dir=" + admin, "symbolic-ref", "-m", "corral: put back", "HEAD", "refs/heads/" + branch]) != nil
            },
            tip: { admin, branch in run(["--git-dir=" + admin, "rev-parse", "--verify", "refs/heads/" + branch]) },
            checkedOut: { repoPath, branch in
                run(["-C", repoPath, "worktree", "list", "--porcelain"]).map { $0.split(separator: "\n").contains { $0 == "branch refs/heads/\(branch)" } }
            },
            unsaved: { admin, repoPath in
                guard let git = Subprocess.git else { return nil }
                return WorktreeGit.unsavedCommits(at: ["--git-dir=" + admin], repoPath: repoPath, git: git)
            },
            staged: { admin in SavedIndex.staged(at: ["--git-dir=" + admin]) },
            work: { WorktreeGit.state(of: $0) },
            contents: { WorktreeContents.read($0) }
        )

        /// With core.fsmonitor on, anything that reads an index starts a file-watching daemon,
        /// and with --git-dir and no worktree it would watch Corral's own folder.
        private static let quiet = ["-c", "core.fsmonitor=false"]

        private static func run(_ arguments: [String]) -> String? {
            guard let git = Subprocess.git else { return nil }
            return Subprocess.run(git, quiet + arguments, timeout: 30)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The Finder's Move to Trash, which Put Back in Finder understands.
    public static func finderTrash(_ url: URL) throws -> URL {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return (resulting as URL?) ?? url
    }
}
