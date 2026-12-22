import CorralCore
import CoreServices
import Foundation

/// Finds linked worktrees and keeps their sizes current in the background: two at a time
/// while some have never been measured, one at a time after that, at low priority, and not at
/// all in Low Power Mode. Sizes are kept between launches, so after the first time only
/// worktrees that changed get measured again. FSEvents says which ones changed: a worktree is
/// measured again once its files have been left alone for a minute and a half, including
/// changes made while Corral wasn't running. It also keeps the git entries of worktrees in
/// the Trash in line with where their folders are.
@MainActor
final class WorktreeWatcher {
    private let monitor = WorktreeMonitor()
    private var worktrees: [LinkedWorktree] = []
    private var measured: [String: WorktreeStore.Measured] = [:]
    /// Where each worktree's commit stands against its repository's default branch.
    private var landings: [String: Landing] = [:]
    private var landingsAsked = 0
    private var landingsTask: Task<Void, Never>?
    private var progress: DiskReport.Progress?
    /// When each worktree last had something running in it, to measure it again once it's idle.
    private var lastRunning: [String: Date] = [:]
    private var knownRepos = Set<String>()
    private var checkouts: [Checkout] = []
    /// Worktrees just moved to the Trash, so a look that began before the move can't list them again.
    private var justTrashed: [String: Date] = [:]
    /// Worktrees are in the Trash: watch for one coming back with Finder's Put Back.
    private var hasTrashed = false
    private var settledAt = Date.distantPast
    private var loop: Task<Void, Never>?
    private var power: NSObjectProtocol?
    private var ready = false
    private var discoveredAt: Date?
    private var cycling = false
    private var again = false
    private var wantsDiscover = false
    private lazy var events = WorktreeEvents { [weak self] batch in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(batch) } }
    }
    /// The worktree folders the event stream covers; nil until the first look.
    private var watching: Set<String>?
    /// The newest event heard, saved so the next launch hears what happened in between.
    private var eventsSince: FSEventStreamEventId = 0
    /// Worktrees whose files changed since they were last measured, with when they last
    /// changed, or the distant past for changes made while Corral wasn't running.
    private var changed: [String: Date] = [:]
    private var sweep: Task<Void, Never>?
    private var sweepAt: Date?
    /// How long a worktree's files are left alone before it's measured again.
    static let quiet: TimeInterval = 90
    /// Called when the list or a size changes.
    var onChange: () -> Void = {}
    /// Called with worktrees that came back from the Trash some other way than Undo.
    var onReturn: ([WorktreeTrash.Returned]) -> Void = { _ in }

    func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            // Let launch settle first.
            try? await Task.sleep(for: .seconds(8))
            self?.ready = true
            while !Task.isCancelled {
                await self?.cycle()
                try? await Task.sleep(for: .seconds(30 * 60))
            }
        }
        // Measuring waits out Low Power Mode, and picks up again once it's off.
        power = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if !ProcessInfo.processInfo.isLowPowerModeEnabled { self?.refresh() }
            }
        }
    }

    /// Notes what runs where. A repository Corral hasn't seen yet gets its worktrees looked up.
    func observe(_ snapshot: Snapshot) {
        let now = Date()
        checkouts = snapshot.checkouts
        var busy = false
        for checkout in snapshot.checkouts where checkout.kind == .worktree {
            lastRunning[checkout.path] = now
            // Still in use: it's measured once it has been left alone a while after that.
            if changed[checkout.path] != nil {
                changed[checkout.path] = now
                busy = true
            }
        }
        if busy, sweep == nil { armSweep() }
        // A worktree put back from the Trash gets its git entry back within seconds.
        if hasTrashed, now.timeIntervalSince(settledAt) > 10 { settleTrash() }
        let repos = Set(snapshot.checkouts.filter { $0.kind != .project }.map(\.repoPath))
        guard !repos.isSubset(of: knownRepos) else { return }
        knownRepos.formUnion(repos)
        if ready { Task { await cycle() } }
    }

    /// Looks again now, for Refresh.
    func refresh() {
        guard ready else { return }
        Task { await cycle() }
    }

    /// Looks again when the panel opens, if the last look was more than a few minutes ago, so
    /// a worktree made or removed since shows up.
    func panelOpened() {
        guard ready, discoveredAt.map({ Date().timeIntervalSince($0) > 300 }) ?? true else { return }
        Task { await cycle() }
    }

    func report(snapshot: Snapshot, processes: [ProcessRecord], hibernated: [HibernationRecord]) -> DiskReport? {
        guard !worktrees.isEmpty else { return nil }
        return IdleWorktrees.report(
            worktrees, measured: measured, running: Set(snapshot.checkouts.map(\.path)), processes: processes,
            hibernated: hibernated, landings: landings, progress: progress
        )
    }

    /// Looks carefully at each worktree for the review before a clean-up, a few at a time,
    /// handing each over as it's done. Stops early when the surrounding task is cancelled.
    func check(_ items: [IdleWorktree], each: (WorktreeTrash.Checked) -> Void) async {
        for item in items where !Task.isCancelled {
            each(await Self.background(.userInitiated) { WorktreeTrash.check(item) })
        }
    }

    /// Cleans up worktrees one at a time, each right after a fresh `look` at what's running.
    /// `each` hears what became of every one as it happens.
    func cleanUp(
        _ checked: [WorktreeTrash.Checked], hibernated: [HibernationRecord],
        look: () async -> (processes: [ProcessRecord], running: [String: String]), each: (WorktreeTrash.Outcome) -> Void
    ) async -> WorktreeTrash.Result {
        let store = monitor.store
        var result = WorktreeTrash.Result()
        for check in checked {
            let (processes, running) = await look()
            let outcome = await Self.background(.userInitiated) {
                WorktreeTrash.clean(check, processes: processes, running: running, hibernated: hibernated, changed: true, store: store)
            }
            switch outcome {
            case let .trashed(item):
                result.trashed.append(item)
                justTrashed[item.path] = Date()
                worktrees.removeAll { $0.path == item.path }
                hasTrashed = true
            case let .kept(kept): result.kept.append(kept)
            }
            each(outcome)
        }
        return result
    }

    /// The worktrees Corral cleaned up and still has a copy of, newest first.
    func savedCopies() async -> [SavedCopy] {
        let store = monitor.store
        return await Self.background(.utility) { SavedCopies.shared.list(trashed: store.trashed) }
    }

    /// Makes a worktree again from its copy, once the Trash has been emptied.
    func restore(_ copy: SavedCopy) async -> SavedCopies.Restored {
        let result = await Self.background(.userInitiated) { SavedCopies.shared.restore(copy) }
        justTrashed[copy.path] = nil
        await discover()
        refresh()
        return result
    }

    func deleteSaved(_ copy: SavedCopy) async -> Bool {
        await Self.background(.userInitiated) { SavedCopies.shared.delete(copy) }
    }

    /// Puts worktrees back where they were, back on their branches, and back on the list.
    func putBack(_ ids: Set<UUID>) async -> WorktreeTrash.PutBack {
        let store = monitor.store
        let result = await Self.background(.userInitiated) { WorktreeTrash.putBack(ids, store: store) }
        for item in result.restored + result.offBranch.map(\.worktree) + result.unlinked { justTrashed[item.path] = nil }
        await discover()
        // Its size may have gone while it was away.
        refresh()
        return result
    }

    private func settleTrash() {
        settledAt = Date()
        let store = monitor.store
        Task {
            let (back, remaining) = await Self.background(.utility) { (WorktreeTrash.settle(store: store), store.trashed.count) }
            hasTrashed = remaining > 0
            guard !back.isEmpty else { return }
            // Put back in Finder: on the list again, and measured.
            for item in back { justTrashed[item.worktree.path] = nil }
            onReturn(back)
            await cycle()
        }
    }

    /// Looks for worktrees, then measures the ones that need it.
    private func cycle() async {
        wantsDiscover = true
        await pass()
    }

    /// Looks for worktrees if asked to, then measures the ones that need it. One pass at a
    /// time; a request during a pass runs another after it.
    private func pass() async {
        guard !cycling else {
            again = true
            return
        }
        cycling = true
        defer { cycling = false }
        repeat {
            again = false
            if wantsDiscover {
                wantsDiscover = false
                await discover()
            }
            if !ProcessInfo.processInfo.isLowPowerModeEnabled { await measureStale() }
        } while again
    }

    private func discover() async {
        let monitor = self.monitor
        let checkouts = self.checkouts
        let (back, found, sizes, trashed) = await Self.background(.utility) {
            let back = WorktreeTrash.settle(store: monitor.store)
            return (back, monitor.discover(checkouts), monitor.store.measured, monitor.store.trashed.map(\.path))
        }
        for item in back { justTrashed[item.worktree.path] = nil }
        if !back.isEmpty { onReturn(back) }
        let now = Date()
        justTrashed = justTrashed.filter { now.timeIntervalSince($0.value) < 120 }
        // In the Trash, or moved there while this look was under way.
        let hidden = Set(trashed).union(justTrashed.keys)
        worktrees = found.filter { !hidden.contains($0.path) }
        measured = sizes
        hasTrashed = !trashed.isEmpty
        discoveredAt = now
        knownRepos.formUnion(found.map(\.repoPath))
        watch()
        onChange()
        updateLandings()
    }

    /// Asks where each worktree's commit stands, in the background. A newer request replaces
    /// one still waiting its turn.
    private func updateLandings() {
        landingsAsked += 1
        let ask = landingsAsked
        let previous = landingsTask
        landingsTask = Task {
            await previous?.value
            guard ask == landingsAsked else { return }
            let monitor = self.monitor
            let worktrees = self.worktrees
            landings = await Self.background(.utility) { monitor.landings(worktrees) }
            onChange()
        }
    }

    /// Worktrees never measured go first, two at a time at utility priority so the list fills
    /// in; then ones that changed, one at a time in the background. Low Power Mode stops it
    /// between worktrees. Worktrees with something running in them wait until it's gone.
    private func measureStale() async {
        let monitor = self.monitor
        let now = Date()
        let running = Set(checkouts.map(\.path))
        let stale = worktrees.filter {
            !running.contains($0.path)
                && (changed[$0.path].map { now.timeIntervalSince($0) >= Self.quiet } ?? false
                    || monitor.isStale($0, entry: measured[$0.path], lastRunning: lastRunning[$0.path], now: now))
        }
        guard !stale.isEmpty else { return }
        let unmeasured = Set(stale.filter { measured[$0.path] == nil }.map(\.path))
        var queue = ArraySlice(stale.sorted { unmeasured.contains($0.path) && !unmeasured.contains($1.path) })
        if !unmeasured.isEmpty { progress = DiskReport.Progress(done: 0, total: unmeasured.count) }

        await withTaskGroup(of: (LinkedWorktree, Date, WorktreeStore.Measured?).self) { group in
            var inFlight = 0
            func fill() {
                while let worktree = queue.first, !ProcessInfo.processInfo.isLowPowerModeEnabled {
                    let first = unmeasured.contains(worktree.path)
                    guard inFlight < (first ? 2 : 1) else { return }
                    queue.removeFirst()
                    inFlight += 1
                    let started = Date()
                    group.addTask { (worktree, started, await Self.background(first ? .utility : .background) { monitor.measure(worktree) }) }
                }
            }
            fill()
            for await (worktree, started, entry) in group {
                inFlight -= 1
                if let entry { measured[worktree.path] = entry }
                // Changes made while it was being measured get it measured again.
                if let last = changed[worktree.path], last <= started { changed[worktree.path] = nil }
                if unmeasured.contains(worktree.path), let current = progress {
                    progress = DiskReport.Progress(done: current.done + 1, total: current.total)
                }
                onChange()
                fill()
            }
        }
        progress = nil
        saveEvents()
        onChange()
        updateLandings()
    }

    // MARK: File events

    /// Points the event stream at the worktrees just found. The first time after launch it
    /// picks up where the last launch left off, so worktrees that changed in between are
    /// measured again; when that can't be worked out, every worktree is.
    private func watch() {
        let roots = Set(worktrees.map(\.path))
        changed = changed.filter { roots.contains($0.key) }
        guard roots != watching else { return }
        if watching == nil {
            if let saved = SavedEvents.load(), saved.isUsable {
                eventsSince = saved.since
                for path in saved.changed where roots.contains(path) { changed[path] = .distantPast }
            } else {
                eventsSince = FSEventsGetCurrentEventId()
                for path in roots { changed[path] = .distantPast }
            }
        }
        watching = roots
        events.watch(roots, since: eventsSince)
        saveEvents()
    }

    /// Notes which worktrees changed, and measures each once it has been left alone.
    private func heard(_ batch: WorktreeEvents.Batch) {
        guard let watching else { return }
        let now = Date()
        for root in batch.everything ? watching : batch.roots.intersection(watching) { changed[root] = now }
        eventsSince = batch.latest
        saveEvents()
        armSweep()
    }

    /// Wakes when the next changed worktree will have been left alone long enough, and measures it.
    private func armSweep() {
        let now = Date()
        guard let next = changed.values.map({ $0.addingTimeInterval(Self.quiet) }).filter({ $0 > now }).min() else { return }
        if sweep != nil, let sweepAt, sweepAt <= next { return }
        sweep?.cancel()
        sweepAt = next
        sweep = Task { [weak self] in
            try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow + 1))
            guard !Task.isCancelled, let self else { return }
            sweep = nil
            sweepAt = nil
            await pass()
            armSweep()
        }
    }

    private func saveEvents() {
        guard watching != nil, let volume = WorktreeEvents.volume else { return }
        SavedEvents(since: eventsSince, volume: volume, changed: changed.keys.sorted()).save()
    }

    private nonisolated static func background<T: Sendable>(_ priority: DispatchQoS.QoSClass, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: priority).async { continuation.resume(returning: work()) }
        }
    }
}

