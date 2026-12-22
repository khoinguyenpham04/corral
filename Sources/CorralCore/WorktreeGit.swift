import Darwin
import Foundation

/// What git says about a worktree's work.
public struct GitState: Codable, Sendable, Hashable {
    /// Files changed, staged, or new and not ignored, counting edits git status hides
    /// (assume-unchanged and skip-worktree files). Nil when git didn't answer.
    public var changes: Int?
    /// Commits on no branch, tag or remote that only this worktree knows: its detached HEAD's,
    /// and ones a detached HEAD left behind when it moved on. A branch keeps its commits when
    /// its worktree goes.
    public var unsavedCommits: Int?
    /// The first few changed paths, relative to the worktree, so a row can say what saving keeps.
    public var changedFiles: [String]?
    /// Of the changes, the ones that are someone's work: all but the files agents and tools
    /// leave behind, like .claude/launch.json. Nil when it hasn't been worked out.
    public var work: Int?
    /// When the newest of its changed files was modified, dot-folders and build folders included.
    public var lastChanged: Date?
    /// What its changed and new files take, which saving them copies.
    public var changedBytes: UInt64?
    public var checkedAt: Date

    /// The most changed and new files Corral saves for one worktree: past that, the copy would
    /// take back much of what moving it frees.
    public static let saveLimit: UInt64 = 100 << 20

    public init(
        changes: Int?, unsavedCommits: Int?, changedFiles: [String]? = nil, work: Int? = nil, lastChanged: Date? = nil,
        changedBytes: UInt64? = nil, checkedAt: Date
    ) {
        self.changes = changes
        self.unsavedCommits = unsavedCommits
        self.changedFiles = changedFiles
        self.work = work
        self.lastChanged = lastChanged
        self.changedBytes = changedBytes
        self.checkedAt = checkedAt
    }

    public var answered: Bool { changes != nil && unsavedCommits != nil }
}

enum WorktreeGit {
    /// One uncommitted change: what the review shows, what makes a worktree unfinished, and what
    /// a clean-up saves, all from this one list.
    struct Change: Hashable, Sendable {
        /// Relative to the worktree. For a rename, the new path.
        var path: String
        /// Not tracked by git yet.
        var isNew: Bool
        /// Gone from the worktree.
        var isDeleted: Bool
        /// Some of it is staged.
        var isStaged: Bool
    }

    /// Everything uncommitted in a worktree, new files one by one. Nil when git didn't answer.
    static func changes(of worktree: LinkedWorktree) -> [Change]? {
        guard let git = Subprocess.git, let status = Subprocess.run(
            git, ["-C", worktree.path, "-c", "core.fsmonitor=false", "status", "--porcelain", "-z", "--no-renames", "--untracked-files=all", "--ignore-submodules=none"],
            timeout: 30
        ) else { return nil }
        return status.utf8.split(separator: 0).compactMap { field in
            guard field.count > 3 else { return nil }
            let bytes = Array(field)
            let (index, tree) = (bytes[0], bytes[1])
            let isNew = index == UInt8(ascii: "?")
            return Change(
                path: String(decoding: bytes.dropFirst(3), as: UTF8.self), isNew: isNew,
                isDeleted: tree == UInt8(ascii: "D") || (index == UInt8(ascii: "D") && tree == UInt8(ascii: " ")),
                isStaged: !isNew && index != UInt8(ascii: " ")
            )
        }
    }

    static func state(of worktree: LinkedWorktree, now: Date = Date()) -> GitState {
        guard let git = Subprocess.git else { return GitState(changes: nil, unsavedCommits: nil, checkedAt: now) }
        // With core.fsmonitor on, anything that reads the index starts a file-watching daemon
        // in the worktree, and Corral looks at a hundred of them.
        let run: (String, [String]) -> String? = { directory, arguments in
            Subprocess.run(git, ["-C", directory, "-c", "core.fsmonitor=false"] + arguments, timeout: 30)
        }
        let path = worktree.path
        let status = run(path, ["status", "--porcelain", "-z", "--untracked-files=normal", "--ignore-submodules=none"])
        let files = run(path, ["ls-files", "-v", "-z"])
        var changes: Int?
        var changed: [String]?
        var work: Int?
        var bytes: UInt64?
        if let status, let files {
            let paths = changedPaths(inPorcelain: status)
            changes = paths.count + hiddenEdits(inLsFiles: files, root: path)
            changed = Array(paths.prefix(20))
            work = changes
            bytes = 0
        }
        return GitState(
            changes: changes, unsavedCommits: unsavedCommits(at: ["-C", path], repoPath: worktree.repoPath, git: git), changedFiles: changed,
            work: work, changedBytes: bytes, checkedAt: now
        )
    }

