import CoreServices
import Foundation

/// The folders Corral listens to for the worktrees it found, and what a change in each means.
/// A worktree's own folder says its files changed. Its repository's `worktrees` folder says git
/// did something in one of them (a commit, a checkout), or that one was added or removed. The
/// repository's `refs` folder says a branch moved, so what has landed may have changed.
///
/// FSEvents gives paths with symlinks resolved, so that's how the folders are kept.
public struct WatchedFolders: Sendable, Equatable {
    /// Each folder, and the worktree Corral lists it as.
    private var worktrees: [String: String] = [:]
    /// Each worktree's entry in its repository, and the worktree.
    private var entries: [String: String] = [:]
    /// The repositories' `worktrees` folders.
    private var lists = Set<String>()
    /// The worktrees' own paths, as Corral lists them.
    private var listed = Set<String>()
    /// The folders their branches are in, and the repository each belongs to.
    private var branches: [String: String] = [:]

    /// Resolves every path, so not on the main thread.
    public init(_ found: [LinkedWorktree]) {
        for worktree in found {
            listed.insert(worktree.path)
            worktrees[WorktreeCatalog.resolved(worktree.path)] = worktree.path
            let entry = WorktreeCatalog.resolved(worktree.adminDir)
            entries[entry] = worktree.path
            guard lists.insert(Paths.parent(entry)).inserted else { continue }
            let common = Paths.parent(Paths.parent(entry))
            // A reftable repository keeps its branches in a folder of tables.
            for folder in ["refs", "reftable"] where WorktreeCatalog.isDirectory(common + "/" + folder) {
                branches[common + "/" + folder] = worktree.repoPath
            }
        }
    }

    public var isEmpty: Bool { worktrees.isEmpty }

    /// Whether changes in this worktree, listed by this path, are listened for.
    public func covers(_ worktree: String) -> Bool { listed.contains(worktree) }

    var all: [String] { Array(worktrees.keys) + lists + branches.keys }

    /// Adds what a change at `path` means to `batch`. `isUnclear` is for an event that only says
    /// something at or below the path changed.
    func note(_ path: String, isUnclear: Bool, in batch: inout WorktreeEvents.Batch) {
        var folder = path[...]
        while folder.count > 1, folder.hasSuffix("/") { folder = folder.dropLast() }
        let start = String(folder)
        while true {
            let name = String(folder)
            if let worktree = worktrees[name] ?? entries[name] {
                batch.worktrees.insert(worktree)
                return
            }
            if let repository = branches[name] {
                batch.repositories.insert(repository)
                return
            }
            if lists.contains(name) {
                // The list itself, or an entry Corral doesn't know yet.
                batch.listChanged = true
                if isUnclear, start == name { batch.worktrees.formUnion(below(name)) }
                return
            }
            guard let slash = folder.lastIndex(of: "/"), slash != folder.startIndex else { break }
            folder = folder[..<slash]
        }
        // Something above the folders: everything under it, or everything when it's unclear which.
        let inside = below(start)
        batch.worktrees.formUnion(inside)
        for (folder, repository) in branches where Paths.contains(start, folder) { batch.repositories.insert(repository) }
        if inside.isEmpty, isUnclear { batch.everything = true }
    }

    private func below(_ folder: String) -> [String] {
        worktrees.filter { Paths.contains(folder, $0.key) }.map(\.value) + entries.filter { Paths.contains(folder, $0.key) }.map(\.value)
    }
}