/// Where the event stream had got to, and which worktrees still needed measuring, when Corral
/// last noted it. Kept in the app's defaults; the CLI only reads what was measured.
private struct SavedEvents: Codable {
    var since: FSEventStreamEventId
    /// The volume's event history this id belongs to. A new history starts its ids over.
    var volume: String
    var changed: [String]

    private static let key = "worktreeEvents"

    static func load() -> SavedEvents? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SavedEvents.self, from: $0) }
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    /// The history is still the one it came from, and the id isn't from its future.
    var isUsable: Bool {
        since > 0 && since <= FSEventsGetCurrentEventId() && volume == WorktreeEvents.volume
    }
}

/// One FSEvents stream over the folders of the worktrees Corral found, saying which of them
/// had anything inside change. When FSEvents can't say exactly what changed (it dropped events,
/// its ids started over, or a folder above a worktree moved), it reports the worktrees it
/// might have been, or all of them.
final class WorktreeEvents: @unchecked Sendable {
    struct Batch: Sendable {
        var roots: Set<String>
        var everything: Bool
        var latest: FSEventStreamEventId
    }

    private let queue = DispatchQueue(label: "io.github.khoinguyenpham04.corral.worktree-events", qos: .utility)
    private let deliver: @Sendable (Batch) -> Void
    // Used only on `queue`.
    private var roots = Set<String>()
    private var stream: FSEventStreamRef?
    private var latest: FSEventStreamEventId = 0

