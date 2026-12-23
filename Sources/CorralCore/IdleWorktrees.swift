import Darwin
import Foundation

/// A linked git worktree, found through its repository's list rather than by something
/// running in it.
public struct LinkedWorktree: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    /// The repository's entry for it (`.git/worktrees/<id>`), where git keeps its HEAD and index.
    public var adminDir: String
    /// The main checkout, or the bare repository, that `git worktree` commands run in.
    public var repoPath: String
    public var repoName: String
    public var name: String
    public var branch: String?
    /// HEAD isn't on a branch, so commits made here may be on no branch at all.
    public var detached: Bool
    /// Someone ran `git worktree lock` on it.
    public var locked: Bool
    /// Its submodules keep their history in the repository's entry for it, which goes when the
    /// worktree does.
    public var hasSubmodules: Bool
    /// A rebase, merge, cherry-pick, revert or bisect it's in the middle of.
    public var operation: String?
    /// The tool that made it ("Claude", "Codex", ...), when its folder says.
    public var manager: String?
    /// What the agent session that worked in it was called, when its harness keeps titles on disk.
    public var title: String?
    /// Its path as the file system has it, when git wrote it down some other way: through a
    /// symlink, or in other capitals. Running processes say they're in that one.
    public var realPath: String?

    public var id: String { path }

    /// What to call it everywhere: its session's title, or its folder's name.
    public var label: String { title ?? name }

    /// Every path something in it may say it's at.
    var places: [String] { [path] + (realPath.map { [$0] } ?? []) }

    /// Whether one of these checkouts is this worktree.
    public func isAmong(_ checkouts: Set<String>) -> Bool { places.contains(where: checkouts.contains) }

    /// Whether a folder is this worktree or in it.
    public func isAround(_ folder: String) -> Bool { places.contains { folder == $0 || folder.hasPrefix($0 + "/") } }

    /// Its entry and the repository's git directory, where its submodules' git directories live.
    var gitDirs: [String] { [adminDir, Paths.parent(Paths.parent(adminDir))] }

    public init(
        path: String, adminDir: String, repoPath: String, repoName: String, name: String, branch: String?,
        detached: Bool, locked: Bool = false, hasSubmodules: Bool = false, operation: String? = nil, manager: String? = nil,
        title: String? = nil
    ) {
        self.path = path
        self.adminDir = adminDir
        self.repoPath = repoPath
        self.repoName = repoName
        self.name = name
        self.branch = branch
        self.detached = detached
        self.locked = locked
        self.hasSubmodules = hasSubmodules
        self.operation = operation
        self.manager = manager
        self.title = title
    }
}

/// Finds linked worktrees: in the repositories Corral has seen something run in, and in the
/// repositories behind the folders where coding agents keep theirs.
public enum WorktreeCatalog {
    /// Where agents put worktrees, one or two folders down: ~/.codex/worktrees/<task>/<repo>,
    /// ~/.t3/worktrees/<repo>/<name>. Claude's .claude/worktrees live inside the repository.
    static let agentFolders = [".codex/worktrees", ".t3/worktrees", "conductor/workspaces", ".cursor/worktrees", ".opencode/worktrees"]

    /// The repository's git directory, from its main checkout (or the bare repository itself).
    public static func commonDir(forRepo repoPath: String, dotGit: String = ".git") -> String? {
        if isDirectory(repoPath + "/" + dotGit) { return repoPath + "/" + dotGit }
        // Bare. Git deletes its `worktrees` folder with the last worktree.
        if isDirectory(repoPath + "/objects"), isDirectory(repoPath + "/refs"), access(repoPath + "/HEAD", F_OK) == 0 { return repoPath }
        return nil
    }

    /// The git directories of the repositories behind agents' worktree folders.
    public static func repositoriesInAgentFolders(home: String = NSHomeDirectory(), dotGit: String = ".git") -> Set<String> {
        let fm = FileManager.default
        var found = Set<String>()
        for folder in agentFolders {
            let base = home + "/" + folder
            guard let children = try? fm.contentsOfDirectory(atPath: base) else { continue }
            for child in children where !child.hasPrefix(".") {
                let path = base + "/" + child
                var candidates = [path]
                if !isFile(path + "/" + dotGit), let grandchildren = try? fm.contentsOfDirectory(atPath: path) {
                    candidates = grandchildren.filter { !$0.hasPrefix(".") }.map { path + "/" + $0 }
                }
                for candidate in candidates {
                    if let common = commonDir(ofWorktree: candidate, dotGit: dotGit) { found.insert(common) }
                }
            }
        }
        return found
    }

