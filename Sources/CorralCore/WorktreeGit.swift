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
    /// When the newest of its changed files was modified, dot-folders and build folders
    /// included; for a deleted file, when the folder it was in last changed.
    public var lastChanged: Date?
    /// What its changed and new files take, which saving them copies. Nil when one of them
    /// couldn't be looked at.
    public var changedBytes: UInt64?
    /// A submodule that was never set up has files in its folder. Git status doesn't mention
    /// them, so nobody would know they went.
    public var hasSubmoduleFiles: Bool?
    /// The commit it was on when git was asked.
    public var head: String?
    /// When its folder and git's files for it had last changed when git was asked, to tell
    /// without asking whether to ask again.
    public var signature: String?
    /// When Corral began asking.
    public var checkedAt: Date

    /// The most changed and new files Corral saves for one worktree: past that, the copy would
    /// take back much of what moving it frees.
    public static let saveLimit: UInt64 = 100 << 20

    public init(
        changes: Int?, unsavedCommits: Int?, changedFiles: [String]? = nil, work: Int? = nil, lastChanged: Date? = nil,
        changedBytes: UInt64? = nil, hasSubmoduleFiles: Bool? = nil, head: String? = nil, signature: String? = nil, checkedAt: Date
    ) {
        self.changes = changes
        self.unsavedCommits = unsavedCommits
        self.changedFiles = changedFiles
        self.work = work
        self.lastChanged = lastChanged
        self.changedBytes = changedBytes
        self.hasSubmoduleFiles = hasSubmoduleFiles
        self.head = head
        self.signature = signature
        self.checkedAt = checkedAt
    }

    public var answered: Bool { changes != nil && unsavedCommits != nil }

    /// It has changes, but they couldn't be sized or dated, so saving them isn't safe to promise.
    var hasUnknownChanges: Bool { (changes ?? 0) > 0 && changedBytes == nil }

    /// An older Corral asked: it didn't tell work from what tools leave behind.
    var isFromOlderCorral: Bool { changes != nil && work == nil }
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

    /// Everything uncommitted in a worktree, new files one by one, including edits git status
    /// hides: files marked assume-unchanged or skip-worktree that differ from what git has.
    /// Nil when git didn't answer.
    static func changes(of worktree: LinkedWorktree) -> [Change]? {
        listing(of: worktree).flatMap { changes(of: worktree, in: $0) }
    }

    private static func run(_ path: String, _ arguments: [String], input: String? = nil, index: String? = nil) -> String? {
        guard let git = Subprocess.git else { return nil }
        // With core.fsmonitor on, anything that reads the index starts a file-watching daemon
        // in the worktree, and Corral looks at a hundred of them. A split index would leave
        // its shared half in the repository.
        return Subprocess.run(
            git, ["-C", path, "-c", "core.fsmonitor=false", "-c", "core.splitIndex=false"] + arguments, input: input,
            environment: index.map { ["GIT_INDEX_FILE": $0] } ?? [:], timeout: 30
        )
    }

    /// The files in an index that need a closer look than git status gives them.
    struct Listing: Equatable {
        /// Marked assume-unchanged, so git status doesn't look at them.
        var assumedUnchanged: [String] = []
        /// Marked skip-worktree, whether or not they're on disk.
        var skipped: [String] = []
        /// Submodules' folders.
        var submodules: [String] = []
    }

    /// Reads a worktree's index. Nil when git didn't answer.
    static func listing(of worktree: LinkedWorktree) -> Listing? {
        run(worktree.path, ["ls-files", "-v", "--stage", "-z"]).map(listing(inLsFiles:))
    }

    /// Reads `git ls-files -v --stage -z`: a tag, the mode, the object and the stage, a tab,
    /// and the path. A lowercase tag is assume-unchanged, an S skip-worktree, an s both.
    static func listing(inLsFiles output: String) -> Listing {
        var listing = Listing()
        for entry in output.utf8.split(separator: 0) {
            guard let tag = entry.first else { continue }
            let assumed = tag >= UInt8(ascii: "a") && tag <= UInt8(ascii: "z")
            let skipped = tag == UInt8(ascii: "S") || tag == UInt8(ascii: "s")
            let isSubmodule = entry.dropFirst(2).starts(with: "160000 ".utf8)
            guard assumed || skipped || isSubmodule, let tab = entry.firstIndex(of: UInt8(ascii: "\t")) else { continue }
            let path = String(decoding: entry[entry.index(after: tab)...], as: UTF8.self)
            if assumed { listing.assumedUnchanged.append(path) }
            if skipped { listing.skipped.append(path) }
            if isSubmodule { listing.submodules.append(path) }
        }
        return listing
    }

    private static func changes(of worktree: LinkedWorktree, in listing: Listing) -> [Change]? {
        let path = worktree.path
        let status = ["status", "--porcelain", "-z", "--no-renames", "--untracked-files=all", "--ignore-submodules=none"]
        // A skip-worktree file that isn't on disk is outside a sparse checkout, not deleted.
        let skipped = Set(listing.skipped.filter { !isOnDisk(path + "/" + $0) })
        let assumed = listing.assumedUnchanged.filter { !skipped.contains($0) }
        let hidden = listing.skipped.filter { !skipped.contains($0) }
        guard !assumed.isEmpty || !hidden.isEmpty else { return run(path, status).map(changes(inPorcelain:)) }
        // Git compares those files too in a copy of the index without the marks. The index
        // itself is only read.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("corral-index-" + UUID().uuidString).path
        guard (try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: false)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let index = scratch + "/index"
        guard (try? FileManager.default.copyItem(atPath: worktree.adminDir + "/index", toPath: index)) != nil else { return nil }
        for (flag, files) in [("--no-assume-unchanged", assumed), ("--no-skip-worktree", hidden)] where !files.isEmpty {
            guard run(path, ["update-index", flag, "-z", "--stdin"], input: files.joined(separator: "\0") + "\0", index: index) != nil else { return nil }
        }
        return run(path, status, index: index).map(changes(inPorcelain:))
    }

    /// Reads `git status --porcelain -z --no-renames`: two letters, a space and a path each.
    static func changes(inPorcelain output: String) -> [Change] {
        output.utf8.split(separator: 0).compactMap { field in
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

    /// Asks git about a worktree: what's uncommitted, how much of that is work, and commits
    /// only it keeps. What can't be worked out is nil, never a guess.
    static func state(of worktree: LinkedWorktree, now: Date = Date()) -> GitState {
        // Taken before git is asked, so a change made meanwhile shows as one.
        let signature = signature(of: worktree)
        guard let git = Subprocess.git else { return GitState(changes: nil, unsavedCommits: nil, signature: signature, checkedAt: now) }
        let listing = listing(of: worktree)
        let changes = listing.flatMap { self.changes(of: worktree, in: $0) }
        let measured = changes.flatMap { measure($0, in: worktree.path) }
        let commits = commits(at: ["-C", worktree.path], repoPath: worktree.repoPath, git: git)
        return GitState(
            changes: changes?.count, unsavedCommits: commits?.unsaved, changedFiles: changes.map { $0.prefix(20).map(\.path) },
            work: changes?.count { !isLeftover($0, in: worktree.path) }, lastChanged: measured?.newest, changedBytes: measured?.bytes,
            hasSubmoduleFiles: listing?.submodules.contains { holdsFiles(worktree.path + "/" + $0) }, head: commits?.head,
            signature: signature, checkedAt: now
        )
    }

    /// Whether a change is a file agents and tools leave behind rather than someone's work:
    /// launch and permission settings Claude writes, Finder's .DS_Store, and a link to another
    /// checkout's node_modules. Only while git doesn't track it: editing a tracked one is work.
    static func isLeftover(_ change: Change, in root: String) -> Bool {
        guard change.isNew else { return false }
        if change.path == ".claude/launch.json" || change.path == ".claude/settings.local.json" { return true }
        switch Paths.name(change.path) {
        case ".DS_Store": return true
        case "node_modules": return kind(root + "/" + change.path) == S_IFLNK
        default: return false
        }
    }

    /// The total size of the changed files and when the newest was modified. A deleted file
    /// has neither, so the folder it was in says when. Nil when a file that should be there
    /// can't be looked at.
    static func measure(_ changes: [Change], in root: String) -> (bytes: UInt64, newest: Date?)? {
        var bytes: UInt64 = 0
        var newest: Date?
        func note(_ status: stat) {
            let time = status.st_mtimespec
            let date = Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9)
            newest = max(newest ?? date, date)
        }
        for change in changes {
            var status = stat()
            if lstat(root + "/" + change.path, &status) == 0 {
                if status.st_mode & S_IFMT != S_IFDIR { bytes += UInt64(max(0, status.st_size)) }
                note(status)
                continue
            }
            // Staged and then deleted is one change with nothing on disk.
            guard change.isDeleted, errno == ENOENT || errno == ENOTDIR else { return nil }
            var folder = Paths.parent(change.path)
            while folder != "/", folder.contains("/"), !WorktreeCatalog.isDirectory(root + "/" + folder) { folder = Paths.parent(folder) }
            let place = WorktreeCatalog.isDirectory(root + "/" + folder) ? root + "/" + folder : root
            guard lstat(place, &status) == 0 else { return nil }
            note(status)
        }
        return (bytes, newest)
    }

    /// When the worktree's folder and git's HEAD, index and log of HEAD for it last changed.
    static func signature(of worktree: LinkedWorktree) -> String {
        signature([worktree.path] + ["/HEAD", "/index", "/logs/HEAD"].map { worktree.adminDir + $0 })
    }

    static func signature(_ paths: [String]) -> String {
        paths.map { path in
            var status = stat()
            guard stat(path, &status) == 0 else { return "-" }
            return "\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)"
        }.joined(separator: ":")
    }

    private static func isOnDisk(_ path: String) -> Bool { kind(path) != nil }

    /// What's at a path, not following a symlink; nil when there's nothing.
    private static func kind(_ path: String) -> mode_t? {
        var status = stat()
        return lstat(path, &status) == 0 ? status.st_mode & S_IFMT : nil
    }

    /// Whether a submodule's folder has anything in it. One that can't be read counts as yes.
    private static func holdsFiles(_ folder: String) -> Bool {
        guard kind(folder) == S_IFDIR else { return kind(folder) != nil }
        return (try? FileManager.default.contentsOfDirectory(atPath: folder))?.isEmpty != true
    }

    /// Commits only a worktree's entry keeps: its HEAD, everything HEAD's log still has (a
    /// detached HEAD that was reset, amended or moved on), and refs of its own (refs/worktree,
    /// a bisect, a rebase's rewritten commits). A rebase's own steps don't count: they're the
    /// copies it makes on the way, and the result is on the branch. Counted against everything
    /// that outlasts the entry, as the main checkout sees it without this worktree's: branches,
    /// tags and remotes, and for commits HEAD has left, their logs too. `location` is `-C <worktree>` or `--git-dir=<entry>`.
    /// Asked whether HEAD is detached or not, since it may have moved since Corral looked. Nil
    /// when git didn't answer.
    static func unsavedCommits(at location: [String], repoPath: String, git: String) -> Int? {
        commits(at: location, repoPath: repoPath, git: git)?.unsaved
    }

    /// The commits a worktree's entry holds on to.
    private struct Held {
        /// The commit HEAD is on.
        var head: String
        /// That, and refs of its own.
        var current: Set<String>
        /// Those, and everything in HEAD's log.
        var all: Set<String>
    }

    private static func held(at location: [String], git: String) -> Held? {
        func run(_ arguments: [String]) -> String? { self.run(git, location, arguments) }
        guard let head = run(["rev-parse", "--verify", "HEAD"]),
              let log = run(["reflog", "show", "--format=%H %gs", "HEAD"]),
              let refs = run(["for-each-ref", "--format=%(objectname)", "refs/worktree", "refs/bisect", "refs/rewritten"])
        else { return nil }
        let current = Set([head, refs].joined(separator: "\n").split(separator: "\n").map(String.init).filter(isCommitID))
        return Held(
            head: head.trimmingCharacters(in: .whitespacesAndNewlines), current: current, all: current.union(logged(inReflog: log).filter(isCommitID))
        )
    }

    private static func run(_ git: String, _ place: [String], _ arguments: [String], input: String? = nil) -> String? {
        Subprocess.run(git, place + ["-c", "core.fsmonitor=false"] + arguments, input: input, timeout: 30)
    }

    /// What keeps a commit for good, and what keeps one HEAD has moved on from as long as git
    /// would have anyway.
    private static let lasting = ["--branches", "--remotes", "--tags"]
    private static let logs = lasting + ["--single-worktree", "--reflog"]

    /// Asks which of these commits, and the ones before them, none of the keepers has.
    private static func missing(_ commits: Set<String>, from keepers: [String], repoPath: String, git: String, _ options: [String]) -> String? {
        run(
            git, ["-C", repoPath], ["rev-list"] + options + ["--ignore-missing", "--stdin", "--not"] + keepers,
            input: commits.sorted().joined(separator: "\n") + "\n"
        )
    }

    /// The commit HEAD is on, and how many commits only this worktree keeps.
    private static func commits(at location: [String], repoPath: String, git: String) -> (head: String, unsaved: Int)? {
        guard let held = held(at: location, git: git) else { return nil }
        func count(_ commits: Set<String>, _ keepers: [String]) -> Int? {
            missing(commits, from: keepers, repoPath: repoPath, git: git, ["--count"]).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        // Reading every log takes ten times as long as the branches, which have them all for most
        // worktrees; counting against more can only find fewer.
        guard let onNoBranch = count(held.all, ["--branches"]) else { return nil }
        if onNoBranch == 0 { return (held.head, 0) }
        // What it's on now has to be on something that lasts, which a log isn't: git clears a
        // commit no branch has from those after a month. What it has moved on from only has to
        // be in one.
        guard let now = count(held.current, lasting), let before = count(held.all, logs) else { return nil }
        return (held.head, max(now, before))
    }

    // MARK: Putting right what keeps it

    /// The most branches one worktree's commits get.
    static let branchLimit = 10

    /// Gives every commit only this worktree keeps a branch, named after the worktree, without
    /// touching anything in it: the one it's on first, then any it has moved on from, which need
    /// a branch each. The names of the branches made; nil when git didn't answer, or when there
    /// would be more than `branchLimit`, and then none is made.
    static func branch(_ worktree: LinkedWorktree) -> [String]? {
        guard let git = Subprocess.git, let held = held(at: ["-C", worktree.path], git: git),
              let listed = run(git, ["-C", worktree.repoPath], ["for-each-ref", "--format=%(refname)", "refs/heads"])
        else { return nil }
        // The newest commit of each line of work: nothing else that's missing comes after it.
        var tips: [String] = []
        for (commits, keepers) in [(Set([held.head]), lasting), (held.current, lasting), (held.all, logs)] {
            while true {
                let kept = tips.isEmpty ? keepers : tips + keepers
                guard let found = missing(commits, from: kept, repoPath: worktree.repoPath, git: git, ["--topo-order", "--max-count=1"]) else { return nil }
                let tip = found.trimmingCharacters(in: .whitespacesAndNewlines)
                guard isCommitID(tip) else { break }
                guard tips.count < branchLimit else { return nil }
                tips.append(tip)
            }
        }
        // Names that differ only in capitals are one file on most Macs.
        var taken = Set(listed.split(separator: "\n").map { $0.dropFirst("refs/heads/".count).lowercased() })
        var made: [String] = []
        for tip in tips {
            let name = freeName(branchName(worktree.name), taken)
            guard run(git, ["-C", worktree.repoPath], ["branch", "--no-track", name, tip]) != nil else {
                return nil
            }
            taken.insert(name.lowercased())
            made.append(name)
        }
        return made
    }

    /// A worktree's name as git takes one for a branch.
    static func branchName(_ name: String) -> String {
        let plain = name.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "-" }
        let words = String(plain).split(separator: "-").joined(separator: "-")
        return words.isEmpty ? "worktree" : words
    }

    /// The name, or the first of name-2, name-3 and so on that no branch has, or has as a folder.
    static func freeName(_ name: String, _ taken: Set<String>) -> String {
        func isFree(_ name: String) -> Bool {
            let name = name.lowercased()
            return !taken.contains { $0 == name || $0.hasPrefix(name + "/") }
        }
        if isFree(name) { return name }
        var number = 2
        while !isFree("\(name)-\(number)") { number += 1 }
        return "\(name)-\(number)"
    }

    /// Undoes `git worktree lock`. Whether it's unlocked now.
    static func unlock(_ worktree: LinkedWorktree) -> Bool {
        guard let git = Subprocess.git else { return false }
        _ = run(git, ["-C", worktree.repoPath], ["worktree", "unlock", worktree.path])
        return access(worktree.adminDir + "/locked", F_OK) != 0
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
}
