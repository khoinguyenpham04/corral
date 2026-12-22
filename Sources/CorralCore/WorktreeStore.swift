import Darwin
import Foundation

/// What Corral knows about worktrees between launches, in
/// ~/Library/Application Support/Corral/worktrees.json: the repositories it has seen, each
/// worktree's size and git state, and the worktrees it moved to the Trash. The app and the CLI
/// share it, with the same locking as the hibernated list.
public final class WorktreeStore: @unchecked Sendable {
    public static let shared = WorktreeStore()

    public struct Measured: Codable, Sendable, Hashable {
        public var usage: DiskUsage
        public var git: GitState
        public var measuredAt: Date
        /// Changes when git checks something out or commits, or when files come and go at the
        /// top of the worktree, so its size gets measured again.
        public var signature: String

        public init(usage: DiskUsage, git: GitState, measuredAt: Date, signature: String) {
            self.usage = usage
            self.git = git
            self.measuredAt = measuredAt
            self.signature = signature
        }
    }

    struct State: Codable, Equatable {
        /// Bumped when what Corral checks changes, so every worktree is measured and asked about again.
        static let schema = 3
        var schema: Int? = State.schema
        var repositories: [String] = []
        var measured: [String: Measured] = [:]
        var trashed: [TrashedWorktree] = []
        /// Whether each worktree's commit is in its repository's default branch, by path.
        var landings: [String: LandingRecord] = [:]
        /// Some part didn't decode (a newer or older Corral wrote it), so the file is backed up
        /// before it's written over.
        var lossy = false

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schema = try container.decodeIfPresent(Int.self, forKey: .schema)
            repositories = (try? container.decodeIfPresent([String].self, forKey: .repositories)) ?? []
            let measured = (try? container.decodeIfPresent([String: Lenient<Measured>].self, forKey: .measured)) ?? [:]
            self.measured = measured.compactMapValues(\.value)
            let trashed = (try? container.decodeIfPresent([Lenient<TrashedWorktree>].self, forKey: .trashed)) ?? []
            self.trashed = trashed.compactMap(\.value)
            let landings = (try? container.decodeIfPresent([String: Lenient<LandingRecord>].self, forKey: .landings)) ?? [:]
            self.landings = landings.compactMapValues(\.value)
            lossy = self.measured.count != measured.count || self.trashed.count != trashed.count || self.landings.count != landings.count
        }

        enum CodingKeys: String, CodingKey { case schema, repositories, measured, trashed, landings }