/// One FSEvents stream over the folders of the worktrees Corral found, saying which of them
/// changed. When FSEvents can't say what did (it dropped events, or its ids started over), it
/// says so, and everything might have.
///
/// A stream can start, report success and never hear a thing: with `WatchRoot`, FSEvents holds
/// about 13 file descriptors for each folder and goes silent once the app's 256 run out. So it's
/// never taken on trust. A folder of Corral's own is in the stream too, and Corral writes to it
/// after starting: when that isn't heard, watching is broken, and whoever listens is told.
public final class WorktreeEvents: @unchecked Sendable {
    /// What changed since the last batch.
    public struct Batch: Sendable, Equatable {
        /// Worktrees whose files changed, or that git did something in.
        public var worktrees: Set<String> = []
        /// Repositories where a branch moved.
        public var repositories: Set<String> = []
        /// A worktree was added to a repository or removed from it.
        public var listChanged = false
        /// Events were lost, so anything may have changed.
        public var everything = false
        /// The newest event heard, to start from next time.
        public var latest: UInt64 = 0

        public init() {}
    }

    public enum Health: Sendable, Equatable {
        /// Started, and not heard anything yet.
        case starting
        case working
        /// It couldn't start, or Corral's own change wasn't heard.
        case broken
    }

    /// Where streams are opened, closed and hurried along, one thing at a time.
    private let control = DispatchQueue(label: "io.github.khoinguyenpham04.corral.worktree-events", qos: .utility)
    /// Where events arrive. Not the same queue, since hurrying waits for them to.
    private let arrivals = DispatchQueue(label: "io.github.khoinguyenpham04.corral.worktree-events.arrivals", qos: .utility)
    private let canary: String
    private let latency: TimeInterval
    private let patience: TimeInterval
    private let flags: FSEventStreamCreateFlags
    private let deliver: @Sendable (Batch) -> Void
    private let healthChanged: @Sendable (Health) -> Void

    /// Used only on `control`.
    private var stream: FSEventStreamRef?
    private var started = false

    /// Used on both queues, one at a time.
    private struct State {
        var folders = WatchedFolders([])
        var canaryFolder = ""
        /// Which stream this is about, counting up.
        var stream = 0
        /// FSEvents has given what happened before this stream opened. Until then, what happens
        /// now can arrive ahead of it.
        var isPastHistory = false
        /// Corral's own changes made since this stream opened, and the ones it heard.
        var made = Set<String>()
        var canariesHeard = Set<String>()
        var latest: UInt64 = 0
        var health = Health.starting
        /// Who's waiting to hear a change of Corral's own.
        var waiting: [Wait] = []
        var asks = 0
    }

    private struct Wait {
        var id: Int
        /// The folder made for it. Each change has one of its own, since the event of an earlier
        /// change in the same folder can come late and pass for this one's.
        var folder: String
        var done: @Sendable (Bool) -> Void
    }

    private let lock = NSLock()
    private var state = State()

    /// `canary` is a folder of Corral's own, made if it isn't there. FSEvents holds changes back
    /// for up to `latency` seconds to give them in one go; Corral's own not being heard for
    /// `patience` means it's broken.
    public convenience init(
        canary: String, latency: TimeInterval = 5, patience: TimeInterval = 15,
        deliver: @escaping @Sendable (Batch) -> Void, healthChanged: @escaping @Sendable (Health) -> Void
    ) {
        self.init(canary: canary, latency: latency, patience: patience, extraFlags: 0, deliver: deliver, healthChanged: healthChanged)
    }

