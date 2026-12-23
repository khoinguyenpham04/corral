import Darwin
import Foundation

/// What a worktree holds that git wouldn't give back: its changed and new files, and the
/// ignored ones no tool rebuilds, like .dev.vars or a local database. Worked out by asking git
/// for the lists and looking at each file; nothing is read or copied yet.
public struct SavePlan: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        case changed, new, ignored

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .changed
        }
    }

    public struct File: Codable, Sendable, Hashable {
        /// Relative to the worktree.
        public var path: String
        public var kind: Kind
        public var bytes: UInt64
        /// When it was last modified, to the nanosecond, to tell whether it has changed since.
        public var seconds: Int
        public var nanoseconds: Int

        public init(path: String, kind: Kind, bytes: UInt64, seconds: Int = 0, nanoseconds: Int = 0) {
            self.path = path
            self.kind = kind
            self.bytes = bytes
            self.seconds = seconds
            self.nanoseconds = nanoseconds
        }
    }

    public var files: [File]
    /// Tracked files that are gone from the worktree, so a restored one leaves them out too.
    public var deleted: [String]
    /// Ignored files too big to keep a copy of. They go to the Trash with the worktree.
    public var leftOut: [File]

    public init(files: [File] = [], deleted: [String] = [], leftOut: [File] = []) {
        self.files = files
        self.deleted = deleted
        self.leftOut = leftOut
    }

    /// The biggest ignored file Corral keeps a copy of. Changed and new files are kept at any size.
    public static let ignoredFileLimit: UInt64 = 5 << 20

    /// Folders tools make again on their own, so ignored files in them aren't worth keeping,
    /// unless git tracks files there too.
    public static let rebuiltFolders: Set<String> = [
        "node_modules", "dist", "build", "out", ".next", ".astro", ".turbo", ".cache", "coverage", ".vite", ".output", ".svelte-kit",
        "target", ".pnpm-store", ".tanstack", "test-results", "playwright-report", ".vinxi", ".vinext", ".nuxt", ".parcel-cache",
        "__pycache__", ".venv", "venv", ".gradle", "DerivedData", ".build", "Pods",
    ]

    public var bytes: UInt64 { files.reduce(0) { $0 + $1.bytes } }
    /// Files with work in them: changed, new or deleted.
    public var changes: Int { files.count { $0.kind != .ignored } + deleted.count }
    public var ignored: Int { files.count { $0.kind == .ignored } }

    /// "3 changed files and 12 others", or nil when there's nothing.
    public var summary: String? { Self.summary(changes: changes, ignored: ignored) }

    /// Reads what another version of Corral wrote: a list it left out is empty, and a kind of
    /// file it has and this one doesn't counts as a change.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        files = try container.decodeIfPresent([File].self, forKey: .files) ?? []
        deleted = try container.decodeIfPresent([String].self, forKey: .deleted) ?? []
        leftOut = try container.decodeIfPresent([File].self, forKey: .leftOut) ?? []
    }

    static func summary(changes: Int, ignored: Int) -> String? {
        let changed = changes == 1 ? "1 changed file" : "\(changes) changed files"
        switch (changes, ignored) {
        case (0, 0): return nil
        case (0, _): return ignored == 1 ? "1 file git ignores" : "\(ignored) files git ignores"
        case (_, 0): return changed
        default: return changed + (ignored == 1 ? " and 1 other" : " and \(ignored) others")
        }
    }

    /// Whether everything in a later plan that someone should know about is in this one: files
    /// with work in them, and ones too big to copy. Another edit to a file it lists is no
    /// surprise, and a new small ignored file is copied like the rest.
    func covers(_ later: SavePlan) -> Bool {
        func work(_ plan: SavePlan) -> Set<String> { Set(plan.files.filter { $0.kind != .ignored }.map(\.path) + plan.deleted) }
        return work(later).isSubset(of: work(self)) && Set(later.leftOut.map(\.path)).isSubset(of: leftOut.map(\.path))
    }

    /// What this plan would copy out of a worktree: nil when that can't be worked out in full,
    /// so it can't go.
    static func plan(for worktree: LinkedWorktree) -> SavePlan? {
        WorktreeContents.read(worktree, withIndex: false)?.plan
    }
}

