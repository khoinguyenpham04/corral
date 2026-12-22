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

    public var id: String { path }

    /// What to call it everywhere: its session's title, or its folder's name.
    public var label: String { title ?? name }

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
        if isDirectory(repoPath + "/worktrees"), access(repoPath + "/HEAD", F_OK) == 0 { return repoPath }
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
                let admin = list + "/" + id
                guard let pointer = read(admin + "/gitdir"), !pointer.isEmpty else { continue }
                let gitFile = Paths.normalize(pointer.hasPrefix("/") ? pointer : admin + "/" + pointer)
                let root = Paths.parent(gitFile)
                // A folder that's gone, or that moved and now belongs to another entry, isn't this one.
                guard !seen.contains(root), adminDir(ofGitFile: gitFile).map({ same($0, admin) }) == true else { continue }
                seen.insert(root)
                let head = read(admin + "/HEAD") ?? ""
                // A reftable repository's HEAD file is a stub; its branch shows once git is asked.
                let named = head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst("ref: refs/heads/".count)) : nil
                let branch = named == ".invalid" ? nil : named
                let info = WorktreeInfo(root: root, gitDir: admin, repoRoot: repoPath, kind: .worktree, branch: branch)
                found.append(LinkedWorktree(
                    path: root, adminDir: admin, repoPath: repoPath, repoName: info.repoName, name: info.displayName, branch: branch,
                    detached: !head.hasPrefix("ref:"), locked: access(admin + "/locked", F_OK) == 0,
                    hasSubmodules: isDirectory(admin + "/modules"), operation: operation(inAdmin: admin), manager: info.manager
                ))
            }
        }
        return found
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
        return markers.first { access(admin + "/" + $0.0, F_OK) == 0 }?.1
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

/// Why Corral won't move a worktree to the Trash.
public enum Hold: Codable, Sendable, Hashable {
    case changes(Int)
    case unsavedCommits(Int)
    /// A process is working in it: a shell, an editor's terminal, a server.
    case inUse(String)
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

    /// Uncommitted changes don't keep a worktree: a copy of them is saved right before it moves.
    /// Everything else does.
    public var isSaveable: Bool {
        if case .changes = self { return true }
        return false
    }

    /// A word or two for the panel's one-line rows: "4 changes", "Rebasing".
    public var label: String {
        switch self {
        case let .changes(count): count == 1 ? "1 change" : "\(count) changes"
        case let .unsavedCommits(count): count == 1 ? "1 commit off-branch" : "\(count) commits off-branch"
        case .inUse: "In use"
        case .hibernated: "Hibernated"
        case .locked: "Locked"
        case .submodules: "Submodules"
        case let .busy(operation):
            ["rebase": "Rebasing", "merge": "Merging", "cherry-pick": "Cherry-picking", "revert": "Reverting", "bisect": "Bisecting"][operation] ?? "Busy"
        case .nested: "Nested repo"
        case .unchecked: "Unchecked"
        case .unreadable: "Can't read all"
        case .untrackable: "Other disk"
        case .tooBigToSave: "Big changes"
        }
    }

    /// "4 uncommitted changes", for `corral disk` and tooltips.
    public var caption: String {
        switch self {
        case let .changes(count): count == 1 ? "1 uncommitted change" : "\(count) uncommitted changes"
        case let .unsavedCommits(count): count == 1 ? "1 commit on no branch" : "\(count) commits on no branch"
        case let .inUse(name): "In use by \(name)"
        case .hibernated: "Has a hibernated session"
        case .locked: "Locked in git"
        case .submodules: "Has submodules"
        case let .busy(operation): operation.prefix(1).uppercased() + operation.dropFirst() + " in progress"
        case .nested: "Holds another checkout"
        case .unchecked: "Git didn't answer"
        case .unreadable: "Some folders can't be read"
        case .untrackable: "On a disk Corral can't track"
        case let .tooBigToSave(bytes): "\(Format.bytes(bytes)) of uncommitted files"
        }
    }

