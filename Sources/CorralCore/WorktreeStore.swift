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

        /// Keeps whichever of two answers from git is newer, since asking and measuring go on side
        /// by side, and never one from an older Corral over a full one. One from the future was
        /// asked for before the clock was set back, so its date says nothing.
        public mutating func take(_ other: GitState) {
            let soon = Date().addingTimeInterval(5)
            if (git.checkedAt > soon) != (other.checkedAt > soon) {
                if git.checkedAt > soon { git = other }
                return
            }
            if git.isFromOlderCorral || (!other.isFromOlderCorral && other.checkedAt >= git.checkedAt) { git = other }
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

    /// What's been measured and what's in the Trash, read once. Nil when the file is there but
    /// couldn't be read, so nobody takes that for nothing measured and nothing in the Trash.
    public func load() -> (measured: [String: Measured], trashed: [TrashedWorktree])? {
        var read = false
        let value = withState(reading: { read = true }) { ($0.measured, $0.trashed) }.value
        return read ? value : nil
    }

    public func save(_ path: String, _ entry: Measured) { save([path: entry]) }

    public func save(_ entries: [String: Measured]) {
        guard !entries.isEmpty else { return }
        withState { state in
            for (path, entry) in entries {
                var entry = entry
                // Git may have been asked again while its size was being measured.
                if let known = state.measured[path]?.git { entry.take(known) }
                state.measured[path] = entry
            }
        }
    }

    /// Writes down what git just said about worktrees that have been measured, leaving their sizes.
    public func save(_ answers: [String: GitState]) {
        guard !answers.isEmpty else { return }
        withState { state in
            for (path, git) in answers { state.measured[path]?.take(git) }
        }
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

    /// The file as it is. Nil means it's there but couldn't be read right now (Corral is out of
    /// file descriptors, or may not open it), which is no reason to start over.
    private func contents() -> Data?? {
        do {
            return .some(try Data(contentsOf: url))
        } catch {
            var status = stat()
            return lstat(url.path, &status) != 0 && errno == ENOENT ? .some(nil) : nil
        }
    }

    /// A locked read-modify-write. `saved` is false when a change couldn't be written, or when
    /// what's there couldn't be read, which leaves the file alone. `reading` hears that it could.
    @discardableResult
    func withState<T>(reading: () -> Void = {}, _ change: (inout State) -> T) -> (value: T, saved: Bool) {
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
        guard let data = contents() else {
            var state = State()
            return (change(&state), state == State())
        }
        reading()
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
    /// Measurements not written down yet, and when some last were.
    private let lock = NSLock()
    private var unsaved: [String: WorktreeStore.Measured] = [:]
    private var savedAt = Date.distantPast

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
        for index in worktrees.indices { worktrees[index].title = titles.title(for: worktrees[index]) }
        return worktrees
    }

    /// Where each worktree's commit stands against its repository's default branch, by path, and
    /// the commit that's about. Worktrees git couldn't answer for are left out.
    public func landings(_ worktrees: [LinkedWorktree]) -> [String: LandingRecord] {
        LandingCheck.landings(worktrees, store: store)
    }

    /// Whether a worktree needs measuring again: it never was, git or its top folder changed
    /// since, something ran in it since, git didn't answer an hour ago, an older Corral measured
    /// it, or it's been longer than `limit`. The app also measures a worktree again soon after
    /// its files change; the limit is for changes it didn't hear about.
    public func isStale(
        _ worktree: LinkedWorktree, entry: WorktreeStore.Measured?, lastRunning: Date? = nil, limit: TimeInterval = backstop, now: Date = Date()
    ) -> Bool {
        guard let entry, !entry.git.isFromOlderCorral else { return true }
        if let lastRunning, lastRunning > entry.measuredAt { return true }
        // Without git there's nothing to ask, so don't walk the folder again for it.
        if !entry.git.answered || entry.git.hasUnknownChanges, Subprocess.git != nil, now.timeIntervalSince(entry.git.checkedAt) > 3600 { return true }
        return isSizeStale(worktree, entry: entry, limit: limit, now: now)
    }

    /// Whether its size may be out of date, whatever git says: it was never measured, git or its
    /// top folder changed since, or it's been longer than `limit`.
    public func isSizeStale(_ worktree: LinkedWorktree, entry: WorktreeStore.Measured?, limit: TimeInterval = backstop, now: Date = Date()) -> Bool {
        guard let entry else { return true }
        return entry.signature != Self.signature(of: worktree) || now.timeIntervalSince(entry.measuredAt) > limit
    }

    /// Whether something about a worktree changed since git was asked, without asking: the file
    /// system says when its folder and git's files for it last changed. Three quick looks, so
    /// it's fast for a thousand worktrees, but an edit further down doesn't show.
    public func looksChanged(_ worktree: LinkedWorktree, since git: GitState) -> Bool {
        git.signature != WorktreeGit.signature(of: worktree)
    }

    /// How long a measurement is trusted when nothing says the worktree changed.
    public static let backstop: TimeInterval = 7 * 86_400
    /// The same when nobody was listening for changes.
    public static let unheardBackstop: TimeInterval = 86_400

    /// Asks git about a worktree without measuring it. The caller saves the answer.
    public func ask(_ worktree: LinkedWorktree, now: Date = Date()) -> GitState {
        WorktreeGit.state(of: worktree, now: now)
    }

    /// The worktree as git's files say it is now: its branch, whether it's locked, what it's in
    /// the middle of. Nil when it's gone.
    public func reread(_ worktree: LinkedWorktree) -> LinkedWorktree? {
        guard var now = WorktreeCatalog.worktree(admin: worktree.adminDir, repoPath: worktree.repoPath), now.path == worktree.path else { return nil }
        now.title = worktree.title
        return now
    }

    /// Measures a worktree, asks git about it unless `git` already has the answer, and saves both.
    /// The file holds every worktree, so while many are measured it's written every couple of
    /// seconds rather than after each; call `saveMeasured` after the last.
    public func measure(
        _ worktree: LinkedWorktree, git: GitState? = nil, now: Date = Date(), isCancelled: () -> Bool = { false }
    ) -> WorktreeStore.Measured? {
        let signature = Self.signature(of: worktree)
        guard let usage = DiskScanner.measure(worktree.path, dotGit: dotGit, gitDirs: worktree.gitDirs, isCancelled: isCancelled) else { return nil }
        let entry = WorktreeStore.Measured(usage: usage, git: git ?? WorktreeGit.state(of: worktree, now: now), measuredAt: now, signature: signature)
        let due = lock.withLock { () -> [String: WorktreeStore.Measured] in
            unsaved[worktree.path] = entry
            guard abs(savedAt.timeIntervalSinceNow) > 2 else { return [:] }
            defer { (unsaved, savedAt) = ([:], Date()) }
            return unsaved
        }
        store.save(due)
        return entry
    }

    /// Writes down what's been measured and isn't yet.
    public func saveMeasured() {
        store.save(lock.withLock {
            defer { unsaved = [:] }
            return unsaved
        })
    }

    /// The report for `corral disk`, which hears of no changes between runs and so looks for
    /// itself, several worktrees at once: at the size of any whose size is out of date or more
    /// than a day old, and with git at every one that could be ready or worth a review.
    /// `running` are the checkouts something runs in. One that something else holds anyway
    /// keeps the answer it has, if that's a full one, and says it's stale.
    public func report(
        _ worktrees: [LinkedWorktree], running: Set<String>, processes: [ProcessRecord], hibernated: [HibernationRecord],
        now: Date = Date(), measuring: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) -> DiskReport {
        let idle = worktrees.filter { !$0.isAmong(running) }
        var known = store.measured
        let outdated = idle.filter { isSizeStale($0, entry: known[$0.path], limit: Self.unheardBackstop, now: now) }
        let counter = NSLock()
        nonisolated(unsafe) var done = 0
        let entries = LandingCheck.concurrentMap(outdated) { worktree in
            let entry = measure(worktree)
            counter.withLock {
                done += 1
                measuring(done, outdated.count)
            }
            return entry
        }
        saveMeasured()
        var asked = Set<String>()
        for (worktree, entry) in zip(outdated, entries) {
            guard let entry else { continue }
            known[worktree.path] = entry
            asked.insert(worktree.path)
        }
        let occupied = IdleWorktrees.Occupied(IdleWorktrees.foreign(processes), hibernated)
        let rest = idle.filter { worktree in
            guard !asked.contains(worktree.path), let entry = known[worktree.path] else { return false }
            return !entry.git.answered || entry.git.isFromOlderCorral || entry.git.hasUnknownChanges
                || IdleWorktrees.holds(worktree, usage: entry.usage, git: nil, occupied: occupied).isEmpty
        }
        var answers: [String: GitState] = [:]
        for (worktree, git) in zip(rest, LandingCheck.concurrentMap(rest) { ask($0) }) { answers[worktree.path] = git }
        store.save(answers)
        for (path, git) in answers { known[path]?.git = git }
        asked.formUnion(answers.keys)

        let landings = landings(idle)
        let stale = idle.filter { worktree in
            guard asked.contains(worktree.path) else { return true }
            // Committed to between the two questions.
            guard let head = known[worktree.path]?.git.head, let landing = landings[worktree.path] else { return false }
            return landing.head != head
        }
        return IdleWorktrees.report(
            idle, measured: known, running: running, processes: processes, hibernated: hibernated, landings: landings.mapValues(\.landing),
            stale: Set(stale.map(\.path))
        )
    }

    /// When the worktree's folder and git's HEAD and index for it last changed.
    static func signature(of worktree: LinkedWorktree) -> String {
        WorktreeGit.signature([worktree.path, worktree.adminDir + "/HEAD", worktree.adminDir + "/index"])
    }
}
