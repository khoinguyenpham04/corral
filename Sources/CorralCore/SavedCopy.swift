import Darwin
import Foundation

/// What a worktree holds that git wouldn't give back: its changed and new files, and the
/// ignored ones no tool rebuilds, like .dev.vars or a local database. Worked out by asking git
/// for the lists and looking at each file; nothing is read or copied yet.
public struct SavePlan: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case changed, new, ignored }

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

    public var bytes: UInt64 { files.reduce(0) { $0 + $1.bytes } }
    /// Files with work in them: changed, new or deleted.
    public var changes: Int { files.count { $0.kind != .ignored } + deleted.count }
    public var ignored: Int { files.count { $0.kind == .ignored } }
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

/// The copies in Corral's Saved folder.
public struct SavedCopies: Sendable {
    public static let shared = SavedCopies()
    public let folder: URL

    public static var defaultFolder: URL {
        HibernationStore.defaultURL.deletingLastPathComponent().appendingPathComponent("Saved", isDirectory: true)
    }

    public init(folder: URL = SavedCopies.defaultFolder) { self.folder = folder }

    /// Every finished copy, newest first. `trashed` says which worktrees are still in the Trash.
    public func list(trashed: [TrashedWorktree] = []) -> [SavedCopy] { [] }

    public enum Restored: Equatable, Sendable {
        case onBranch
        /// Made again at its commit but off its branch, with why.
        case offBranch(WorktreeTrash.OffBranch.Reason)
        case failed(String)
    }

    /// Makes a worktree again from its copy, once it's no longer in the Trash: checks it out
    /// where it was, then puts its files back. The copy stays.
    public func restore(_ copy: SavedCopy) -> Restored { .failed("Not built yet.") }

    public func delete(_ copy: SavedCopy) -> Bool { false }
}