    /// Why that keeps it where it is, for tooltips and toasts.
    public var reason: String {
        switch self {
        case .changes: "It has changes that aren't committed."
        case .unsavedCommits: "Its commits aren't on any branch, so they'd be lost. Make a branch for them first."
        case let .inUse(name): "\(name) is working in it."
        case .hibernated: "A hibernated session belongs to it. Wake it, or remove it from Hibernated, first."
        case .locked: "It's locked with git worktree lock."
        case .submodules: "Its submodules' history lives in git's entry for it, which would go with it. git worktree remove refuses these too."
        case let .busy(operation): "It's in the middle of a \(operation). Finish or abort it first."
        case let .nested(path): "It holds another checkout, \(Format.path(path)), which would go with it."
        case .unchecked: "Git didn't answer, so Corral can't tell whether it holds unsaved work."
        case .unreadable: "Corral can't read every folder inside it, so it can't tell what else would go with it."
        case .untrackable: "Its disk doesn't keep file IDs, so Corral couldn't find it in the Trash to put it back."
        case let .tooBigToSave(bytes):
            "It has \(Format.bytes(bytes)) of changed and new files. Keeping a copy would take back much of what moving it frees: commit, ignore or delete them first."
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

    /// Everything committed in it is in the default branch.
    public var isDone: Bool {
        switch self {
        case .landed, .empty: true
        case .open, .noBase: false
        }
    }
}

/// How the Disk tab sorts idle worktrees.
public enum Tier: Int, Codable, Sendable, Comparable, CaseIterable {
    /// Finished: all its commits are in the default branch, nothing in it is uncommitted but
    /// files tools leave behind, nobody has touched it for a day, and nothing in it has changed
    /// since Corral looked.
    case ready
    /// Corral can move it and save what's in it, but it may not be finished.
    case review
    /// Something keeps it where it is.
    case keep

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
    /// Where its commit stands against the default branch. Nil until git has been asked, or
    /// when there's no default branch to compare with.
    public var landing: Landing?
    /// Why it stays where it is. Empty when moving it to the Trash loses nothing; only
    /// saveable holds (uncommitted changes) when it loses nothing once they're saved.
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

    /// Measured, checked with git, and nothing holds it that saving its changes doesn't settle.
    public var canTrash: Bool { holds.allSatisfy(\.isSaveable) && usage != nil && git?.answered == true }

    /// Uncommitted changes that cleaning it up saves a copy of first; 0 when there are none.
    public var saves: Int { git?.changes ?? 0 }

    /// When someone last worked in it, as far as its files say.
    public var lastTouched: Date? { [usage?.lastEdited, git?.lastChanged].compactMap { $0 }.max() }

    public func tier(now: Date = Date()) -> Tier {
        guard canTrash else { return .keep }
        guard !isStale, landing?.isDone == true, git?.work == 0 else { return .review }
        if let touched = lastTouched, now.timeIntervalSince(touched) < Tier.quiet { return .review }
        return .ready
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

    /// What they'd all free, held or not: what idle worktrees take.
    public var freeable: UInt64 { Self.freeable(worktrees) }

    public static func freeable(_ items: [IdleWorktree]) -> UInt64 { items.reduce(0) { $0 + ($1.usage?.freeable ?? 0) } }

    /// The ones Corral will move to the Trash, saving their changes first.
    public var safe: [IdleWorktree] { worktrees.filter(\.canTrash) }

    /// The ones Clean Up takes.
    public func ready(now: Date = Date()) -> [IdleWorktree] { worktrees.filter { $0.tier(now: now) == .ready } }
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
        let processes = foreign(processes)
        let items = worktrees.filter { !running.contains($0.path) }.map { worktree in
            let entry = measured[worktree.path]
            return IdleWorktree(
                worktree: worktree, usage: entry?.usage, git: entry?.git, landing: landings[worktree.path],
                holds: holds(worktree, usage: entry?.usage, git: entry?.git, processes: processes, hibernated: hibernated),
                isStale: stale.contains(worktree.path)
            )
        }
        let sorted = items.sorted { a, b in
            switch (a.usage, b.usage) {
            case let (left?, right?): left.freeable != right.freeable ? left.freeable > right.freeable : a.worktree.name < b.worktree.name
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.worktree.name < b.worktree.name
            }
        }
        return DiskReport(worktrees: sorted, progress: progress)
    }

    /// Everything that keeps a worktree where it is. Git's answer counts only once it has one.
    public static func holds(
        _ worktree: LinkedWorktree, usage: DiskUsage?, git: GitState?, processes: [ProcessRecord], hibernated: [HibernationRecord],
        running: [String: String] = [:]
    ) -> [Hold] {
        var holds: [Hold] = []
        if let what = running[worktree.path] { holds.append(.inUse(what)) }
        if let git {
            if !git.answered { holds.append(.unchecked) }
            if let changes = git.changes, changes > 0 { holds.append(.changes(changes)) }
            if let commits = git.unsavedCommits, commits > 0 { holds.append(.unsavedCommits(commits)) }
            if let bytes = git.changedBytes, bytes > GitState.saveLimit { holds.append(.tooBigToSave(bytes)) }
        }
        // Git's file-watching daemon quits by itself when its worktree goes.
        if let process = processes.first(where: { ($0.cwd.map { Paths.contains(worktree.path, $0) } ?? false) && !$0.args.contains("fsmonitor--daemon") }) {
            holds.append(.inUse(process.executable))
        }
        if hibernated.contains(where: { Paths.contains(worktree.path, $0.cwd) }) { holds.append(.hibernated) }
        if worktree.locked { holds.append(.locked) }
        if worktree.hasSubmodules { holds.append(.submodules) }
        if let operation = worktree.operation { holds.append(.busy(operation)) }
        if let nested = usage?.nested.first { holds.append(.nested(nested)) }
        if usage?.incomplete == true { holds.append(.unreadable) }
        if usage?.keepsIDs == false { holds.append(.untrackable) }
        return holds
    }
}
