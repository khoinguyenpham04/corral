import Darwin
import Foundation

/// Makes a worktree again from its copy: `git worktree add` where it was, then its files, then
/// what was staged. All of it or nothing: whatever goes wrong, what this made is taken away again
/// and the copy still has everything.
struct SavedRestore {
    let copies: SavedCopies
    let store: WorktreeStore
    let entries: WorktreeTrash.Entries
    /// How long git gets to check out the files; a big repository on a busy Mac needs a while.
    var timeout: TimeInterval = 900

    func restore(_ copy: SavedCopy) -> SavedCopies.Restored {
        WorktreeTrash.locked(store) {
            // Git may not have answered about its old entry last time: it's asked again now.
            if var record = record(of: copy), record.retryAt != nil {
                record.retryAt = nil
                store.updateTrashed([record])
            }
            WorktreeTrash.settle(store: store, entries: entries)
            if let record = record(of: copy) {
                switch WorktreeTrash.place(of: record) {
                case .trash: return .failed("It's still in the Trash. Put it back from there, with everything in it.")
                case .gone: return failed("Git couldn't say whether its old entry holds work found nowhere else, so try again in a while.")
                default: return failed("Corral can't tell whether it's still in the Trash. If it was on another disk, connect that disk.")
                }
            }
            guard let manifest = copies.manifest(copy.folder), manifest.copy.id == copy.id, let kept = copies.location(copy.folder) else {
                return .failed(Found.at(copy.path) == .folder ? "It's back where it was already." : "Its copy is no longer in Corral's Saved folder.")
            }
            guard !manifest.isIndexUnreadable else { return failed("A newer Corral made this copy. Update Corral, then restore it.") }
            let result = make(manifest, from: kept)
            guard result.isBack else { return result }
            // On the disk before the copy goes: the worktree may be on another one.
            let file = open(copy.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard file >= 0 else { return result }
            defer { close(file) }
            if fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0 { copies.letGo(copy.folder, backAt: copy.path, isOriginal: false) }
            return result
        }
    }

    private func record(of copy: SavedCopy) -> TrashedWorktree? {
        store.trashed.first { $0.id == copy.id || $0.saved == copy.folder }
    }

    private func failed(_ reason: String) -> SavedCopies.Restored { .failed(reason + " What Corral saved from it is still in the copy.") }

    /// What an entry is locked with while its worktree is being made, to tell it from one
    /// someone else makes there at the same moment.
    static let making = "Corral is making this worktree again from its copy, "

    private func make(_ manifest: SavedCopies.Manifest, from kept: String) -> SavedCopies.Restored {
        let copy = manifest.copy
        guard Found.at(copy.path) == .missing else {
            let half = WorktreeCatalog.adminDir(ofGitFile: copy.path + "/.git").flatMap { WorktreeCatalog.read($0 + "/locked") }?.hasPrefix(Self.making)
            return failed(half == true
                ? "Corral stopped part way through making it again. Look through \(Format.path(copy.path)), remove it with git worktree remove --force --force, then try again."
                : "Something else is at \(Format.path(copy.path)) now.")
        }
        guard let common = WorktreeCatalog.commonDir(forRepo: copy.repoPath), let git = Subprocess.git else {
            return failed("Its repository isn't at \(Format.path(copy.repoPath)) any more.")
        }
        guard WorktreeGit.isCommitID(copy.commit), Subprocess.run(git, ["-C", copy.repoPath, "cat-file", "-e", copy.commit + "^{commit}"], timeout: 30) != nil else {
            return failed("Its commit, \(copy.commit.prefix(8)), is no longer in \(copy.repoName).")
        }
        if let problem = clearTheWay(for: copy, in: common) { return failed(problem) }

        let (branch, reason) = branch(for: copy)
        guard let folders = FileCopy.makeFolders(to: Paths.parent(copy.path)) else {
            return failed("Corral couldn't make the folder it was in, \(Format.path(Paths.parent(copy.path))).")
        }
        let mark = Self.making + UUID().uuidString
        // Only what this made: the entry with its mark, and the folder that names it.
        func undo() {
            for admin in names(in: common).map({ common + "/worktrees/" + $0 }) where WorktreeCatalog.read(admin + "/locked") == mark {
                if WorktreeCatalog.adminDir(ofGitFile: copy.path + "/.git").map({ WorktreeCatalog.same($0, admin) }) == true {
                    try? FileManager.default.removeItem(atPath: copy.path)
                }
                try? FileManager.default.removeItem(atPath: admin)
            }
            rmdir(copy.path)
            FileCopy.removeEmpty(folders)
        }
        var outcome = SavedCopies.Restored.onBranch
        if let branch, add(copy, on: branch, mark, git) {
            outcome = .onBranch
        } else {
            // Git can still refuse a branch that looked free, one being rebased in another worktree say.
            if branch != nil { undo() }
            guard FileCopy.makeFolders(to: Paths.parent(copy.path)) != nil, add(copy, on: nil, mark, git) else {
                undo()
                return failed("Git couldn't check it out again.")
            }
            if copy.branch != nil { outcome = .offBranch(reason ?? .unknown) }
        }
        guard let admin = WorktreeCatalog.adminDir(ofGitFile: copy.path + "/.git"), entries.head(admin) == copy.commit else {
            undo()
            return failed("Git checked out something else than it was on.")
        }
        if let problem = putFiles(copy, from: kept) {
            undo()
            return failed(problem)
        }
        guard stage(manifest.index, in: copy.path, from: kept, git) else {
            undo()
            return failed("Git couldn't stage what was staged in it.")
        }
        unlink(admin + "/locked")
        return outcome
    }

    private func names(in common: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: common + "/worktrees")) ?? []
    }

    // MARK: Git

    /// Hooks stay out of it: what they'd do to a new worktree was done to this one once, and is
    /// in its files.
    private func arguments(_ place: String) -> [String] {
        ["-C", place, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "advice.detachedHead=false"]
    }

    private func add(_ copy: SavedCopy, on branch: String?, _ mark: String, _ git: String) -> Bool {
        let target = branch.map { [copy.path, $0] } ?? ["--detach", copy.path, copy.commit]
        // A partial clone fetches the files it doesn't have, as it would for anyone checking them out.
        guard Subprocess.run(
            git, arguments(copy.repoPath) + ["worktree", "add", "--lock", "--reason", mark] + target, environment: ["GIT_NO_LAZY_FETCH": "0"], timeout: timeout
        ) != nil, let admin = WorktreeCatalog.adminDir(ofGitFile: copy.path + "/.git") else { return false }
        return entries.state(admin) == (branch.map { .branch($0) } ?? .detached)
    }

    /// The branch to check out, when it's still at the commit the worktree was on and free. When
    /// not, why not.
    private func branch(for copy: SavedCopy) -> (name: String?, reason: WorktreeTrash.OffBranch.Reason?) {
        guard let branch = copy.branch, let common = WorktreeCatalog.commonDir(forRepo: copy.repoPath) else { return (nil, nil) }
        guard let tip = entries.tip(common, branch) else { return (nil, .gone) }
        guard tip == copy.commit else { return (nil, .moved) }
        switch entries.checkedOut(copy.repoPath, branch) {
        case false?: return (branch, nil)
        case true?: return (nil, .taken)
        case nil: return (nil, .unknown)
        }
    }

    /// Git makes no worktree where another entry says one is. One Corral locked, for a worktree
    /// that was here before, is pointed elsewhere and otherwise left alone, since it may hold
    /// work or belong to a folder still in the Trash. Returns what's in the way when it's
    /// someone else's.
    private func clearTheWay(for copy: SavedCopy, in common: String) -> String? {
        for name in names(in: common).sorted() {
            let admin = common + "/worktrees/" + name
            guard WorktreeTrash.pointsAt(admin, copy.path) else { continue }
            let reason = WorktreeCatalog.read(admin + "/locked") ?? ""
            // Left by a restore cut short, whose folder is gone again: it goes, unless someone
            // worked in it since.
            if reason.hasPrefix(Self.making), entries.unsaved(admin, copy.repoPath) == 0,
               let staged = entries.staged(admin), copies.holds(staged, in: copy.folder), (try? FileManager.default.removeItem(atPath: admin)) != nil {
                continue
            }
            guard WorktreeTrash.isCorrals(reason) || reason.hasPrefix(Self.making) else {
                return "Git still has an entry for another worktree there. Run git worktree prune in \(Format.path(copy.repoPath)), then try again."
            }
            let away: String
            if let record = store.trashed.first(where: { $0.adminDir == admin }) {
                guard !record.trashedPath.isEmpty else { return "Another worktree from there is still on its way to the Trash." }
                away = record.trashedPath
            } else {
                away = "\(copy.path) (kept by Corral, \(name.suffix(8)))"
            }
            guard FileCopy.replace(admin + "/gitdir", with: away + "/.git\n") else {
                return "Corral couldn't set aside git's old entry for it."
            }
        }
        return nil
    }

    // MARK: Files

    /// Puts the files back over what git checked out. Returns what went wrong.
    private func putFiles(_ copy: SavedCopy, from kept: String) -> String? {
        let root = copy.path
        guard (copy.plan.files.map(\.path) + copy.plan.deleted).allSatisfy(SavedCopies.isInside) else {
            return "Its copy lists files outside the worktree."
        }
        // First what was deleted: a file may have become a folder, or a folder a file.
        for path in copy.plan.deleted {
            // Behind a symlink is somewhere else, and what's there isn't the worktree's.
            guard FileCopy.folders(above: path).allSatisfy({ Found.at(root + "/" + $0) == .folder }) else { continue }
            guard clear(root + "/" + path) else { return "Corral couldn't delete \(path) in it again." }
            // The folders it leaves empty go too, as git would have it.
            for folder in FileCopy.folders(above: path).reversed() {
                guard rmdir(root + "/" + folder) == 0 else { break }
            }
        }
        for file in copy.plan.files {
            let source = kept + "/files/" + file.path
            guard Found.at(source).stamp != nil else { return "\(file.path) is missing from the copy." }
            guard FileCopy.makeFolders(for: file.path, under: root, like: kept + "/files"), clear(root + "/" + file.path),
                  FileCopy.copy(source, to: root + "/" + file.path)
            else { return "Corral couldn't put \(file.path) back." }
        }
        // Copied by a last look that was cut short before it could list them.
        let listed = Set(copy.plan.files.map(\.path))
        for path in SavedCopies.files(in: kept + "/files") where !listed.contains(path) && Paths.name(path) != ".DS_Store" {
            guard FileCopy.makeFolders(for: path, under: root, like: kept + "/files"), clear(root + "/" + path) else { continue }
            _ = FileCopy.copy(kept + "/files/" + path, to: root + "/" + path)
        }
        return nil
    }

    /// Makes room at a path: a file or a symlink goes, and so does an empty folder.
    private func clear(_ path: String) -> Bool {
        switch Found.at(path) {
        case .missing: true
        case .folder: rmdir(path) == 0
        default: unlink(path) == 0
        }
    }

    // MARK: Staged changes

    /// Stages what was staged, and marks what was marked.
    private func stage(_ index: SavedIndex, in root: String, from kept: String, _ git: String) -> Bool {
        guard index != SavedIndex() else { return true }
        func run(_ command: [String], _ input: String) -> Bool {
            Subprocess.run(git, arguments(root) + command, input: input, timeout: 300) != nil
        }
        func list(_ paths: [String]) -> String { paths.map { $0 + "\0" }.joined() }

        // Git may have thrown away what was staged since: then it's written again, from where
        // the copy has it. What's staged and the same as on disk is staged from there.
        let contents = index.entries.filter { !$0.isDeleted && !$0.isCommit }
        guard let missing = missing(Set(contents.map(\.object)), in: root, git) else { return false }
        var fromDisk: [String] = []
        for entry in contents where missing.contains(entry.object) {
            guard entry.isKept else {
                fromDisk.append(entry.path)
                continue
            }
            let file = kept + "/" + entry.place
            guard Subprocess.run(git, arguments(root) + ["hash-object", "-w", "--no-filters", "--", file], timeout: 60)?
                .trimmingCharacters(in: .whitespacesAndNewlines) == entry.object
            else { return false }
        }
        // What's gone from the index first, so nothing is in the way of what replaces it. A
        // conflict's versions replace the ordinary one.
        let none = String(repeating: "0", count: index.entries.first?.object.count ?? 40)
        let isFromDisk = Set(fromDisk)
        let gone = index.entries.filter { $0.isDeleted || $0.stage > 0 }.map { "0 \(none)\t\($0.path)\0" }
        let staged = index.entries.filter { !$0.isDeleted && !($0.stage == 0 && isFromDisk.contains($0.path)) }
            .map { "\($0.mode) \($0.object) \($0.stage)\t\($0.path)\0" }
        if !gone.isEmpty || !staged.isEmpty {
            guard run(["update-index", "-z", "--index-info"], (gone + staged).joined()) else { return false }
        }
        if !fromDisk.isEmpty {
            guard run(["update-index", "--add", "--replace", "-z", "--stdin"], list(fromDisk)) else { return false }
        }
        if !index.intended.isEmpty {
            guard Subprocess.run(
                git, ["--literal-pathspecs"] + arguments(root) + ["add", "--intent-to-add", "--force", "--sparse", "--pathspec-from-file=-", "--pathspec-file-nul"],
                input: list(index.intended), timeout: 300
            ) != nil else { return false }
        }
        if !index.assumed.isEmpty { guard run(["update-index", "--assume-unchanged", "-z", "--stdin"], list(index.assumed)) else { return false } }
        if !index.skipped.isEmpty { guard run(["update-index", "--skip-worktree", "-z", "--stdin"], list(index.skipped)) else { return false } }
        return true
    }

    /// Which of these objects the repository no longer has. Nil when git didn't answer.
    private func missing(_ objects: Set<String>, in root: String, _ git: String) -> Set<String>? {
        guard !objects.isEmpty else { return [] }
        let list = objects.sorted()
        guard let output = Subprocess.run(git, arguments(root) + ["cat-file", "--batch-check"], input: list.joined(separator: "\n") + "\n", timeout: 60) else { return nil }
        let lines = output.split(separator: "\n")
        guard lines.count == list.count else { return nil }
        return Set(zip(list, lines).filter { $1.hasSuffix(" missing") }.map(\.0))
    }
}