/// A worktree Corral cleaned up, with a copy of everything in its plan, in
/// ~/Library/Application Support/Corral/Saved/<name>. It's enough to make the worktree again
/// once the Trash has been emptied, and its files can be opened in Finder. Kept outside the
/// repository, where git can't push, prune or list it.
public struct SavedCopy: Codable, Sendable, Hashable, Identifiable {
    /// The same as its TrashedWorktree's while that's in the Trash.
    public var id: UUID
    /// The worktree's folder, and what the session in it was called.
    public var name: String
    public var title: String?
    public var repoName: String
    public var repoPath: String
    public var path: String
    public var branch: String?
    public var commit: String
    public var cleanedAt: Date
    public var plan: SavePlan
    /// Its folder under Saved, and whether the worktree is still in the Trash: filled in when
    /// it's listed, not written down.
    public var folder = ""
    public var isInTrash = false

    enum CodingKeys: String, CodingKey { case id, name, title, repoName, repoPath, path, branch, commit, cleanedAt, plan }

    public init(
        id: UUID = UUID(), name: String, title: String? = nil, repoName: String, repoPath: String, path: String, branch: String?,
        commit: String, cleanedAt: Date = Date(), plan: SavePlan = SavePlan(), folder: String = "", isInTrash: Bool = false
    ) {
        self.id = id
        self.name = name
        self.title = title
        self.repoName = repoName
        self.repoPath = repoPath
        self.path = path
        self.branch = branch
        self.commit = commit
        self.cleanedAt = cleanedAt
        self.plan = plan
        self.folder = folder
        self.isInTrash = isInTrash
    }

    public var label: String { title ?? name }
}

/// The copies in Corral's Saved folder: a folder each, with a manifest.json saying what it is,
/// the files under `files`, and what was staged but isn't on disk under `staged`. One still being
/// written, or deleted, ends in `.partial`, and counts for nothing.
public struct SavedCopies: Sendable {
    public static let shared = SavedCopies()
    public let folder: URL

    public static var defaultFolder: URL {
        HibernationStore.defaultURL.deletingLastPathComponent().appendingPathComponent("Saved", isDirectory: true)
    }

    public init(folder: URL = SavedCopies.defaultFolder) { self.folder = folder }

    /// The copies that belong with this list of worktrees in the Trash: in the same folder.
    init(beside store: WorktreeStore) {
        folder = store.url.deletingLastPathComponent().appendingPathComponent("Saved", isDirectory: true)
    }

