import Darwin
import Foundation

/// Everything in a worktree that git wouldn't give back: the files to copy, and what's staged.
struct WorktreeContents: Equatable, Sendable {
    var plan = SavePlan()
    var index = SavedIndex()

    /// Asks git for the lists and looks at each file. Reads and copies nothing. Nil when git
    /// didn't answer, when something in it can't be read, or when one of its changes is a whole
    /// repository: then nobody can say what a copy would have to hold.
    static func read(_ worktree: LinkedWorktree, withIndex: Bool = true) -> WorktreeContents? {
        guard let git = Subprocess.git, let changes = WorktreeGit.changes(of: worktree) else { return nil }
        let at = ["-C", worktree.path, "-c", "core.fsmonitor=false"]
        guard let tracked = Subprocess.run(git, at + ["ls-files", "-v", "-z"], timeout: 30),
              let ignored = Subprocess.run(
                  git, at + ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"], timeout: 60
              )
        else { return nil }

        var gathering = Gathering(root: worktree.path, tracked: tracked.utf8.split(separator: 0))
        for change in changes {
            guard gathering.add(change) else { return nil }
        }
        guard gathering.addHidden() else { return nil }
        let changed = gathering.files
        for path in ignored.utf8.split(separator: 0) {
            guard gathering.addIgnored(String(decoding: path, as: UTF8.self)) else { return nil }
        }
        let (kept, leftOut) = Gathering.sort(ignored: gathering.ignored, changed: changed)
        var contents = WorktreeContents()
        contents.plan = SavePlan(files: changed + kept, deleted: gathering.deleted, leftOut: leftOut)
        guard withIndex, !(changes.isEmpty && gathering.assumed.isEmpty && gathering.skipped.isEmpty) else { return contents }
        guard let index = SavedIndex.read(worktree, hasStaged: changes.contains(where: \.isStaged), assumed: gathering.assumed, skipped: gathering.skipped)
        else { return nil }
        contents.index = index
        return contents
    }

    /// Looks at each path git listed.
    private struct Gathering {
        let root: String
        /// `git ls-files -v`: a letter, a space and a path for each file git tracks.
        let tracked: [Substring.UTF8View]
        var files: [SavePlan.File] = []
        var ignored: [SavePlan.File] = []
        var deleted: [String] = []
        var assumed: [String] = []
        var skipped: [String] = []
        private var seen = Set<String>()
        private var folders: [String: Found] = [:]
        private var tracksFilesIn: [String: Bool] = [:]

        init(root: String, tracked: [Substring.UTF8View]) {
            self.root = root
            self.tracked = tracked
        }

        /// What's at a path in the worktree. Behind a symlink isn't in the worktree.
        private mutating func find(_ path: String) -> Found {
            var folder = ""
            for part in path.split(separator: "/").dropLast() {
                folder += folder.isEmpty ? String(part) : "/" + part
                let found = folders[folder] ?? Found.at(root + "/" + folder)
                folders[folder] = found
                if found != .folder { return found == .unreadable ? .unreadable : .missing }
            }
            let found = Found.at(root + "/" + path)
            if case .file = found, access(root + "/" + path, R_OK) != 0 { return .unreadable }
            return found
        }

        private mutating func keep(_ path: String, _ stamp: FileStamp, _ kind: SavePlan.Kind) {
            guard seen.insert(path).inserted else { return }
            let file = SavePlan.File(path: path, kind: kind, bytes: stamp.bytes, seconds: stamp.seconds, nanoseconds: stamp.nanoseconds)
            if kind == .ignored { ignored.append(file) } else { files.append(file) }
        }

        private mutating func gone(_ path: String) {
            if seen.insert(path).inserted { deleted.append(path) }
        }

        mutating func add(_ change: WorktreeGit.Change) -> Bool {
            switch find(change.path) {
            case let .file(stamp), let .link(stamp):
                // Deleted as far as git goes and still there: taken out of git with
                // `git rm --cached`, or renamed to the same name in other capitals, when what's
                // found is the new file and git lists that one too.
                if change.isDeleted, !Self.isSpelled(change.path, in: root) {
                    gone(change.path)
                } else {
                    keep(change.path, stamp, change.isNew ? .new : .changed)
                }
            case .folder:
                // A file replaced by a folder is gone, and git lists what's in the folder. Any
                // other folder in git's list is a submodule or a repository of its own.
                guard change.isDeleted else { return false }
                gone(change.path)
            case .missing, .other:
                guard !change.isNew else { return !change.path.contains("\u{FFFD}") }
                gone(change.path)
            case .unreadable:
                return false
            }
            return true
        }