        static func == (a: State, b: State) -> Bool {
            a.schema == b.schema && a.repositories == b.repositories && a.measured == b.measured && a.trashed == b.trashed
                && a.landings == b.landings
        }
    }

    /// Decodes what it can, and nil instead of failing the whole file.
    struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    public let url: URL
    private let lock = NSLock()

    public static var defaultURL: URL {
        HibernationStore.defaultURL.deletingLastPathComponent().appendingPathComponent("worktrees.json")
    }

    public init(url: URL = WorktreeStore.defaultURL) {
        self.url = url
    }

    /// Adds repositories (their git directories) to the ones Corral looks in, drops any that
    /// are gone, and returns them all.
    @discardableResult
    public func remember(_ repositories: Set<String>) -> Set<String> {
        withState { state in
            let all = Set(state.repositories).union(repositories).filter { WorktreeCatalog.isDirectory($0) }
            state.repositories = all.sorted()
            return all
        }.value
    }

    public var measured: [String: Measured] { withState { $0.measured }.value }

    public func save(_ path: String, _ entry: Measured) {
        withState { $0.measured[path] = entry }
    }

    /// Forgets the sizes of worktrees that are gone.
    public func keepMeasurements(for paths: Set<String>) {
        withState { state in state.measured = state.measured.filter { paths.contains($0.key) } }
    }

    public var trashed: [TrashedWorktree] { withState { $0.trashed }.value }

    /// Writes down a worktree that just went to the Trash. False if it couldn't be saved (a
    /// full disk), when the caller puts the worktree straight back. Its size stays until the
    /// next look finds the folder gone, so one put back with Undo shows it straight away.
    func addTrashed(_ item: TrashedWorktree) -> Bool {
        withState { $0.trashed.append(item) }.saved
    }

    func updateTrashed(_ items: [TrashedWorktree]) {
        guard !items.isEmpty else { return }
        withState { state in
            for item in items {
                if let index = state.trashed.firstIndex(where: { $0.id == item.id }) { state.trashed[index] = item }
            }
        }
    }

    func removeTrashed(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        withState { $0.trashed.removeAll { ids.contains($0.id) } }
    }

    /// A locked read-modify-write. `saved` is false when a change couldn't be written.
    @discardableResult
    func withState<T>(_ change: (inout State) -> T) -> (value: T, saved: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockFile = open(directory.appendingPathComponent(".worktrees.lock").path, O_CREAT | O_RDWR, 0o600)
        if lockFile >= 0 { flock(lockFile, LOCK_EX) }
        defer {
            if lockFile >= 0 {
                flock(lockFile, LOCK_UN)
                close(lockFile)
            }
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let data = try? Data(contentsOf: url)
        let decoded = data.flatMap { try? decoder.decode(State.self, from: $0) }
        let original = decoded ?? State()
        let lossy = data != nil && (decoded == nil || decoded?.lossy == true)
        var state = original
        if state.schema != State.schema {
            state.schema = State.schema
            state.measured = [:]
        }
        let result = change(&state)
        guard state != original else { return (result, true) }
        // What it couldn't read is kept beside it before it's written over, once: after the
        // write it reads in full.
        if lossy, let data {
            let name = "unreadable-\(Int(Date().timeIntervalSince1970))-\(UInt16.random(in: .min ... .max)).json"
            guard (try? data.write(to: url.deletingPathExtension().appendingPathExtension(name))) != nil else { return (result, false) }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        // Write beside the file and rename over it, so a crash never leaves half a file.
        let temporary = url.appendingPathExtension("tmp")
        guard let data = try? encoder.encode(state), (try? data.write(to: temporary)) != nil else { return (result, false) }
        return (result, rename(temporary.path, url.path) == 0)
    }
}

/// Keeps worktree sizes current: finds linked worktrees, and measures and checks with git the
/// ones whose numbers are out of date. The app runs it in the background; `corral disk` runs
/// it once.
public final class WorktreeMonitor: @unchecked Sendable {
    public let store: WorktreeStore
    private let home: String
    private let dotGit: String
    private let titles: WorktreeTitles

    public init(store: WorktreeStore = .shared, home: String = NSHomeDirectory(), dotGit: String = ".git") {
        self.store = store
        self.home = home
        self.dotGit = dotGit
        titles = WorktreeTitles(home: home)
    }

    /// Every linked worktree Corral can find: in the repositories of these checkouts, in ones
    /// it has seen before, and behind agents' worktree folders. Each is named by the Claude
    /// Code session that last worked in it, when there was one.
    public func discover(_ checkouts: [Checkout]) -> [LinkedWorktree] {
        let seen = Set(checkouts.filter { $0.kind != .project }.compactMap { WorktreeCatalog.commonDir(forRepo: $0.repoPath, dotGit: dotGit) })
        let repositories = store.remember(seen.union(WorktreeCatalog.repositoriesInAgentFolders(home: home, dotGit: dotGit)))
        var worktrees = WorktreeCatalog.worktrees(in: repositories, dotGit: dotGit)
        store.keepMeasurements(for: Set(worktrees.map(\.path)))
        for index in worktrees.indices { worktrees[index].title = titles.title(for: worktrees[index].path) }
        return worktrees
    }

    /// Where each worktree's commit stands against its repository's default branch, by path.
    /// Worktrees git couldn't answer for are left out.
    public func landings(_ worktrees: [LinkedWorktree]) -> [String: Landing] {
        LandingCheck.landings(worktrees, store: store)
    }

    /// Whether a worktree needs measuring again: it never was, git or its top folder changed
    /// since, something ran in it since, git didn't answer an hour ago, or it's been a week.
    /// The app also measures a worktree again soon after its files change; the week is for
    /// changes it didn't hear about.
    public func isStale(_ worktree: LinkedWorktree, entry: WorktreeStore.Measured?, lastRunning: Date? = nil, now: Date = Date()) -> Bool {
        guard let entry else { return true }
        if entry.signature != Self.signature(of: worktree) { return true }
        if let lastRunning, lastRunning > entry.measuredAt { return true }
        // Without git there's nothing to ask, so don't walk the folder again for it.
        if !entry.git.answered, Subprocess.git != nil, now.timeIntervalSince(entry.measuredAt) > 3600 { return true }
        return now.timeIntervalSince(entry.measuredAt) > Self.backstop
    }

    /// How long a measurement is trusted when nothing says the worktree changed.
    static let backstop: TimeInterval = 7 * 86_400

    /// Measures a worktree, asks git about it, and saves both.
    public func measure(_ worktree: LinkedWorktree, now: Date = Date(), isCancelled: () -> Bool = { false }) -> WorktreeStore.Measured? {
        let signature = Self.signature(of: worktree)
        guard let usage = DiskScanner.measure(worktree.path, dotGit: dotGit, gitDirs: worktree.gitDirs, isCancelled: isCancelled) else { return nil }
        let entry = WorktreeStore.Measured(usage: usage, git: WorktreeGit.state(of: worktree, now: now), measuredAt: now, signature: signature)
        store.save(worktree.path, entry)
        return entry
    }

    /// When the worktree's folder and git's HEAD and index for it last changed.
    static func signature(of worktree: LinkedWorktree) -> String {
        [worktree.path, worktree.adminDir + "/HEAD", worktree.adminDir + "/index"].map { path in
            var status = stat()
            guard stat(path, &status) == 0 else { return "-" }
            return "\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)"
        }.joined(separator: ":")
    }
}
