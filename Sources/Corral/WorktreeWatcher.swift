import CorralCore
import Foundation

/// Finds linked worktrees and keeps what Corral says about them current in the background.
///
/// FSEvents says which worktrees changed, in their files or in git. Each is looked at again once
/// it has been left alone for a while (a minute and a half, or ten seconds while the panel is
/// open): git is asked first, a few at a time, since that's quick and decides whether it's
/// ready, then its size is measured, one at a time at low priority. Until then its row is stale.
/// While FSEvents can't be relied on, everything is, until it's looked at with the panel open.
///
/// Sizes and answers are kept between launches, so after the first time only worktrees that
/// changed are looked at again. In Low Power Mode nothing is measured, and git is asked only
/// while the panel is open. It also keeps the git entries of worktrees in the Trash in line with
/// where their folders are.
@MainActor
final class WorktreeWatcher {
    private let monitor = WorktreeMonitor()
    private var worktrees: [LinkedWorktree] = []
    private var measured: [String: WorktreeStore.Measured] = [:]
    /// Where each worktree's commit stands against its repository's default branch.
    private var landings: [String: LandingRecord] = [:]
    /// What Corral heard changed, and when it last looked.
    private var freshness = WorktreeFreshness()
    private var progress: DiskReport.Progress?
    /// Worktrees git lists under another path than the file system's, by the file system's.
    private var listed: [String: String] = [:]
    private var knownRepos = Set<String>()
    private var checkouts: [Checkout] = []
    private var ready = false
    private var loop: Task<Void, Never>?
    private var power: NSObjectProtocol?

    // Looking for worktrees.
    private var discoveredAt: Date?
    private var discovering = false
    private var discoverAgain = false
    /// When Corral first heard that a repository's list of worktrees changed since it last looked.
    private var listChangedAt: Date?

    // Looking at them.
    private var asking = false
    /// Worktrees to ask git about without waiting for them to be left alone.
    private var urgent = Set<String>()
    private var measuring = false
    /// Worktrees whose size is out of date, whatever was heard.
    private var outdated = Set<String>()
    private var comparing = false
    /// Repositories whose landings to work out again.
    private var landingsWanted = Set<String>()
    /// When a branch first moved in each repository since its landings were worked out.
    private var branchesMoved: [String: Date] = [:]
    private var landing = false
    /// When each worktree was last checked for a clean-up.
    private var checkedAt: [String: Date] = [:]
    private var publishing = false

    /// Worktrees just moved to the Trash, so a look that began before the move can't list them again.
    private var justTrashed: [String: Date] = [:]
    private var trashedPaths = Set<String>()
    /// Worktrees are in the Trash: watch for one coming back with Finder's Put Back.
    private var hasTrashed = false
    private var settledAt = Date.distantPast
    private var settling = false