    init(
        canary: String, latency: TimeInterval, patience: TimeInterval, extraFlags: Int,
        deliver: @escaping @Sendable (Batch) -> Void, healthChanged: @escaping @Sendable (Health) -> Void
    ) {
        self.canary = canary
        self.latency = latency
        self.patience = patience
        // Neither FileEvents, since a folder is all that's needed, nor WatchRoot, which is what
        // takes the descriptors. A worktree that's moved or deleted is noticed another way. The
        // first change after a quiet spell comes at once, and only what follows is held back.
        flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | extraFlags)
        self.deliver = deliver
        self.healthChanged = healthChanged
    }

    deinit { close() }

    /// The newest event there is right now, to start listening from.
    public static var now: UInt64 { FSEventsGetCurrentEventId() }

    /// Watches exactly these folders. The first stream starts from `since`; later ones carry on
    /// from the last event heard, so a change while the list was being swapped, or while nothing
    /// was heard, isn't missed.
    public func watch(_ folders: WatchedFolders, since: UInt64) {
        control.async { [self] in
            close()
            lock.withLock {
                if state.latest == 0 { state.latest = since }
                state.folders = folders
            }
            guard !folders.isEmpty else { return }
            set(.starting)
            if open() {
                probe()
            } else {
                close()
                set(.broken)
            }
        }
    }

    /// Checks that changes are still being heard.
    public func check() {
        control.async { [self] in
            if stream != nil { probe() }
        }
    }

    /// Waits until every change made before now has been delivered: Corral makes one more, and
    /// changes come in order. Takes a twentieth of a second or so. False when watching doesn't
    /// work, or when it isn't heard within `limit`, so nobody can say.
    public func catchUp(within limit: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            control.async { [self] in
                guard stream != nil, lock.withLock({ state.health }) == .working else {
                    continuation.resume(returning: false)
                    return
                }
                hurry(askCanary(within: limit) { continuation.resume(returning: $0) })
            }
        }
    }

    public func stop() {
        control.sync {
            close()
            lock.withLock { state.folders = WatchedFolders([]) }
        }
    }

    // MARK: On the control queue

    /// The stream's way back here, which doesn't keep this alive.
    private final class Relay {
        weak var events: WorktreeEvents?
        init(_ events: WorktreeEvents) { self.events = events }
    }

    private func open() -> Bool {
        try? FileManager.default.createDirectory(atPath: canary, withIntermediateDirectories: true)
        // A change that was never heard leaves its folder behind.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: canary)) ?? [] where UUID(uuidString: name) != nil {
            try? FileManager.default.removeItem(atPath: canary + "/" + name)
        }
        let canaryFolder = WorktreeCatalog.resolved(canary)
        let relay = Relay(self)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(relay).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                return UnsafeRawPointer(Unmanaged<Relay>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                guard let info else { return }
                Unmanaged<Relay>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let (folders, since) = lock.withLock {
            state.canaryFolder = canaryFolder
            state.isPastHistory = false
            state.made = []
            state.canariesHeard = []
            return (state.folders.all + [canaryFolder], state.latest)
        }
        let created = withExtendedLifetime(relay) {
            FSEventStreamCreate(nil, Self.callback, &context, folders as CFArray, since, latency, flags)
        }
        guard let created else { return false }
        stream = created
        FSEventStreamSetDispatchQueue(created, arrivals)
        started = FSEventStreamStart(created)
        return started
    }

    private func close() {
        if let stream {
            if started { FSEventStreamStop(stream) }
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        started = false
        let unheard = lock.withLock {
            state.stream += 1
            defer { state.waiting = [] }
            return state.waiting
        }
        for wait in unheard { wait.done(false) }
    }

    /// Makes sure this stream hears Corral's own change, or says it's broken.
    private func probe() {
        let stream = lock.withLock { state.stream }
        askCanary(within: patience) { [weak self] heard in
            // Closed in the meantime: that says nothing about the next one.
            guard let self, !heard, lock.withLock({ state.stream }) == stream else { return }
            set(.broken)
        }
    }

    /// Changes something in Corral's own folder, and says whether that was heard in time. An
    /// answer that comes later still counts for whether watching works.
    @discardableResult
    private func askCanary(within limit: TimeInterval, _ done: @escaping @Sendable (Bool) -> Void) -> Int {
        let (id, folder) = lock.withLock {
            state.asks += 1
            let folder = state.canaryFolder + "/" + UUID().uuidString
            state.made.insert(folder)
            state.waiting.append(Wait(id: state.asks, folder: folder, done: done))
            return (state.asks, folder)
        }
        guard (try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)) != nil,
              (try? Data().write(to: URL(fileURLWithPath: folder + "/canary"))) != nil
        else {
            settle(id, false)
            return id
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit) { [weak self] in self?.settle(id, false) }
        return id
    }

    /// Asks FSEvents not to hold back what it has while someone is waiting. Only the call that
    /// waits for it to arrive does that reliably.
    private func hurry(_ id: Int) {
        guard let stream, lock.withLock({ state.waiting.contains { $0.id == id } }) else { return }
        FSEventStreamFlushSync(stream)
        control.asyncAfter(deadline: .now() + 0.01) { [weak self] in self?.hurry(id) }
    }

    // MARK: On either queue

    private func set(_ health: Health) {
        let isNew = lock.withLock {
            defer { state.health = health }
            return state.health != health
        }
        if isNew { healthChanged(health) }
    }

    private func settle(_ id: Int, _ heard: Bool) {
        let wait = lock.withLock { state.waiting.firstIndex { $0.id == id }.map { state.waiting.remove(at: $0) } }
        wait?.done(heard)
    }

    // MARK: As events arrive

    private static let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
        guard let info, let events = Unmanaged<Relay>.fromOpaque(info).takeUnretainedValue().events else { return }
        let list = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray) as? [String] ?? []
        events.handle((0..<min(count, list.count)).map { (list[$0], flags[$0], ids[$0]) })
    }

    private func handle(_ events: [(path: String, flags: FSEventStreamEventFlags, id: FSEventStreamEventId)]) {
        let flag = { (value: Int) in FSEventStreamEventFlags(value) }
        let dropped = flag(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
        let (folders, canaryFolder) = lock.withLock { (state.folders, state.canaryFolder) }
        var batch = Batch()
        var latest: UInt64 = 0
        var canariesHeard = Set<String>()
        var isPastHistory = false
        for event in events {
            if event.flags & flag(kFSEventStreamEventFlagEventIdsWrapped) != 0 {
                latest = event.id
                batch.everything = true
                continue
            }
            // Only marks where the past ends: its id isn't an event's.
            if event.flags & flag(kFSEventStreamEventFlagHistoryDone) != 0 {
                isPastHistory = true
                continue
            }
            latest = max(latest, event.id)
            if event.flags & dropped != 0 {
                batch.everything = true
            } else if Paths.contains(canaryFolder, event.path) {
                canariesHeard.insert(event.path.hasSuffix("/") ? String(event.path.dropLast()) : event.path)
            } else {
                folders.note(event.path, isUnclear: event.flags & flag(kFSEventStreamEventFlagMustScanSubDirs) != 0, in: &batch)
            }
        }
        let startsOver = events.contains { $0.flags & flag(kFSEventStreamEventFlagEventIdsWrapped) != 0 }
        let (heard, foldersHeard) = lock.withLock { () -> ([Int], Set<String>) in
            state.latest = startsOver ? latest : max(state.latest, latest)
            batch.latest = state.latest
            state.canariesHeard.formUnion(canariesHeard.intersection(state.made))
            state.isPastHistory = state.isPastHistory || isPastHistory
            guard state.isPastHistory else { return ([], []) }
            defer { state.canariesHeard = [] }
            state.made.subtract(state.canariesHeard)
            return (state.waiting.filter { state.canariesHeard.contains($0.folder) }.map(\.id), state.canariesHeard)
        }
        deliver(batch)
        // Whoever waited hears after the batch, so they know of everything before it.
        for id in heard { settle(id, true) }
        guard !foldersHeard.isEmpty else { return }
        // One heard after its time ran out still proves the stream works.
        set(.working)
        for folder in foldersHeard { try? FileManager.default.removeItem(atPath: folder) }
    }

    /// The event history of the volume the home folder is on.
    public static let volume: String? = {
        var status = stat()
        guard stat(NSHomeDirectory(), &status) == 0, let uuid = FSEventsCopyUUIDForDevice(status.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }()
}