    /// Every finished copy, newest first. `trashed` says which worktrees are still in the Trash.
    public func list(trashed: [TrashedWorktree] = []) -> [SavedCopy] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let inTrash = Set(trashed.compactMap(\.saved))
        let ids = Set(trashed.map(\.id))
        return names.filter { !$0.hasSuffix(Self.partial) }.compactMap { name in
            guard var copy = manifest(name)?.copy else { return nil }
            copy.isInTrash = inTrash.contains(name) || ids.contains(copy.id)
            return copy
        }.sorted { ($0.cleanedAt, $0.folder) > ($1.cleanedAt, $1.folder) }
    }

    public enum Restored: Equatable, Sendable {
        case onBranch
        /// Made again at its commit but off its branch, with why.
        case offBranch(WorktreeTrash.OffBranch.Reason)
        case failed(String)

        /// It's there again, on its branch or off it.
        var isBack: Bool {
            if case .failed = self { false } else { true }
        }
    }

    /// Makes a worktree again from its copy, once it's no longer in the Trash: checks it out
    /// where it was, then puts its files back. The copy goes once all of it is back.
    public func restore(_ copy: SavedCopy) -> Restored {
        let store = WorktreeStore(url: folder.deletingLastPathComponent().appendingPathComponent("worktrees.json"))
        return SavedRestore(copies: self, store: store, entries: .git).restore(copy)
    }

    /// Deletes a copy, and only a copy: a folder of that name in the Saved folder, with that
    /// copy's manifest in it.
    public func delete(_ copy: SavedCopy) -> Bool {
        guard manifest(copy.folder)?.copy.id == copy.id else { return false }
        return discard(copy.folder)
    }

    // MARK: Folders

    static let partial = ".partial"

    /// Where a listed copy is on disk, to show in Finder.
    public func url(of copy: SavedCopy) -> URL { folder.appendingPathComponent(copy.folder, isDirectory: true) }

    /// The folder a copy is in, or nil for a name that would lead anywhere but into the Saved folder.
    func location(_ name: String) -> String? {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0") else { return nil }
        return folder.path + "/" + name
    }

    /// `<yyyyMMdd-HHmmss>-<folder>-<8 of the ID>`, in local time, with anything unusual in the
    /// worktree's folder name made a dash.
    static func name(for path: String, id: UUID, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let safe = Paths.name(path).unicodeScalars.map { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar)) ? Character(scalar) : "-"
        }
        return "\(formatter.string(from: now))-\(String(safe.prefix(60)))-\(id.uuidString.prefix(8).lowercased())"
    }

    /// What's written down in a copy: the copy as it's listed, and what was staged.
    struct Manifest: Codable {
        var copy: SavedCopy
        var index = SavedIndex()
        /// A newer Corral wrote down what's staged in some way this one doesn't know.
        var isIndexUnreadable = false

        enum CodingKeys: String, CodingKey { case index }

        init(copy: SavedCopy, index: SavedIndex) {
            self.copy = copy
            self.index = index
        }

        init(from decoder: Decoder) throws {
            copy = try SavedCopy(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.contains(.index) else { return }
            if let read = try? container.decode(SavedIndex.self, forKey: .index) { index = read } else { isIndexUnreadable = true }
        }

        func encode(to encoder: Encoder) throws {
            try copy.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(index, forKey: .index)
        }
    }

    func manifest(_ name: String) -> Manifest? {
        guard let path = location(name), Found.at(path) == .folder else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = FileManager.default.contents(atPath: path + "/manifest.json"),
              var manifest = try? decoder.decode(Manifest.self, from: data)
        else { return nil }
        manifest.copy.folder = name
        return manifest
    }

    private func write(_ manifest: Manifest, in path: String) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(manifest) else { return false }
        unlink(path + "/manifest.new")
        return FileCopy.write(data, to: path + "/manifest.new", flushed: true) && rename(path + "/manifest.new", path + "/manifest.json") == 0
    }

    // MARK: Saving

    /// Copies everything in `contents` out of a worktree, and writes down what the copy is. It
    /// stays a `.partial` until `finish`, so a crash before the move is written down leaves
    /// something that's plainly rubbish. Nil, with nothing left, when any of it couldn't be copied.
    func save(_ worktree: LinkedWorktree, id: UUID, branch: String?, commit: String, contents: WorktreeContents, now: Date = Date()) -> SavedCopy? {
        let name = Self.name(for: worktree.path, id: id, now: now)
        guard FileCopy.makeFolders(to: folder.deletingLastPathComponent().path) != nil, let path = location(name + Self.partial) else { return nil }
        // Private: these are the files people keep out of git on purpose.
        mkdir(folder.path, 0o700)
        guard mkdir(path, 0o700) == 0, mkdir(path + "/files", 0o700) == 0 else { return nil }
        var manifest = Manifest(
            copy: SavedCopy(
                id: id, name: worktree.name, title: worktree.title, repoName: worktree.repoName, repoPath: worktree.repoPath, path: worktree.path,
                branch: branch, commit: commit, cleanedAt: now, plan: SavePlan(), folder: name
            ),
            index: SavedIndex()
        )
        guard keep(contents, from: worktree, in: path, manifest: &manifest, isFirst: true), write(manifest, in: path) else {
            discard(name)
            return nil
        }
        return manifest.copy
    }

    /// Gives a copy its final name, once the move it's for is written down, and makes sure that's
    /// on the disk: the worktree may be on another one, which wouldn't wait for this one.
    func finish(_ name: String) -> Bool {
        guard let path = location(name), WorktreeTrash.exclusiveRename(path + Self.partial, path) else { return false }
        let file = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        return fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0
    }

    /// Adds whatever has changed in a worktree since it was saved. Nothing ever leaves the copy:
    /// a file that's gone from the worktree by now, or is as git has it again, stays in it. Nil
    /// when the copy couldn't be brought up to date.
    func update(_ name: String, with contents: WorktreeContents, from worktree: LinkedWorktree) -> SavedCopy? {
        guard var manifest = manifest(name), let path = location(name) else { return nil }
        let before = manifest
        guard keep(contents, from: worktree, in: path, manifest: &manifest, isFirst: false) else { return nil }
        guard manifest.copy != before.copy || manifest.index != before.index else { return before.copy }
        return write(manifest, in: path) ? manifest.copy : nil
    }

    /// Copies what's in `contents` and not in the copy yet, and brings the manifest up to date.
    private func keep(
        _ contents: WorktreeContents, from worktree: LinkedWorktree, in path: String, manifest: inout Manifest, isFirst: Bool
    ) -> Bool {
        let old = manifest.copy.plan
        var kept = Dictionary(old.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var order = old.files.map(\.path)
        var deleted = contents.plan.deleted
        // One that has outgrown the limit since stays in the copy, so it's kept current too.
        for file in contents.plan.files + contents.plan.leftOut.filter({ kept[$0.path] != nil }) {
            let known = kept[file.path]
            if let known, (known.bytes, known.seconds, known.nanoseconds) == (file.bytes, file.seconds, file.nanoseconds) {
                kept[file.path] = file
                continue
            }
            switch keep(file, from: worktree.path, in: path) {
            case let .kept(file):
                if known == nil { order.append(file.path) }
                kept[file.path] = file
            case .gone:
                // Deleted since the list was made.
                if known == nil, file.kind == .changed { deleted.append(file.path) }
            case .failed:
                return false
            }
        }
        if contents.index != manifest.index, !keepStaged(contents.index, admin: worktree.adminDir, in: path) { return false }
        manifest.index = contents.index
        // Later on, only what's still deleted: a file that went missing after the copy was made
        // is one more thing to bring back, not to leave out.
        if !isFirst { deleted = old.deleted.filter(Set(deleted).contains) }
        manifest.copy.plan = SavePlan(
            files: order.compactMap { kept[$0] }, deleted: deleted.filter { kept[$0] == nil },
            leftOut: (old.leftOut.filter { file in !contents.plan.leftOut.contains { $0.path == file.path } } + contents.plan.leftOut)
                .filter { kept[$0.path] == nil }
        )
        return true
    }

    private enum Kept { case kept(SavePlan.File), gone, failed }

    /// Copies one file, and again when it changed while it was being copied. The new copy takes
    /// the place of an older one in one go.
    private func keep(_ file: SavePlan.File, from root: String, in path: String) -> Kept {
        let source = root + "/" + file.path
        let incoming = path + "/incoming"
        guard Self.isInside(file.path), FileCopy.makeFolders(for: file.path, under: path + "/files", like: root) else { return .failed }
        for _ in 0..<5 {
            let before = Found.at(source)
            if before == .missing { return .gone }
            guard let stamp = before.stamp else { return .failed }
            unlink(incoming)
            let isCopied = FileCopy.copy(source, to: incoming)
            guard Found.at(source) == before else { continue }
            guard isCopied, Found.at(incoming).stamp?.bytes == stamp.bytes, put(incoming, at: file.path, in: path + "/files") else { break }
            var file = file
            (file.bytes, file.seconds, file.nanoseconds) = (stamp.bytes, stamp.seconds, stamp.nanoseconds)
            return .kept(file)
        }
        unlink(incoming)
        return .failed
    }

    /// Moves a new copy to its place, over an older copy of the same file. Not over another
    /// file's: on a disk that tells "a" from "A" those are two files, and here they'd be one.
    private func put(_ incoming: String, at path: String, in folder: String) -> Bool {
        let place = folder + "/" + path
        if WorktreeTrash.exclusiveRename(incoming, place) { return true }
        guard Found.isSpelled(path, in: folder) || FileManager.default.contentsEqual(atPath: incoming, andPath: place) else { return false }
        return rename(incoming, place) == 0
    }

    /// Copies what's staged out of git, for the files where that's neither what's committed nor
    /// what's on disk.
    private func keepStaged(_ index: SavedIndex, admin: String, in path: String) -> Bool {
        let entries = index.entries.filter(\.isKept)
        guard !entries.isEmpty else { return true }
        let scratch = path + "/objects"
        unlink(scratch)
        defer { unlink(scratch) }
        guard let git = Subprocess.git, FileCopy.write(Data(), to: scratch), let output = FileHandle(forWritingAtPath: scratch) else { return false }
        defer { try? output.close() }
        let objects = Set(entries.map(\.object)).sorted()
        guard let result = Subprocess.runData(
            git, ["--git-dir=" + admin, "cat-file", "--batch"], input: Data((objects.joined(separator: "\n") + "\n").utf8), output: output, timeout: 300
        ), result.status == 0, let data = try? Data(contentsOf: URL(fileURLWithPath: scratch), options: .alwaysMapped) else { return false }
        // "<object> blob <size>", a new line, the content and another new line, for each.
        var contents: [String: Data] = [:]
        var at = data.startIndex
        for object in objects {
            guard let end = data[at...].firstIndex(of: UInt8(ascii: "\n")) else { return false }
            let header = String(decoding: data[at..<end], as: UTF8.self).split(separator: " ")
            guard header.count == 3, header[0] == object, header[1] == "blob", let size = Int(header[2]), end + 1 + size < data.endIndex else { return false }
            contents[object] = data[(end + 1)..<(end + 1 + size)]
            at = end + 1 + size + 1
        }
        return entries.allSatisfy { entry in
            guard Self.isInside(entry.path), let content = contents[entry.object],
                  FileCopy.makeFolders(for: entry.place, under: path, like: path)
            else { return false }
            let incoming = path + "/incoming"
            unlink(incoming)
            return FileCopy.write(content, to: incoming) && put(incoming, at: entry.place, in: path)
        }
    }

    /// Whether a path stays inside the folder it's relative to.
    static func isInside(_ path: String) -> Bool {
        !path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).contains { ["", ".", ".."].contains(String($0) ?? "") }
    }

    // MARK: Letting go

    /// Deletes a copy, finished or not. Out of the list first, so it's never half there.
    @discardableResult
    func discard(_ name: String) -> Bool {
        guard let path = location(name) else { return false }
        if Found.at(path) == .folder {
            // Left by a deletion cut short.
            try? FileManager.default.removeItem(atPath: path + Self.partial)
            guard rename(path, path + Self.partial) == 0 else { return false }
        }
        try? FileManager.default.removeItem(atPath: path + Self.partial)
        return Found.at(path + Self.partial) == .missing
    }

    /// Deletes what a crash left half made or half deleted. A copy being made right now isn't an
    /// hour old, and one whose move is written down goes when that's settled.
    func sweep(trashed: [TrashedWorktree], now: Date = Date(), olderThan age: TimeInterval = 3600) {
        let known = Set(trashed.compactMap(\.saved))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(Self.partial) {
            var status = stat()
            guard !known.contains(String(name.dropLast(Self.partial.count))), let path = location(name), lstat(path, &status) == 0,
                  status.st_mode & S_IFMT == S_IFDIR, now.timeIntervalSince1970 - TimeInterval(status.st_mtimespec.tv_sec) > age
            else { continue }
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    /// Lets go of the copy of a worktree that's back at `path`, once everything in the copy is
    /// there. In the folder that moved, files may have changed since it came back; a copy of it
    /// that Finder made, or is still making, has to match. False when some of what the copy
    /// lists isn't there.
    @discardableResult
    func letGo(_ name: String, backAt path: String, isOriginal: Bool) -> Bool {
        guard let place = location(name) else { return true }
        guard Found.at(place) == .folder else {
            // Never finished, so the worktree never moved.
            discard(name)
            return true
        }
        guard let manifest = manifest(name) else { return true }
        let isWhole = manifest.copy.plan.files.allSatisfy { file in
            guard let stamp = Found.at(path + "/" + file.path).stamp else { return false }
            return isOriginal || stamp.matches(file)
        }
        if isWhole, isOriginal || !manifest.isIndexUnreadable, holdsNothingElse(manifest, in: place, backAt: path, isOriginal: isOriginal) { discard(name) }
        return isWhole
    }

    /// Whether what's in a copy's folder besides what its manifest lists is at `path` too.
    /// There's more when a last look was cut short after copying a file, or when someone put
    /// something there themselves.
    private func holdsNothingElse(_ manifest: Manifest, in place: String, backAt path: String, isOriginal: Bool) -> Bool {
        let staged = Set(manifest.index.entries.filter(\.isKept).map(\.place))
        return Self.files(in: place).allSatisfy { file in
            if file == "manifest.json" || staged.contains(file) || Paths.name(file) == ".DS_Store" { return true }
            if file.hasPrefix("files/") {
                let there = path + "/" + file.dropFirst("files/".count)
                return isOriginal ? Found.at(there).stamp != nil : FileManager.default.contentsEqual(atPath: place + "/" + file, andPath: there)
            }
            // Half of a last look, and the index it was about is back.
            return isOriginal && (["incoming", "manifest.new", "objects"].contains(file) || file.hasPrefix("staged/") || file.hasPrefix("conflict-"))
        }
    }

    /// Every file and link in a folder and below, relative to it.
    static func files(in folder: String) -> [String] {
        (FileManager.default.enumerator(atPath: folder)?.compactMap { $0 as? String } ?? []).filter { Found.at(folder + "/" + $0) != .folder }
    }

    /// Whether a copy holds everything in `staged`, so an index with just that has nothing more.
    func holds(_ staged: [SavedIndex.Entry], in name: String) -> Bool {
        guard let path = location(name), let index = manifest(name)?.index else { return staged.isEmpty }
        return staged.allSatisfy { entry in
            // Added with `git add -N`: some versions of git list those as an empty file.
            if index.intended.contains(entry.path) { return Found.at(path + "/files/" + entry.path) != .missing }
            guard let saved = index.entries.first(where: { $0.isSame(as: entry) }) else { return false }
            return saved.isDeleted || saved.isCommit || Found.at(path + "/" + (saved.isKept ? saved.place : "files/" + saved.path)).stamp != nil
        }
    }

    /// Whether there's nothing in the Saved folder worth keeping: no copies, only what Finder or
    /// a crash left there.
    public var isEmpty: Bool {
        !((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains { $0 != ".DS_Store" && !$0.hasSuffix(Self.partial) }
    }

    /// Deletes everything in Corral's own folder but the copies, for Uninstall. When there are
    /// any, they stay where they are and `kept` says where. `failed` is what it couldn't delete.
    public func deleteEverythingElse() -> (failed: [URL], kept: URL?) {
        let fm = FileManager.default
        let data = folder.deletingLastPathComponent()
        guard !isEmpty else {
            guard fm.fileExists(atPath: data.path) else { return ([], nil) }
            return ((try? fm.removeItem(at: data)) == nil ? [data] : [], nil)
        }
        let others = ((try? fm.contentsOfDirectory(atPath: data.path)) ?? []).filter { $0 != folder.lastPathComponent }.map(data.appendingPathComponent)
        return (others.filter { (try? fm.removeItem(at: $0)) == nil }, folder)
    }
}