        /// Files git status keeps quiet about: those marked assume-unchanged (a lowercase
        /// letter), and those marked skip-worktree (S) that are on disk. A sparse checkout marks
        /// everything it leaves out that way, and those aren't.
        mutating func addHidden() -> Bool {
            for entry in tracked where entry.count > 2 {
                let tag = entry.first!
                let isAssumed = tag >= UInt8(ascii: "a") && tag <= UInt8(ascii: "z")
                let isSkipped = tag == UInt8(ascii: "S") || tag == UInt8(ascii: "s")
                guard isAssumed || isSkipped else { continue }
                let path = String(decoding: entry.dropFirst(2), as: UTF8.self)
                switch find(path) {
                case let .file(stamp), let .link(stamp): keep(path, stamp, .changed)
                case .missing where isSkipped: continue
                case .missing, .other: gone(path)
                case .folder, .unreadable: return false
                }
                if isAssumed { assumed.append(path) }
                if isSkipped { skipped.append(path) }
            }
            return true
        }

        /// A path from git's list of ignored files: a file, or a folder (ending in a slash) with
        /// nothing in it that git tracks.
        mutating func addIgnored(_ listed: String) -> Bool {
            let isFolder = listed.hasSuffix("/")
            let path = isFolder ? String(listed.dropLast()) : listed
            var folder = ""
            for part in isFolder ? path.split(separator: "/") : path.split(separator: "/").dropLast() {
                folder += folder.isEmpty ? String(part) : "/" + part
                // People keep files of their own in a build folder git tracks files in.
                if SavePlan.rebuiltFolders.contains(String(part)), !tracksFiles(in: folder) { return true }
            }
            return isFolder ? walk(path) : addIgnoredItem(path)
        }

        private mutating func addIgnoredItem(_ path: String) -> Bool {
            guard Paths.name(path) != ".DS_Store" else { return true }
            switch find(path) {
            case let .file(stamp), let .link(stamp): keep(path, stamp, .ignored)
            case .folder: return walk(path)
            case .other, .missing: break
            case .unreadable: return false
            }
            return true
        }

        private mutating func walk(_ folder: String) -> Bool {
            switch find(folder) {
            case .folder: break
            case .missing: return true
            default: return false
            }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root + "/" + folder) else { return false }
            for name in names.sorted() {
                // Another repository inside, whose history no list of files would keep.
                if name == ".git" { return false }
                let path = folder + "/" + name
                if SavePlan.rebuiltFolders.contains(name), find(path) == .folder { continue }
                guard addIgnoredItem(path) else { return false }
            }
            return true
        }

        private mutating func tracksFiles(in folder: String) -> Bool {
            if let known = tracksFilesIn[folder] { return known }
            let prefix = Array((folder + "/").utf8)
            let answer = tracked.contains { $0.dropFirst(2).starts(with: prefix) }
            tracksFilesIn[folder] = answer
            return answer
        }

        /// Whether the file found at a path is spelled that way on disk. Most Macs' disks find
        /// "readme.md" at "README.md" too.
        private static func isSpelled(_ path: String, in root: String) -> Bool {
            var list = attrlist()
            list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            list.commonattr = attrgroup_t(ATTR_CMN_FULLPATH)
            var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) * 3)
            guard getattrlist(root + "/" + path, &list, &buffer, buffer.count, UInt32(FSOPT_NOFOLLOW)) == 0 else { return true }
            let full = buffer.withUnsafeBytes { bytes in
                let start = 4 + Int(bytes.loadUnaligned(fromByteOffset: 4, as: Int32.self))
                let length = Int(bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
                guard start + length <= bytes.count, length > 0 else { return "/" + path }
                return String(decoding: bytes[start..<start + length - 1], as: UTF8.self)
            }
            return full.hasSuffix("/" + path)
        }

        /// Ignored files small enough to keep, and those too big. A database's log goes where
        /// the database goes: without it the database is missing its last changes, or won't open.
        static func sort(ignored: [SavePlan.File], changed: [SavePlan.File]) -> (kept: [SavePlan.File], leftOut: [SavePlan.File]) {
            let isBig = { (file: SavePlan.File) in file.bytes > SavePlan.ignoredFileLimit }
            var goes = Dictionary(ignored.map { ($0.path, !isBig($0)) }, uniquingKeysWith: { first, _ in first })
            for file in changed { goes[file.path] = true }
            let isKept = { (file: SavePlan.File) in
                for suffix in ["-wal", "-shm", "-journal"] where file.path.hasSuffix(suffix) {
                    if let database = goes[String(file.path.dropLast(suffix.count))] { return database }
                }
                return !isBig(file)
            }
            return (ignored.filter(isKept), ignored.filter { !isKept($0) })
        }
    }
}

/// What's staged in a worktree, which only its entry's index knows. A copy keeps enough of it to
/// stage the same things again.
struct SavedIndex: Codable, Equatable, Sendable {
    struct Entry: Codable, Hashable, Sendable {
        var path: String
        /// Git's mode for it, like "100644"; "000000" when it's staged as deleted.
        var mode: String
        /// The ID of what's staged.
        var object: String
        /// 0, or in a conflict 1 to 3 for the common version, ours and theirs.
        var stage = 0
        /// The copy holds what's staged, because it's neither what's committed nor what's on disk.
        var isKept = false