    /// Commits only a worktree's entry keeps: its HEAD, everything HEAD's log still has (a
    /// detached HEAD that was reset, amended or moved on), and refs of its own (refs/worktree,
    /// a bisect, a rebase's rewritten commits). A rebase's own steps don't count: they're the
    /// copies it makes on the way, and the result is on the branch. Counted against everything
    /// that outlasts the entry, branches, tags, remotes and their logs, as the main checkout
    /// sees them without this worktree's. `location` is `-C <worktree>` or `--git-dir=<entry>`.
    /// Asked whether HEAD is detached or not, since it may have moved since Corral looked. Nil
    /// when git didn't answer.
    static func unsavedCommits(at location: [String], repoPath: String, git: String) -> Int? {
        func run(_ place: [String], _ arguments: [String], input: String? = nil) -> String? {
            Subprocess.run(git, place + ["-c", "core.fsmonitor=false"] + arguments, input: input, timeout: 30)
        }
        guard let head = run(location, ["rev-parse", "--verify", "HEAD"]),
              let log = run(location, ["reflog", "show", "--format=%H %gs", "HEAD"]),
              let refs = run(location, ["for-each-ref", "--format=%(objectname)", "refs/worktree", "refs/bisect", "refs/rewritten"])
        else { return nil }
        let commits = Set(([head, refs].joined(separator: "\n").split(separator: "\n").map(String.init) + logged(inReflog: log)).filter(isCommitID))
        let count = run(
            ["-C", repoPath],
            ["rev-list", "--count", "--ignore-missing", "--stdin", "--not", "--branches", "--remotes", "--tags", "--single-worktree", "--reflog"],
            input: commits.sorted().joined(separator: "\n") + "\n"
        )
        return count.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The commits HEAD's log (newest first, as `%H %gs`) holds on to: every entry's commit,
    /// and every commit a checkout moved away from, except a rebase's own steps before its
    /// last. Those are copies on the way to its result, superseded by it (the steps a squash
    /// folds away); the last entry of each rebase, its result, does count, so a rebase of a
    /// detached HEAD that was then left behind is caught.
    static func logged(inReflog output: String) -> [String] {
        var commits: [String] = []
        var inRebase = false
        for line in output.split(separator: "\n") {
            guard let space = line.firstIndex(of: " ") else { continue }
            let commit = String(line[..<space])
            let subject = line[line.index(after: space)...]
            if subject.hasPrefix("rebase") {
                // Newest first: the first step of a rebase seen is its last.
                if !inRebase { commits.append(commit) }
                // Its "(start)" step, seen last, closes it; anything older is another run.
                inRebase = !subject.prefix { $0 != ":" }.contains("(start)")
            } else {
                inRebase = false
                commits.append(commit)
            }
            if subject.hasPrefix("checkout: moving from "), let from = subject.dropFirst("checkout: moving from ".count).split(separator: " ").first {
                commits.append(String(from))
            }
        }
        return commits
    }

    static func isCommitID(_ text: String) -> Bool {
        [40, 64].contains(text.count) && text.allSatisfy(\.isHexDigit)
    }

    /// The changed paths in `git status --porcelain -z`, one per entry, with the two-letter
    /// status and its space taken off. A rename or copy is listed by its new path; the old one
    /// that follows it is skipped.
    static func changedPaths(inPorcelain output: String) -> [String] {
        var paths: [String] = []
        var fields = output.utf8.split(separator: 0).makeIterator()
        while let field = fields.next() {
            guard field.count > 3 else { continue }
            paths.append(String(decoding: field.dropFirst(3), as: UTF8.self))
            if field.prefix(2).contains(where: { $0 == UInt8(ascii: "R") || $0 == UInt8(ascii: "C") }) { _ = fields.next() }
        }
        return paths
    }

    /// Files git status keeps quiet about, from `git ls-files -v -z`: assume-unchanged ones
    /// (a lowercase tag) and skip-worktree ones ("S") that are on disk, where they can hold
    /// local edits. Outside a sparse checkout's cone they aren't.
    static func hiddenEdits(inLsFiles output: String, root: String) -> Int {
        output.split(separator: "\0").filter { entry in
            guard entry.count > 2, let tag = entry.first else { return false }
            if tag.isLowercase { return true }
            return tag == "S" && access(root + "/" + entry.dropFirst(2), F_OK) == 0
        }.count
    }
}