    init(deliver: @escaping @Sendable (Batch) -> Void) {
        self.deliver = deliver
    }

    /// Watches exactly these folders. The first stream starts from `since`; later ones carry on
    /// from the last event heard, so a change while the list was being swapped isn't missed.
    func watch(_ newRoots: Set<String>, since: FSEventStreamEventId) {
        queue.async { [self] in
            if let stream {
                latest = max(latest, FSEventStreamGetLatestEventId(stream))
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
            if latest == 0 { latest = since }
            roots = newRoots
            guard !newRoots.isEmpty else { return }
            var context = FSEventStreamContext(
                version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
            )
            let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
            guard let created = FSEventStreamCreate(nil, Self.callback, &context, Array(newRoots) as CFArray, latest, 5.0, flags) else { return }
            FSEventStreamSetDispatchQueue(created, queue)
            FSEventStreamStart(created)
            stream = created
        }
    }

    private static let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
        guard let info else { return }
        let events = Unmanaged<WorktreeEvents>.fromOpaque(info).takeUnretainedValue()
        let list = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray) as? [String] ?? []
        events.handle((0..<min(count, list.count)).map { (list[$0], flags[$0], ids[$0]) })
    }

    private func handle(_ events: [(path: String, flags: FSEventStreamEventFlags, id: FSEventStreamEventId)]) {
        let flag = { (value: Int) in FSEventStreamEventFlags(value) }
        let dropped = flag(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
        let unclear = flag(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
        var hit = Set<String>()
        var everything = false
        for event in events {
            if event.flags & flag(kFSEventStreamEventFlagEventIdsWrapped) != 0 {
                latest = event.id
                everything = true
                continue
            }
            latest = max(latest, event.id)
            if event.flags & flag(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
            if event.flags & dropped != 0 {
                everything = true
                continue
            }
            if let root = root(of: event.path) {
                hit.insert(root)
                continue
            }
            // Something above the worktrees: each worktree under it, or all when it's unclear which.
            let folder = event.path.hasSuffix("/") ? event.path : event.path + "/"
            let inside = roots.filter { $0.hasPrefix(folder) }
            if !inside.isEmpty {
                hit.formUnion(inside)
            } else if event.flags & unclear != 0 {
                everything = true
            }
        }
        deliver(Batch(roots: hit, everything: everything, latest: latest))
    }

    /// The watched folder this path is in, if any.
    private func root(of path: String) -> String? {
        var candidate = Substring(path)
        if candidate.count > 1, candidate.hasSuffix("/") { candidate = candidate.dropLast() }
        while true {
            if roots.contains(String(candidate)) { return String(candidate) }
            guard let slash = candidate.lastIndex(of: "/"), slash != candidate.startIndex else { return nil }
            candidate = candidate[..<slash]
        }
    }

    /// The event history of the volume the home folder is on.
    static let volume: String? = {
        var status = stat()
        guard stat(NSHomeDirectory(), &status) == 0, let uuid = FSEventsCopyUUIDForDevice(status.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }()
}