    /// Every linked worktree of these repositories whose folder is still there.
    public static func worktrees(in commonDirs: Set<String>, dotGit: String = ".git") -> [LinkedWorktree] {
        var found: [LinkedWorktree] = []
        var seen = Set<String>()
        for common in commonDirs.sorted() {
            let list = common + "/worktrees"
            guard let ids = try? FileManager.default.contentsOfDirectory(atPath: list) else { continue }
            let repoPath = Paths.name(common) == dotGit ? Paths.parent(common) : common
            for id in ids.sorted() {
                guard let worktree = worktree(admin: list + "/" + id, repoPath: repoPath), seen.insert(worktree.path).inserted else { continue }
                found.append(worktree)
            }
        }
        return found
    }

    /// The worktree a repository's entry is for, as git's files say it is now. Nil when its
    /// folder is gone, or moved and now belongs to another entry.
    static func worktree(admin: String, repoPath: String) -> LinkedWorktree? {
        guard let pointer = read(admin + "/gitdir"), !pointer.isEmpty else { return nil }
        let gitFile = Paths.normalize(pointer.hasPrefix("/") ? pointer : admin + "/" + pointer)
        let root = Paths.parent(gitFile)
        guard adminDir(ofGitFile: gitFile).map({ same($0, admin) }) == true else { return nil }
        let head = read(admin + "/HEAD") ?? ""
        // A reftable repository's HEAD file is a stub; its branch shows once git is asked.
        let named = head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst("ref: refs/heads/".count)) : nil
        let branch = named == ".invalid" ? nil : named
        let info = WorktreeInfo(root: root, gitDir: admin, repoRoot: repoPath, kind: .worktree, branch: branch)
        let real = resolved(root)
        var worktree = LinkedWorktree(
            path: root, adminDir: admin, repoPath: repoPath, repoName: info.repoName, name: info.displayName, branch: branch,
            detached: !head.hasPrefix("ref:"), locked: access(admin + "/locked", F_OK) == 0,
            hasSubmodules: isDirectory(admin + "/modules"), operation: operation(inAdmin: admin), manager: info.manager
        )
        if real != root { worktree.realPath = real }
        return worktree
    }

    /// The repository's git directory, from a linked worktree's `.git` file. A submodule's
    /// points into `modules/` instead of `worktrees/`.
    static func commonDir(ofWorktree root: String, dotGit: String) -> String? {
        guard let admin = adminDir(ofGitFile: root + "/" + dotGit), Paths.name(Paths.parent(admin)) == "worktrees",
              let relative = read(admin + "/commondir"), !relative.isEmpty
        else { return nil }
        let common = Paths.normalize(relative.hasPrefix("/") ? relative : admin + "/" + relative)
        return isDirectory(common + "/worktrees") ? common : nil
    }

    /// What git is in the middle of there, from the markers it leaves in the worktree's entry.
    static func operation(inAdmin admin: String) -> String? {
        let markers = [
            ("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"),
            ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"), ("BISECT_LOG", "bisect"),
        ]
        if let marker = markers.first(where: { access(admin + "/" + $0.0, F_OK) == 0 }) { return marker.1 }
        // Between two steps of a cherry-pick or revert of several commits there's no marker for
        // the current one, only the list of what's left. Git removes it after the last.
        guard isDirectory(admin + "/sequencer") else { return nil }
        let next = read(admin + "/sequencer/todo")?.split(separator: "\n").first { !$0.hasPrefix("#") }?.split(separator: " ").first
        return next == "revert" ? "revert" : "cherry-pick"
    }

    /// Where a worktree's `.git` file points: its entry in the repository.
    static func adminDir(ofGitFile gitFile: String) -> String? {
        guard let text = read(gitFile), text.hasPrefix("gitdir:") else { return nil }
        let target = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return Paths.normalize(target.hasPrefix("/") ? target : Paths.parent(gitFile) + "/" + target)
    }

    /// The same folder, even when one path goes through a symlink (/tmp and /private/tmp).
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let left = realpath(a, nil), let right = realpath(b, nil) else { return false }
        defer {
            free(left)
            free(right)
        }
        return strcmp(left, right) == 0
    }

    /// The path with symlinks resolved, as FSEvents and `git worktree list` give it; itself when
    /// there's nothing there.
    static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    static func read(_ path: String) -> String? {
        (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isDirectory(_ path: String) -> Bool {
        var status = stat()
        return stat(path, &status) == 0 && status.st_mode & S_IFMT == S_IFDIR
    }

    static func isFile(_ path: String) -> Bool {
        var status = stat()
        return stat(path, &status) == 0 && status.st_mode & S_IFMT == S_IFREG
    }
}

/// Something about a worktree to know before it goes to the Trash. Most of them keep it where it is.
public enum Hold: Codable, Sendable, Hashable {
    case changes(Int)
    case unsavedCommits(Int)
    /// A process is working in it: a shell, an editor's terminal, a server.
    case inUse(String)
    /// An agent that worked in it is asleep. It can go all the same: what the agent said and did is
    /// kept elsewhere, and waking it brings the worktree back first.
    case hibernated
    case locked
    case submodules
    /// In the middle of a rebase, merge, cherry-pick, revert or bisect.
    case busy(String)
    /// Another checkout lives inside it and would go with it.
    case nested(String)
    case unchecked
    /// Some folders inside it can't be read, so what else would go with it is unknown.
    case unreadable
    /// It's on a disk that doesn't keep file IDs, so Corral couldn't find it again in the Trash.
    case untrackable
    /// Its changed and new files take more than Corral will copy to save them.
    case tooBigToSave(UInt64)

    /// Whether the worktree has to stay. Uncommitted changes don't keep it: a copy of them is saved
    /// right before it moves. Neither does a sleeping agent.
    public var keepsIt: Bool {
        switch self {
        case .changes, .hibernated: false
        default: true
        }
    }

    /// A few words for its row: "7 commits on no branch", "Rebase in progress".
    public var caption: String {
        switch self {
        case let .changes(count): count == 1 ? "1 uncommitted file" : "\(count) uncommitted files"
        case let .unsavedCommits(count): count == 1 ? "1 commit on no branch" : "\(count) commits on no branch"
        case let .inUse(name): "In use by \(name)"
        case .hibernated: "Has a sleeping agent"
        case .locked: "Locked in git"
        case .submodules: "Has submodules"
        case let .busy(operation): operation.prefix(1).uppercased() + operation.dropFirst() + " in progress"
        case .nested: "Has another repository inside"
        case .unchecked: "Git didn’t answer"
        case .unreadable: "Some folders can’t be read"
        case .untrackable: "On an unsupported disk"
        case let .tooBigToSave(bytes): "\(Format.size(bytes)) of uncommitted files"
        }
    }

    /// Why that keeps it where it is and what to do about it, in a sentence or two.
    public var reason: String {
        switch self {
        case .changes: "It has uncommitted files."
        case .unsavedCommits: "No branch has its commits, so they’d be lost with it. Create a branch first."
        case let .inUse(name): "\(name) is running in it. Quit that first."
        case .hibernated: "An agent that worked in it is asleep. Waking it brings the worktree back from the Trash."
        case .locked: "Someone locked it with git worktree lock. Unlock it first."
        case .submodules: "Its submodules have history or files that git keeps nowhere else. Push those and remove the submodules first."
        case let .busy(operation): "It’s in the middle of a \(operation). Finish or abort that first."
        case let .nested(path): "Another repository is inside it, at \(Format.path(path)). Move that out first."
        case .unchecked: "Git didn’t answer, so Corral can’t tell what’s in it."
        case .unreadable: "Corral isn’t allowed to read every folder in it, so it can’t tell what would go."
        case .untrackable: "Its disk doesn’t keep file IDs, so Corral couldn’t restore it from the Trash."
        case let .tooBigToSave(bytes):
            "It has \(Format.size(bytes)) of uncommitted files, too much to copy. Commit, ignore or delete them first."
        }
    }
}

/// What Corral can do about something that keeps a worktree where it is.
public enum WorktreeFix: Sendable, Hashable {
    /// Gives the commits no branch has one, or one each when they aren't in a line.
    case branch
    case unlock
    /// Asks git again.
    case check

    public enum Outcome: Sendable, Equatable {
        /// The branches made, none when there was nothing left to give one.
        case branched([String])
        case unlocked
        case checked
        case failed(String)
    }

    /// Does it, off the main thread. `check` has nothing to do here: looking again is the watcher's.
    public func apply(to worktree: LinkedWorktree) -> Outcome {
        switch self {
        case .branch:
            guard let made = WorktreeGit.branch(worktree) else { return .failed("Git couldn’t do it. Create one in a terminal instead.") }
            return .branched(made)
        case .unlock: return WorktreeGit.unlock(worktree) ? .unlocked : .failed("Git couldn’t unlock it. Try git worktree unlock in a terminal.")
        case .check: return .checked
        }
    }
}

extension Hold {
    /// What Corral can do about it, if anything.
    public var fix: WorktreeFix? {
        switch self {
        case .unsavedCommits: .branch
        case .locked: .unlock
        case .unchecked: .check
        default: nil
        }
    }
}

/// Where a worktree's commit stands against its repository's default branch.
public enum Landing: Codable, Sendable, Hashable {
    /// The commits made in it are all in the default branch (`into`, like "main" or
    /// "origin/main"): merged, rebased or squashed in.
    case landed(into: String)
    /// Nothing was ever committed in it: it's still on a commit `base` has. Any work in it is
    /// uncommitted.
    case empty(base: String)
    /// It has `commits` commits that `base` doesn't, and their changes aren't in it either.
    case open(commits: Int, base: String)
    /// The repository has no default branch Corral can find to compare it with.
    case noBase

    /// "main", for the remote's copy of it too: it's still main to whoever reads this.
    public static func short(_ base: String) -> String { base.hasPrefix("origin/") ? String(base.dropFirst("origin/".count)) : base }

    /// Everything committed in it is in the default branch.
    public var isDone: Bool {
        switch self {
        case .landed, .empty: true
        case .open, .noBase: false
        }
    }
}

/// Which part of the Disk tab an idle worktree is in.
public enum Tier: Int, Codable, Sendable, Comparable, CaseIterable {
    /// All its commits are in the default branch, nothing in it is uncommitted but files tools
    /// leave behind, no agent is asleep in it, nobody has touched it for a day, and nothing in it has changed since Corral
    /// looked.
    case finished
    /// Corral can move it and save what's in it, but someone may not be done with it.
    case unfinished
    /// Something keeps it where it is.
    case blocked

    /// How long a worktree goes unedited before it counts as done.
    public static let quiet: TimeInterval = 86_400

    public static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
}

/// A linked worktree with nothing running in it, what moving it to the Trash would free, and
/// whether Corral will.
public struct IdleWorktree: Codable, Sendable, Hashable, Identifiable {
    public var worktree: LinkedWorktree
    /// Nil until it's been measured.
    public var usage: DiskUsage?
    public var git: GitState?
    /// Where its commit stands against the default branch. Nil until git has answered.
    public var landing: Landing?
    /// What to know before it goes, and what keeps it where it is.
    public var holds: [Hold]
    /// Its files or its commit changed, or something ran in it, since Corral last looked inside:
    /// what it says about its work may be out of date until it's looked at again.
    public var isStale: Bool

    public var id: String { worktree.path }

    public init(worktree: LinkedWorktree, usage: DiskUsage?, git: GitState?, landing: Landing? = nil, holds: [Hold] = [], isStale: Bool = false) {
        self.worktree = worktree
        self.usage = usage
        self.git = git
        self.landing = landing
        self.holds = holds
        self.isStale = isStale
    }

    /// Measured, checked with git, and nothing keeps it.
    public var canTrash: Bool { !holds.contains(where: \.keepsIt) && usage != nil && git?.answered == true }

    /// Uncommitted changes that cleaning it up saves a copy of first; 0 when there are none.
    public var saves: Int { git?.changes ?? 0 }

    /// When someone last worked in it, as far as its files say.
    public var lastTouched: Date? { [usage?.lastEdited, git?.lastChanged].compactMap { $0 }.max() }

    /// Files in it that aren't committed, not counting ones tools leave behind. 0 when git hasn't
    /// said.
    public var uncommitted: Int { git?.work == 0 ? 0 : saves }

    /// What isn't in the main branch yet, or else what keeps it where it is: "3 commits not in
    /// main", "Rebase in progress". Nil when it's finished, and while Corral is still looking.
    public func reason(now: Date = Date()) -> String? {
        if let hold = holds.first(where: \.keepsIt) { return hold.caption }
        guard canTrash else { return nil }
        if isStale { return "Changed recently" }
        let files = uncommitted == 1 ? "1 uncommitted file" : "\(uncommitted) uncommitted files"
        switch landing {
        case let .open(commits, base):
            let commits = commits == 1 ? "1 commit" : "\(commits) commits"
            let both = uncommitted == 0 ? commits : commits + " and " + (uncommitted == 1 ? "1 file" : "\(uncommitted) files")
            return "\(both) not in \(Landing.short(base))"
        case _ where uncommitted > 0: return files
        case .noBase: return "No main branch"
        case nil: return "Not compared with main yet"
        case _ where holds.contains(.hibernated): return Hold.hibernated.caption
        case .landed, .empty: return tier(now: now) == .finished ? nil : lastTouched.map { "Edited " + Format.ago(now.timeIntervalSince($0)) }
        }
    }

    public func tier(now: Date = Date()) -> Tier {
        guard canTrash else { return .blocked }
        guard !isStale, landing?.isDone == true, git?.work == 0, !holds.contains(.hibernated) else { return .unfinished }
        if let touched = lastTouched, now.timeIntervalSince(touched) < Tier.quiet { return .unfinished }
        return .finished
    }
}

/// The idle worktrees the panel lists, biggest first.
public struct DiskReport: Codable, Sendable, Hashable {
    /// How far the first measurement has got, until every worktree has a size.
    public struct Progress: Codable, Sendable, Hashable {
        public var done: Int
        public var total: Int

        public init(done: Int, total: Int) {
            self.done = done
            self.total = total
        }
    }

    public var worktrees: [IdleWorktree]
    public var progress: Progress?

    public init(worktrees: [IdleWorktree], progress: Progress? = nil) {
        self.worktrees = worktrees
        self.progress = progress
    }

    /// The ones Corral can move to the Trash, saving their changes first.
    public var movable: [IdleWorktree] { worktrees.filter(\.canTrash) }

    /// What moving them all would free.
    public var freeable: UInt64 { Self.freeable(movable) }

    public static func freeable(_ items: [IdleWorktree]) -> UInt64 { items.reduce(0) { $0 + ($1.usage?.freeable ?? 0) } }
}

public enum IdleWorktrees {
    /// Processes other than Corral and what it runs: its own git commands work inside the
    /// worktrees they look at.
    public static func foreign(_ processes: [ProcessRecord]) -> [ProcessRecord] {
        var own: Set<Int32> = [getpid()]
        var grew = true
        while grew {
            grew = false
            for process in processes where !own.contains(process.pid) && own.contains(process.ppid) {
                own.insert(process.pid)
                grew = true
            }
        }
        return processes.filter { !own.contains($0.pid) }
    }

    /// The worktrees nothing in the snapshot runs in, with what holds each one.
    public static func report(
        _ worktrees: [LinkedWorktree], measured: [String: WorktreeStore.Measured], running: Set<String>,
        processes: [ProcessRecord], hibernated: [HibernationRecord], landings: [String: Landing] = [:],
        stale: Set<String> = [], progress: DiskReport.Progress? = nil
    ) -> DiskReport {
        let occupied = Occupied(foreign(processes), hibernated)
        // Biggest first, then the ones not measured yet, each by name.
        let sorted = worktrees.filter { !$0.isAmong(running) }
            .map { (worktree: $0, size: measured[$0.path]?.usage.freeable) }
            .sorted { a, b in
                if a.size == b.size { return a.worktree.name < b.worktree.name }
                guard let left = a.size, let right = b.size else { return a.size != nil }
                return left > right
            }
            .map { worktree, _ in
                let entry = measured[worktree.path]
                return IdleWorktree(
                    worktree: worktree, usage: entry?.usage, git: entry?.git, landing: landings[worktree.path],
                    holds: holds(worktree, usage: entry?.usage, git: entry?.git, occupied: occupied),
                    isStale: stale.contains(worktree.path)
                )
            }
        return DiskReport(worktrees: sorted, progress: progress)
    }

    /// What's running and hibernated, by the folder it's in and every folder above that, so
    /// asking who's in a worktree is one lookup however many processes there are.
    struct Occupied {
        private let processes: [ProcessRecord]
        /// Where the first process listed in each folder is in the list.
        private var first: [String: Int] = [:]
        private var hibernated = Set<String>()

        init(_ processes: [ProcessRecord], _ hibernated: [HibernationRecord]) {
            self.processes = processes
            for (index, process) in processes.enumerated() {
                // Git's file-watching daemon quits by itself when its worktree goes.
                guard let folder = process.cwd, first[folder] == nil, !process.args.contains("fsmonitor--daemon") else { continue }
                first[folder] = index
                // Once a folder is in, so is everything above it.
                Self.eachParent(of: folder) { parent in
                    guard first[parent] == nil else { return false }
                    first[parent] = index
                    return true
                }
            }
            for record in hibernated where self.hibernated.insert(record.cwd).inserted {
                Self.eachParent(of: record.cwd) { self.hibernated.insert($0).inserted }
            }
        }

        /// The process working in this folder or below it, if any.
        func process(in folder: String) -> ProcessRecord? { first[folder].map { processes[$0] } }

        func hasHibernated(in folder: String) -> Bool { hibernated.contains(folder) }

        private static func eachParent(of folder: String, _ visit: (String) -> Bool) {
            var rest = folder[...]
            while let slash = rest.lastIndex(of: "/"), slash != rest.startIndex {
                rest = rest[..<slash]
                guard visit(String(rest)) else { return }
            }
        }
    }

    /// Everything that keeps a worktree where it is. Git's answer counts only once it has one.
    public static func holds(
        _ worktree: LinkedWorktree, usage: DiskUsage?, git: GitState?, processes: [ProcessRecord], hibernated: [HibernationRecord],
        running: [String: String] = [:]
    ) -> [Hold] {
        holds(worktree, usage: usage, git: git, occupied: Occupied(processes, hibernated), running: running)
    }

    static func holds(
        _ worktree: LinkedWorktree, usage: DiskUsage?, git: GitState?, occupied: Occupied, running: [String: String] = [:]
    ) -> [Hold] {
        var holds: [Hold] = []
        if let what = worktree.places.lazy.compactMap({ running[$0] }).first { holds.append(.inUse(what)) }
        if let git {
            if !git.answered || git.hasUnknownChanges { holds.append(.unchecked) }
            if let changes = git.changes, changes > 0 { holds.append(.changes(changes)) }
            if let commits = git.unsavedCommits, commits > 0 { holds.append(.unsavedCommits(commits)) }
            if let bytes = git.changedBytes, bytes > GitState.saveLimit { holds.append(.tooBigToSave(bytes)) }
        }
        if let process = worktree.places.lazy.compactMap({ occupied.process(in: $0) }).first { holds.append(.inUse(process.executable)) }
        if worktree.places.contains(where: occupied.hasHibernated) { holds.append(.hibernated) }
        if worktree.locked { holds.append(.locked) }
        if worktree.hasSubmodules || git?.hasSubmoduleFiles == true { holds.append(.submodules) }
        if let operation = worktree.operation { holds.append(.busy(operation)) }
        if let nested = usage?.nested.first { holds.append(.nested(nested)) }
        if usage?.incomplete == true { holds.append(.unreadable) }
        if usage?.keepsIDs == false { holds.append(.untrackable) }
        return holds
    }
}