    // Listening.
    private lazy var events = WorktreeEvents(
        canary: monitor.store.url.deletingLastPathComponent().appendingPathComponent("Watching", isDirectory: true).path
    ) { [weak self] batch in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(batch) } }
    } healthChanged: { [weak self] health in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.became(health) } }
    }
    /// What the event stream covers; nil until the first look.
    private var watched: WatchedFolders?
    private var health = WorktreeEvents.Health.starting
    /// The newest event heard, saved so the next launch hears what happened in between.
    private var eventsSince: UInt64 = 0
    /// The panel asks for a report every couple of seconds while it's open, and never otherwise.
    private var reportedAt = Date.distantPast

    /// Whether file changes are being heard: Corral changed a file of its own and heard about it.
    /// While they aren't, rows are only as current as the last time the panel opened.
    var isWatching: Bool { health == .working }

    /// Called when the list or a size changes.
    var onChange: () -> Void = {}
    /// Called with worktrees that came back from the Trash some other way than Undo.
    var onReturn: ([WorktreeTrash.Returned]) -> Void = { _ in }
    /// Called when a worktree left the Trash: put back in Finder, or the Trash was emptied.
    var onTrashChange: () -> Void = {}

    private var isOpen: Bool { Date().timeIntervalSince(reportedAt) < 5 }
    private var isLowPower: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }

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
                guard let self, !self.isLowPower else { return }
                self.refresh()
            }
        }
    }

    /// Notes what runs where, and looks at whatever has been left alone long enough. A
    /// repository Corral hasn't seen yet gets its worktrees looked up. Called with every
    /// snapshot: every couple of seconds while the panel is open, every ten otherwise.
    func observe(_ snapshot: Snapshot) {
        let now = Date()
        checkouts = snapshot.checkouts
        for checkout in snapshot.checkouts where checkout.kind == .worktree { freshness.noteRunning(listed[checkout.path] ?? checkout.path, at: now) }
        // A worktree put back from the Trash gets its git entry back within seconds.
        if hasTrashed, now.timeIntervalSince(settledAt) > 10 { settleTrash() }
        guard ready else { return }
        let repos = Set(snapshot.checkouts.filter { $0.kind != .project }.map(\.repoPath))
        let quiet = WorktreeFreshness.quiet(isOpen: isOpen)
        if !repos.isSubset(of: knownRepos) || listChangedAt.map({ now.timeIntervalSince($0) >= quiet }) ?? false {
            knownRepos.formUnion(repos)
            Task { await discover() }
        }
        let moved = branchesMoved.filter { now.timeIntervalSince($0.value) >= quiet }.keys
        if !moved.isEmpty, !isLowPower || isOpen { updateLandings(Set(moved)) }
        // Nobody's listening and someone's looking: what was asked a while ago counts for less.
        if health == .broken, isOpen, freshness.unheardUntil.map({ now.timeIntervalSince($0) > 300 }) ?? true { freshness.lostTrack(at: now) }
        lookAtChanged()
    }

    /// Looks at one worktree again right away, after Corral changed something about it.
    func look(at path: String) {
        urgent.insert(path)
        outdated.insert(path)
        lookAtChanged()
    }

    /// Looks again now, for Refresh.
    func refresh() {
        guard ready else { return }
        Task { await cycle() }
    }

    /// Makes sure what the panel shows is true when it opens. Every worktree's files in git are
    /// compared with when git was last asked, which takes milliseconds, and any that differ are
    /// asked about right away. While nothing is heard, that's all of them. Looks for new
    /// worktrees too, if the last look was more than a few minutes ago.
    func panelOpened() {
        reportedAt = Date()
        guard ready else { return }
        if health == .broken { freshness.lostTrack() }
        compare()
        lookAtChanged()
        if discoveredAt.map({ Date().timeIntervalSince($0) > 300 }) ?? true { Task { await discover() } }
    }

    func report(snapshot: Snapshot, processes: [ProcessRecord], hibernated: [HibernationRecord]) -> DiskReport? {
        reportedAt = Date()
        guard !worktrees.isEmpty else { return nil }
        return IdleWorktrees.report(
            worktrees, measured: measured, running: Set(snapshot.checkouts.map(\.path)), processes: processes,
            hibernated: hibernated, landings: landings.mapValues(\.landing),
            stale: freshness.stale(worktrees, measured: measured, landings: landings), progress: progress
        )
    }

    // MARK: Cleaning up

    /// Looks carefully at each worktree for the review before a clean-up, a few at a time,
    /// handing each over as it's done. Stops early when the surrounding task is cancelled.
    func check(_ items: [IdleWorktree], each: (WorktreeTrash.Checked) -> Void) async {
        await Background.each(items, limit: 4, .userInitiated, starting: { checkedAt[$0.id] = Date() }) { item in
            WorktreeTrash.check(item)
        } done: { _, checked in
            each(checked)
        }
    }

    /// Cleans up worktrees one at a time, each right after a fresh `look` at what's running.
    /// `each` hears what became of every one as it happens, and it's off the list by then. Stops
    /// between two worktrees when the surrounding task is cancelled.
    func cleanUp(
        _ checked: [WorktreeTrash.Checked],
        look: () async -> (processes: [ProcessRecord], running: [String: String]), each: (WorktreeTrash.Outcome) -> Void
    ) async -> WorktreeTrash.Result {
        let store = monitor.store
        var result = WorktreeTrash.Result()
        for check in checked {
            guard !Task.isCancelled else { break }
            let (processes, running) = await look()
            let changed = await mayHaveChanged(check.item.worktree.path)
            guard !Task.isCancelled else { break }
            let outcome = await Background.run(.userInitiated) {
                WorktreeTrash.clean(check, processes: processes, running: running, changed: changed, store: store)
            }
            switch outcome {
            case let .trashed(item):
                result.trashed.append(item)
                justTrashed[item.path] = Date()
                worktrees.removeAll { $0.path == item.path }
                onChange()
            case let .kept(kept): result.kept.append(kept)
            }
            // One that stayed may have something left to put right too.
            hasTrashed = true
            each(outcome)
        }
        return result
    }

    /// Whether anything in a worktree changed since its check, or nobody can say. First waits to
    /// hear everything that has happened so far, which takes a moment.
    private func mayHaveChanged(_ path: String) async -> Bool {
        guard let since = checkedAt[path], watched?.covers(path) == true, isWatching, await events.catchUp(within: 2) else { return true }
        // What was heard is on its way here through the main queue: let it arrive.
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        return freshness.hasChanged(path, since: since)
    }

    /// The worktrees Corral cleaned up and still has a copy of, newest first.
    func savedCopies() async -> [SavedCopy] {
        let store = monitor.store
        return await Background.run(.utility) { SavedCopies.shared.list(trashed: store.trashed) }
    }

    /// Makes a worktree again from its copy, once the Trash has been emptied.
    func restore(_ copy: SavedCopy) async -> SavedCopies.Restored {
        let result = await Background.run(.userInitiated) { SavedCopies.shared.restore(copy) }
        justTrashed[copy.path] = nil
        await cycle()
        return result
    }

    func deleteSaved(_ copy: SavedCopy) async -> Bool {
        await Background.run(.userInitiated) { SavedCopies.shared.delete(copy) }
    }

    /// Puts worktrees back where they were, back on their branches, and back on the list.
    func putBack(_ ids: Set<UUID>) async -> WorktreeTrash.PutBack {
        let store = monitor.store
        let result = await Background.run(.userInitiated) { WorktreeTrash.putBack(ids, store: store) }
        for item in result.restored + result.offBranch.map(\.worktree) + result.unlinked { justTrashed[item.path] = nil }
        // Its size may have gone while it was away: then it's measured.
        await cycle()
        return result
    }

    private func settleTrash() {
        // It waits for a move or a restore under way, which can take minutes.
        guard !settling else { return }
        settling = true
        settledAt = Date()
        let store = monitor.store
        Task {
            let (back, trashed) = await Background.run(.utility) { (WorktreeTrash.settle(store: store), store.load()?.trashed) }
            settling = false
            if let trashed {
                let paths = Set(trashed.map(\.path))
                hasTrashed = !paths.isEmpty
                if paths != trashedPaths { onTrashChange() }
                trashedPaths = paths
            }
            guard !back.isEmpty else { return }
            // Put back in Finder: on the list again, and measured.
            for item in back { justTrashed[item.worktree.path] = nil }
            onReturn(back)
            await cycle()
        }
    }

    // MARK: Looking for worktrees

    /// Looks for worktrees, tries watching again if it's broken, and looks at whatever is out
    /// of date by any measure, changes nobody told Corral about included.
    private func cycle() async {
        if health == .broken { freshness.lostTrack() }
        await discover()
        compare()
    }

    /// Finds the worktrees there are and listens to them. One look at a time; a request during
    /// one runs another after it.
    private func discover() async {
        guard !discovering else {
            discoverAgain = true
            return
        }
        discovering = true
        defer { discovering = false }
        repeat {
            discoverAgain = false
            listChangedAt = nil
            let monitor = self.monitor
            let checkouts = self.checkouts
            let (back, found, folders, stored) = await Background.run(.utility) {
                let back = WorktreeTrash.settle(store: monitor.store)
                let found = monitor.discover(checkouts)
                return (back, found, WatchedFolders(found), monitor.store.load())
            }
            for item in back { justTrashed[item.worktree.path] = nil }
            if !back.isEmpty { onReturn(back) }
            let now = Date()
            justTrashed = justTrashed.filter { now.timeIntervalSince($0.value) < 120 }
            // When the file can't be read right now, what Corral already knows still stands.
            if let stored {
                trashedPaths = Set(stored.trashed.map(\.path))
                measured = stored.measured.merging(measured) { theirs, ours in
                    var entry = theirs.measuredAt >= ours.measuredAt ? theirs : ours
                    entry.take(theirs.git)
                    entry.take(ours.git)
                    return entry
                }
            }
            // In the Trash, or moved there while this look was under way.
            worktrees = found.filter { !trashedPaths.contains($0.path) && justTrashed[$0.path] == nil }
            hasTrashed = !trashedPaths.isEmpty
            discoveredAt = now
            knownRepos.formUnion(found.map(\.repoPath))
            let paths = Set(worktrees.map(\.path))
            listed = Dictionary(worktrees.compactMap { worktree in worktree.realPath.map { ($0, worktree.path) } }, uniquingKeysWith: { first, _ in first })
            measured = measured.filter { paths.contains($0.key) }
            landings = landings.filter { paths.contains($0.key) }
            checkedAt = checkedAt.filter { paths.contains($0.key) }
            freshness.keep(paths)
            listen(to: folders)
            onChange()
            updateLandings(Set(worktrees.map(\.repoPath)))
        } while discoverAgain
        lookAtChanged()
    }

    // MARK: Looking at them

    /// Compares every worktree with how the file system had it when Corral last looked, and
    /// looks right away at the ones that differ: changes nobody heard about show up this way.
    private func compare() {
        guard !comparing else { return }
        comparing = true
        let monitor = self.monitor
        let entries = measured
        let worktrees = self.worktrees
        let limit = freshness.unheardUntil == nil ? WorktreeMonitor.backstop : WorktreeMonitor.unheardBackstop
        Task {
            let (differ, old) = await Background.run(isOpen ? .userInitiated : .utility) {
                (
                    worktrees.filter { worktree in entries[worktree.path].map { monitor.looksChanged(worktree, since: $0.git) } ?? false }.map(\.path),
                    worktrees.filter { monitor.isStale($0, entry: entries[$0.path], limit: limit) }.map(\.path)
                )
            }
            comparing = false
            freshness.noteChange(differ)
            urgent.formUnion(differ)
            outdated.formUnion(old)
            if !differ.isEmpty { onChange() }
            lookAtChanged()
        }
    }

    /// Asks git about, then measures, the worktrees that are due. Worktrees with something
    /// running in them wait until it's gone.
    private func lookAtChanged() {
        guard ready else { return }
        ask()
        if !asking { measure() }
    }

    /// Asks git about worktrees that changed, four at a time: quick, and what decides whether a
    /// row is true. In Low Power Mode only while the panel is open.
    private func ask() {
        guard !asking, isOpen || !isLowPower else { return }
        let now = Date()
        let running = Set(checkouts.map(\.path))
        let due = worktrees.filter { worktree in
            guard !worktree.isAmong(running), let entry = measured[worktree.path] else { return false }
            return urgent.contains(worktree.path) || freshness.shouldAsk(worktree.path, entry: entry, isOpen: isOpen, now: now)
        }
        guard !due.isEmpty else { return }
        asking = true
        urgent.subtract(due.map(\.path))
        let monitor = self.monitor
        Task {
            var answers: [String: GitState] = [:]
            await Background.each(due, limit: 4, isOpen ? .userInitiated : .utility, starting: { freshness.noteAsked($0.path, at: Date()) }) { worktree in
                (monitor.reread(worktree), monitor.ask(worktree))
            } done: { worktree, answer in
                guard let index = worktrees.firstIndex(where: { $0.path == worktree.path }) else { return }
                guard let reread = answer.0 else {
                    // Gone since: off the list, and the next look says what became of it.
                    worktrees.remove(at: index)
                    listChangedAt = listChangedAt ?? .distantPast
                    return
                }
                worktrees[index] = reread
                measured[worktree.path]?.take(answer.1)
                answers[worktree.path] = answer.1
                publishSoon()
            }
            asking = false
            let found = answers
            await Background.run(.utility) { monitor.store.save(found) }
            saveEvents()
            onChange()
            updateLandings(Set(due.map(\.repoPath)))
            lookAtChanged()
        }
    }

    /// Worktrees never measured go first, two at a time at utility priority so the list fills
    /// in; then ones that changed, one at a time in the background. Low Power Mode stops it
    /// between worktrees.
    private func measure() {
        guard !measuring, !isLowPower else { return }
        let now = Date()
        let running = Set(checkouts.map(\.path))
        let idle = worktrees.filter { !$0.isAmong(running) }
        // One that couldn't be measured is tried again when it's next found out of date.
        let first = idle.filter { measured[$0.path] == nil && (outdated.contains($0.path) || !freshness.wasMeasured($0.path)) }
        let due = first.isEmpty ? idle.filter { worktree in
            guard let entry = measured[worktree.path] else { return false }
            return outdated.contains(worktree.path) || freshness.shouldMeasure(worktree.path, entry: entry, isOpen: isOpen, now: now)
        } : first
        guard !due.isEmpty else { return }
        measuring = true
        if !first.isEmpty { progress = DiskReport.Progress(done: 0, total: first.count) }
        let monitor = self.monitor
        // What git said a moment ago, for the ones that didn't change since.
        let answers = measured.compactMapValues { entry in now.timeIntervalSince(entry.git.checkedAt) < 60 ? entry.git : nil }
            .filter { !freshness.hasChanged($0.key, since: $0.value.checkedAt) }
        Task {
            await Background.each(
                due, limit: first.isEmpty ? 1 : 2, first.isEmpty ? .background : .utility,
                starting: { freshness.noteMeasured($0.path, at: Date()) }, while: { !isLowPower }
            ) { worktree in
                monitor.measure(worktree, git: answers[worktree.path])
            } done: { worktree, entry in
                outdated.remove(worktree.path)
                if var entry {
                    if let known = measured[worktree.path]?.git { entry.take(known) }
                    measured[worktree.path] = entry
                }
                if let current = progress { progress = DiskReport.Progress(done: current.done + 1, total: current.total) }
                publishSoon()
            }
            await Background.run(.utility) { monitor.saveMeasured() }
            measuring = false
            progress = nil
            saveEvents()
            onChange()
            updateLandings(Set(due.map(\.repoPath)))
            lookAtChanged()
        }
    }

    /// Asks where the commits of these repositories' worktrees stand, in the background. More
    /// asked for meanwhile are taken together after it.
    private func updateLandings(_ repositories: Set<String>) {
        landingsWanted.formUnion(repositories)
        guard !landing, !landingsWanted.isEmpty else { return }
        landing = true
        let monitor = self.monitor
        Task {
            while !landingsWanted.isEmpty {
                let wanted = landingsWanted
                landingsWanted = []
                for repository in wanted { branchesMoved[repository] = nil }
                let asked = worktrees.filter { wanted.contains($0.repoPath) }
                let started = Date()
                let found = await Background.run(isOpen ? .userInitiated : .utility) { monitor.landings(asked) }
                for worktree in asked {
                    let record = found[worktree.path]
                    landings[worktree.path] = record
                    // Its branch moved without anything in the worktree changing, which changes what git says about its files.
                    if let head = measured[worktree.path]?.git.head, let record, record.head != head { freshness.noteChange([worktree.path], at: started) }
                }
                onChange()
            }
            landing = false
        }
    }

    /// Tells the panel, at most a few times a second while many worktrees are looked at.
    private func publishSoon() {
        guard !publishing else { return }
        publishing = true
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            publishing = false
            onChange()
        }
    }

    // MARK: Listening

    /// Points the event stream at the worktrees just found, or tries again if it broke. The
    /// first time after launch it picks up where the last launch left off, so changes made in
    /// between are heard; when that can't be done, nobody can say what changed.
    private func listen(to folders: WatchedFolders) {
        if watched == nil {
            if let saved = SavedEvents.load(), saved.isUsable {
                eventsSince = saved.since
                freshness.noteChange(saved.changed)
                freshness.keep(Set(worktrees.map(\.path)))
                if let until = saved.unheardUntil { freshness.lostTrack(at: until) }
            } else {
                eventsSince = WorktreeEvents.now
                freshness.lostTrack()
            }
        }
        if watched == folders, health != .broken {
            events.check()
        } else {
            watched = folders
            events.watch(folders, since: eventsSince)
        }
        saveEvents()
    }

    /// Notes what changed. It's looked at once it has been left alone.
    private func heard(_ batch: WorktreeEvents.Batch) {
        let now = Date()
        if batch.everything {
            freshness.lostTrack(at: now)
            for worktree in worktrees { branchesMoved[worktree.repoPath] = branchesMoved[worktree.repoPath] ?? now }
        }
        freshness.noteChange(batch.worktrees, at: now)
        for repository in batch.repositories { branchesMoved[repository] = branchesMoved[repository] ?? now }
        if batch.listChanged { listChangedAt = listChangedAt ?? now }
        eventsSince = batch.latest
        saveEvents()
    }

    private func became(_ new: WorktreeEvents.Health) {
        // Anything may have happened unheard, up to now.
        if new == .broken || health == .broken { freshness.lostTrack() }
        health = new
        saveEvents()
        onChange()
    }

    private func saveEvents() {
        guard watched != nil, let volume = WorktreeEvents.volume else { return }
        SavedEvents(
            since: eventsSince, volume: volume, changed: freshness.unasked(measured).sorted(), unheardUntil: freshness.unheardUntil
        ).save()
    }
}

/// Where the event stream had got to, and which worktrees still needed looking at, when Corral
/// last noted it. Kept in the app's defaults; the CLI asks git each time instead.
private struct SavedEvents: Codable {
    var since: UInt64
    /// The volume's event history this id belongs to. A new history starts its ids over.
    var volume: String
    var changed: [String]
    var unheardUntil: Date?

    private static let key = "worktreeEvents"

    static func load() -> SavedEvents? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SavedEvents.self, from: $0) }
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    /// The history is still the one it came from, and the id isn't from its future.
    var isUsable: Bool {
        since > 0 && since <= WorktreeEvents.now && volume == WorktreeEvents.volume
    }
}