        var isDeleted: Bool { mode == "000000" }
        /// Another repository's commit, for a submodule: there's no content to keep.
        var isCommit: Bool { mode == "160000" }

        /// Where in the copy it's kept.
        var place: String { (stage == 0 ? "staged/" : "conflict-\(stage)/") + path }

        func isSame(as other: Entry) -> Bool {
            path == other.path && mode == other.mode && object == other.object && stage == other.stage
        }
    }

    /// Everything the index has that the commit doesn't.
    var entries: [Entry] = []
    /// Added with `git add -N`: git knows about them, with nothing staged.
    var intended: [String] = []
    /// Marked assume-unchanged or skip-worktree, so git status doesn't mention them.
    var assumed: [String] = []
    var skipped: [String] = []

    init(entries: [Entry] = [], intended: [String] = [], assumed: [String] = [], skipped: [String] = []) {
        self.entries = entries
        self.intended = intended
        self.assumed = assumed
        self.skipped = skipped
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        entries = try container.decodeIfPresent([Entry].self, forKey: .entries) ?? []
        intended = try container.decodeIfPresent([String].self, forKey: .intended) ?? []
        assumed = try container.decodeIfPresent([String].self, forKey: .assumed) ?? []
        skipped = try container.decodeIfPresent([String].self, forKey: .skipped) ?? []
    }

    static func read(_ worktree: LinkedWorktree, hasStaged: Bool, assumed: [String], skipped: [String]) -> SavedIndex? {
        guard let git = Subprocess.git, let output = Subprocess.run(
            git, ["-C", worktree.path, "-c", "core.fsmonitor=false", "diff-files", "--raw", "-z", "--no-abbrev", "--no-renames"], timeout: 30
        ), let onDisk = raw(output) else { return nil }
        var index = SavedIndex(intended: onDisk.filter { $0.status == "A" }.map(\.path), assumed: assumed, skipped: skipped)
        guard hasStaged else { return index }
        guard let staged = staged(at: ["-C", worktree.path]) else { return nil }
        let intended = Set(index.intended)
        let differs = Set(onDisk.map(\.path) + assumed + skipped)
        index.entries = staged.filter { !intended.contains($0.path) }.map { entry in
            var entry = entry
            entry.isKept = !entry.isDeleted && !entry.isCommit && (entry.stage > 0 || differs.contains(entry.path))
            return entry
        }
        return index
    }

    /// What an index has that its HEAD doesn't. `location` is `-C <worktree>` or
    /// `--git-dir=<entry>`. Nil when git didn't answer.
    static func staged(at location: [String]) -> [Entry]? {
        guard let git = Subprocess.git else { return nil }
        let at = location + ["-c", "core.fsmonitor=false"]
        guard let output = Subprocess.run(
            git, at + ["diff-index", "--cached", "--raw", "-z", "--no-abbrev", "--no-renames", "HEAD"], timeout: 30
        ), let changes = raw(output) else { return nil }
        var entries = changes.filter { $0.status != "U" }.map { Entry(path: $0.path, mode: $0.mode, object: $0.object) }
        guard entries.count < changes.count else { return entries }
        // A conflict's versions: "<mode> <object> <stage>\t<path>".
        guard let unmerged = Subprocess.run(git, at + ["ls-files", "--unmerged", "-z"], timeout: 30) else { return nil }
        for line in unmerged.utf8.split(separator: 0) {
            guard let tab = line.firstIndex(of: UInt8(ascii: "\t")) else { return nil }
            let fields = String(decoding: line[..<tab], as: UTF8.self).split(separator: " ").map(String.init)
            guard fields.count == 3, let stage = Int(fields[2]) else { return nil }
            entries.append(Entry(path: String(decoding: line[line.index(after: tab)...], as: UTF8.self), mode: fields[0], object: fields[1], stage: stage))
        }
        return entries
    }

    /// `--raw -z` output: ":<old mode> <new mode> <old object> <new object> <status>", then the path.
    private static func raw(_ output: String) -> [(status: String, mode: String, object: String, path: String)]? {
        let fields = output.utf8.split(separator: 0)
        guard fields.count.isMultiple(of: 2) else { return nil }
        var found: [(String, String, String, String)] = []
        for index in stride(from: 0, to: fields.count, by: 2) {
            let words = String(decoding: fields[index], as: UTF8.self).split(separator: " ").map(String.init)
            guard words.count == 5, words[0].hasPrefix(":") else { return nil }
            found.append((String(words[4].prefix(1)), words[1], words[3], String(decoding: fields[index + 1], as: UTF8.self)))
        }
        return found
    }
}
