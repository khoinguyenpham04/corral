import AppKit
import CorralCore
import CorralUI
import Foundation
import SwiftUI

/// Owns the sampling loop and every action the panel, menu, CLI-shared store and notifications
/// can take. Samples every 2 s while the panel is open and every 10 s otherwise.
@MainActor
final class AppStore {
    let settings = CorralSettings()
    let model: PanelModel
    let demo: Bool
    var onSnapshot: (Snapshot) -> Void = { _ in }

    private let engine = Engine()
    private let store = HibernationStore.shared
    private let resumer = Resumer()
    private let alerts = Alerts()
    private var loop: Task<Void, Never>?
    private var toastDismissal: Task<Void, Never>?
    /// The newest sample while the panel is hidden; the panel only re-renders when it's on screen.
    private var pending: (snapshot: Snapshot, records: [HibernationRecord])?
    private(set) var latest: Snapshot = .empty
    private let activity = ActivityLog.shared
    private var activityStamp: Date?
    /// Sessions auto-hibernate tried and couldn't stop.
    private var autoFailed: Set<String> = []
    private let worktrees = WorktreeWatcher()
    /// The process table from the last sample, for what's working in idle worktrees.
    private var processes: [ProcessRecord] = []
    private var volumeCheckedAt: Date?
    /// Corral has looked for worktrees at least once, so finding none means there are none.
    private var looked = false
    /// Looks inside the worktrees under review, one after another.
    private var checking: Task<Void, Never>?
    /// What each look found, which the move needs.
    private var checks: [String: WorktreeTrash.Checked] = [:]
    /// When the panel closed with a review open.
    private var reviewHiddenAt: Date?
    private var prunedChoices = false
    /// The last move to the Trash's toast, shown again if the panel closed before it came.
    private var lastTrash: (toast: Toast, at: Date)?
    private(set) lazy var updates = Updates(settings: settings, model: model)

    var panelVisible = false {
        didSet {
            guard panelVisible != oldValue else { return }
            if panelVisible, let pending {
                model.now = Date()
                model.snapshot = pending.snapshot
                model.hibernated = pending.records
                self.pending = nil
            }
            if panelVisible {
                worktrees.panelOpened()
                if let lastTrash, Date().timeIntervalSince(lastTrash.at) < 120 {
                    self.lastTrash = nil
                    show(lastTrash.toast, notifyIfHidden: false, seconds: 12)
                }
                publishDisk()
                refreshSavedCopies()
                reopenReview()
                reloadActivity()
                model.opensAtLogin = LoginItem.isEnabled
                model.commandLineToolPath = CommandLineTool.installedAt.map { Format.path($0.path) }
            } else {
                model.disarm()
                // It hid under the pointer, which never said it left.
                model.holdsToast = false
                model.pointsAtList = false
                reviewHiddenAt = model.review == nil ? nil : Date()
            }
            restartLoop()
        }
    }

    init(demo: Bool) {
        self.demo = demo
        model = PanelModel(settings: settings)
        model.showsWelcome = !demo && !UserDefaults.standard.bool(forKey: "welcomeDismissed")
        model.diskNudgeHiddenUntil = UserDefaults.standard.object(forKey: "diskNudgeHiddenUntil") as? Date
        if demo {
            model.snapshot = PreviewData.snapshot()
            model.hibernated = PreviewData.hibernated()
            model.activity = PreviewData.activity()
            model.disk = PreviewData.disk()
            model.savedCopies = PreviewData.savedCopies()
        }
        var actions = PanelActions()
        actions.hibernate = { [weak self] groups in self?.hibernate(groups) }
        actions.stop = { [weak self] groups in self?.stop(groups) }
        actions.confirmStop = { [weak self] scope, groups in self?.confirmStop(scope, groups) }
        actions.open = { link in if let url = URL(string: link) { NSWorkspace.shared.open(url) } }
        actions.wake = { [weak self] records in self?.wake(records) }
        actions.forget = { [weak self] records in self?.forget(records) }
        actions.trash = { [weak self] item in self?.trash(item) }
        actions.review = { [weak self] items in self?.review(items) }
        actions.cancelReview = { [weak self] in self?.cancelReview() }
        actions.cleanUp = { [weak self] in self?.cleanUp() }
        actions.restore = { [weak self] copy in self?.restore(copy) }
        actions.revealSaved = { [weak self] copy in self?.revealSaved(copy) }
        actions.deleteSaved = { [weak self] copy in self?.deleteSaved(copy) }
        actions.reveal = { path in NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        actions.openTerminal = { [weak self] path in self?.resumer.openTerminal(at: path, preferred: self?.settings.resumeTerminal ?? "auto") }
        actions.copy = { [weak self] text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            self?.show(Toast(message: "Copied", detail: Format.path(text)), notifyIfHidden: false, seconds: self?.model.review == nil ? 6 : 1.5)
        }
        actions.refresh = { [weak self] in
            self?.restartLoop()
            self?.worktrees.refresh()
        }
        actions.setOpenAtLogin = { [weak self] enabled in
            LoginItem.set(enabled)
            self?.model.opensAtLogin = LoginItem.isEnabled
        }
        actions.installCommandLineTool = { [weak self] in self?.installCommandLineTool() }
        actions.installUpdate = { [weak self] release in self?.installUpdate(release) }
        actions.checkForUpdates = { [weak self] in
            guard let self else { return }
            show(Toast(message: "Checking for updates…"), notifyIfHidden: false)
            Task {
                let status = await self.updates.check()
                self.show(Toast(message: status), notifyIfHidden: false)
            }
        }
        actions.undo = { [weak self] action in self?.undo(action) }
        actions.sendFeedback = { NSWorkspace.shared.open(UpdateCheck.feedback) }
        actions.quit = { NSApp.terminate(nil) }
        model.actions = actions
    }

    func start() {
        restartLoop()
        guard !demo else { return }
        updates.start()
        worktrees.onChange = { [weak self] in
            self?.looked = true
            self?.publishDisk()
        }
        worktrees.onReturn = { [weak self] returned in self?.announce(returned) }
        worktrees.onTrashChange = { [weak self] in
            if self?.panelVisible == true { self?.refreshSavedCopies() }
        }
        worktrees.start()
    }

    /// Hands over to the installer, which quits Corral and opens the new version. Without an
    /// installer (a development build), opens the release page instead.
    func installUpdate(_ release: UpdateCheck.Release) {
        guard UpdateCheck.installer != nil else {
            NSWorkspace.shared.open(release.page)
            return
        }
        model.installing = true
        show(Toast(message: "Installing Corral \(release.version)", detail: "Corral will quit and reopen in a moment."), notifyIfHidden: false)
        updates.install(release) { [weak self] reason in
            self?.model.installing = false
            self?.show(Toast(message: "Couldn't install the update", detail: reason))
            NSWorkspace.shared.open(release.page)
        }
    }

    private func installCommandLineTool() {
        do {
            let link = try CommandLineTool.install()
            model.commandLineToolPath = Format.path(link.path)
            let onPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains { $0 == link.deletingLastPathComponent().path }
            show(Toast(
                message: "Added corral to \(Format.path(link.deletingLastPathComponent().path))",
                detail: onPath ? "Try corral ls in a new terminal tab." : "Add that folder to your PATH, then try corral ls."
            ), notifyIfHidden: false)
        } catch {
            show(Toast(message: "Couldn't add the corral command", detail: error.localizedDescription), notifyIfHidden: false)
        }
    }

    private func restartLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let fast = self?.panelVisible ?? false
                try? await Task.sleep(for: fast ? .seconds(2) : .seconds(10))
            }
        }
    }

    func refresh() async {
        if demo {
            model.now = Date()
            onSnapshot(model.snapshot)
            return
        }
        let snapshot = await engine.snapshot()
        processes = await engine.processTable()
        let running = Set(snapshot.agents.compactMap { $0.agent?.sessionID })
        let records = store.reconcile(runningSessions: running)
        latest = snapshot
        worktrees.observe(snapshot)
        if panelVisible {
            // On screen, a new sample moves things into place rather than jumping: numbers
            // roll, the bar's pieces resize, rows that come or go fade and the rest slide.
            withAnimation(Motion.data) {
                model.now = Date()
                model.snapshot = snapshot
                model.hibernated = records
                reloadActivity()
            }
            publishDisk()
        } else {
            pending = (snapshot, records)
        }
        onSnapshot(snapshot)
        alerts.evaluate(snapshot: snapshot, idle: settings.readOnly ? [] : model.idleAgents(in: snapshot), settings: settings)
        await autoHibernate(snapshot)
    }

    /// Rereads the activity log when it changed, which the CLI can do too.
    private func reloadActivity() {
        guard !demo else { return }
        let stamp = activity.modified
        guard stamp != activityStamp else { return }
        activityStamp = stamp
        model.activity = activity.recent(limit: 50)
    }

    /// Idle worktrees and their sizes, and the disk's free space, on screen when the panel is.
    private func publishDisk() {
        guard panelVisible, !demo else { return }
        let report = worktrees.report(snapshot: latest, processes: processes, hibernated: model.hibernated) ?? (looked ? DiskReport(worktrees: []) : nil)
        model.measured(report)
        pruneChoices()
        if volumeCheckedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            volumeCheckedAt = Date()
            let volume = VolumeSpace.home()
            if volume != model.volume { model.volume = volume }
        }
    }

    /// Read-only mode promises that nothing gets stopped or moved, whatever asks.
    private func refuseIfReadOnly(_ nothing: String = "Nothing was stopped.") -> Bool {
        guard settings.readOnly else { return false }
        show(Toast(message: "Read-only mode is on", detail: "\(nothing) Change it in Settings."))
        return true
    }

    // MARK: Actions

    /// What a hibernate did: the records it saved, the agents that didn't stop, and the agents
    /// left running because they started working since the panel last looked.
    private struct HibernateResult {
        var records: [HibernationRecord] = []
        var failed: [ProcessGroup] = []
        var busy: [ProcessGroup] = []

        var freed: UInt64 { records.reduce(0) { $0 + $1.memory } }

        var notes: [String] {
            var notes: [String] = []
            if !failed.isEmpty { notes.append("\(Format.names(failed.map(\.displayTitle))) didn't stop") }
            if !busy.isEmpty {
                notes.append("\(Format.names(busy.map(\.displayTitle))) started working, so \(busy.count == 1 ? "it's" : "they're") still running")
            }
            return notes
        }
    }

    func hibernate(_ groups: [ProcessGroup], source: ActivityEntry.Source = .panel) {
        guard !refuseIfReadOnly() else { return }
        let targets = groups.filter(model.canHibernate)
        guard !targets.isEmpty else { return }
        if demo {
            let freed = targets.reduce(0) { $0 + $1.memory }
            show(Toast(message: "Hibernated \(targets.count == 1 ? "1 agent" : "\(targets.count) agents") · freed \(Format.bytes(freed))", detail: Format.names(targets.map(\.displayTitle), limit: 1)))
            return
        }
        Task {
            let result = await hibernateNow(targets, source: source)
            if source == .auto {
                // Don't try again every few seconds on an agent that won't stop.
                autoFailed.formUnion(result.failed.compactMap { $0.agent?.sessionID })
                if !result.records.isEmpty {
                    Notifier.shared.post(
                        id: "auto-hibernate",
                        title: "Hibernated \(result.records.count) idle agent\(result.records.count == 1 ? "" : "s") · freed \(Format.bytes(result.freed))",
                        body: "\(Format.names(result.records.map(\.title), limit: 3)), idle over \(settings.autoHibernateHours) h. Wake them from Corral.",
                        offerHibernate: false
                    )
                } else if let toast = toast(for: result) {
                    show(toast)
                }
            } else if let toast = toast(for: result) {
                show(toast)
            }
            await refresh()
        }
    }

    /// Looks again right before stopping anything, so an agent that started working since the
    /// last sample is left alone. Meanwhile its row says "Hibernating…" and can't be clicked again.
    private func hibernateNow(_ targets: [ProcessGroup], source: ActivityEntry.Source) async -> HibernateResult {
        guard !targets.isEmpty else { return HibernateResult() }
        let ids = Set(targets.map(\.id))
        model.stopping.formUnion(ids)
        defer { model.stopping.subtract(ids) }
        let fresh = await engine.snapshot()
        let current = fresh.agents.filter { ids.contains($0.id) }
        let ready = current.filter { $0.agent?.state != .working }
        let records = await Hibernator.hibernate(ready, in: fresh, source: source, store: store)
        // In place before the toast, so its Undo finds them.
        model.hibernated = store.all()
        let saved = Set(records.compactMap(\.sessionID))
        return HibernateResult(
            records: records,
            failed: ready.filter { !($0.agent?.sessionID.map(saved.contains) ?? false) },
            busy: current.filter { $0.agent?.state == .working }
        )
    }

    /// "Hibernated 3 agents · freed 2.1 GB", naming them underneath, with Undo.
    private func toast(for result: HibernateResult) -> Toast? {
        let records = result.records
        guard !records.isEmpty else {
            guard !result.notes.isEmpty else { return nil }
            return Toast(message: result.failed.isEmpty ? "Nothing to hibernate" : "Couldn't hibernate", detail: result.notes.joined(separator: " · "))
        }
        let count = result.failed.isEmpty
            ? (records.count == 1 ? "1 agent" : "\(records.count) agents")
            : "\(records.count) of \(records.count + result.failed.count) agents"
        return Toast(
            message: "Hibernated \(count) · freed \(Format.bytes(result.freed))",
            detail: result.notes.isEmpty ? Format.names(records.map(\.title), limit: 1) : result.notes.joined(separator: " · "),
            action: .wake(records.map(\.id)), actionTitle: "Undo"
        )
    }

    func hibernateIdle(source: ActivityEntry.Source) {
        hibernate(model.idleAgents(in: latest), source: source)
    }

    /// Stops groups the user confirmed in the panel. Resumable agents hibernate instead, and
    /// anything another app or tool owns is left alone. One toast sums it all up.
    func stop(_ groups: [ProcessGroup]) {
        guard !refuseIfReadOnly() else { return }
        let resumable = groups.filter(model.canHibernate)
        let others = groups.filter { model.policy(for: $0) == .stop && !model.stopping.contains($0.id) }
        guard !resumable.isEmpty || !others.isEmpty else { return }
        if demo {
            let names = others.map(\.displayTitle)
            show(Toast(message: "Stopped \(others.count == 1 ? names[0] : "\(others.count) servers") · freed \(Format.bytes(others.reduce(0) { $0 + $1.memory }))"))
            return
        }
        let ids = Set(others.map(\.id))
        model.stopping.formUnion(ids)
        let snapshot = latest
        Task {
            async let hibernation = hibernateNow(resumable, source: .panel)
            async let stillRunning = ProcessStopper.stop(others, in: snapshot, source: .panel)
            let (result, failed) = await (hibernation, stillRunning)
            model.stopping.subtract(ids)
            if let toast = stopToast(others, failed: failed, hibernation: result) { show(toast) }
            await refresh()
        }
    }

    private func stopToast(_ others: [ProcessGroup], failed: [ProcessGroup], hibernation: HibernateResult) -> Toast? {
        guard !others.isEmpty else { return toast(for: hibernation) }
        let failedIDs = Set(failed.map(\.id))
        let stopped = others.filter { !failedIDs.contains($0.id) }
        let records = hibernation.records
        var notes = hibernation.notes
        if !failed.isEmpty { notes.insert("\(Format.names(failed.map(\.displayTitle))) didn't stop", at: 0) }
        guard !stopped.isEmpty || !records.isEmpty else {
            return Toast(message: "Couldn't stop \(Format.names(failed.map(\.displayTitle), limit: 1))", detail: "\(failed.count == 1 ? "It's" : "They're") still running.")
        }
        var parts: [String] = []
        if !stopped.isEmpty {
            parts.append("Stopped " + (!failed.isEmpty ? "\(stopped.count) of \(others.count) servers" : others.count == 1 ? stopped[0].displayTitle : "\(stopped.count) servers"))
        }
        if !records.isEmpty {
            parts.append((parts.isEmpty ? "Hibernated " : "hibernated ") + (records.count == 1 ? "1 agent" : "\(records.count) agents"))
        }
        let freed = stopped.reduce(0) { $0 + $1.memory } + hibernation.freed
        return Toast(
            message: parts.joined(separator: " and ") + " · freed \(Format.bytes(freed))",
            detail: notes.isEmpty ? (stopped.count > 1 && records.isEmpty ? Format.names(stopped.map(\.displayTitle), limit: 1) : nil) : notes.joined(separator: " · "),
            action: records.isEmpty ? nil : .wake(records.map(\.id)), actionTitle: records.isEmpty ? nil : "Undo"
        )
    }

    /// Asks in a dialog that lists what will stop, then stops it. For the row menu's "Stop
    /// Everything Here…", where nothing was confirmed in place.
    func confirmStop(_ scope: String, _ groups: [ProcessGroup]) {
        guard !refuseIfReadOnly() else { return }
        let resumable = groups.filter(model.canHibernate)
        let others = groups.filter { model.policy(for: $0) == .stop }
        let left = groups.count - resumable.count - others.count
        guard !resumable.isEmpty || !others.isEmpty else {
            show(Toast(message: "Nothing here can be stopped from Corral", detail: "Its apps and tools own what's running."))
            return
        }
        var lines: [String] = []
        if !others.isEmpty {
            let listed = others.prefix(4).map { "\($0.displayTitle) (\(Format.bytes($0.memory)))" }
            lines.append("Stops \(Format.names(listed + (others.count > 4 ? ["\(others.count - 4) more"] : []), limit: 5)). They won't restart on their own, and unsaved work in them is lost.")
        }
        if !resumable.isEmpty {
            lines.append("Hibernates \(Format.names(resumable.map(\.displayTitle), limit: 3)). You can wake \(resumable.count == 1 ? "it" : "them") later.")
        }
        if left > 0 {
            lines.append("Leaves \(left == 1 ? "1 thing" : "\(left) things") running that \(left == 1 ? "is" : "are") working, or that another app owns.")
        }
        guard confirm("Stop \(scope)?", detail: lines.joined(separator: "\n\n"), button: others.count + resumable.count == 1 ? "Stop" : "Stop All")
        else { return }
        stop(groups)
    }

    func wake(_ records: [HibernationRecord]) {
        guard !records.isEmpty else { return }
        Task { await wakeNow(records) }
    }

    private func wakeNow(_ records: [HibernationRecord]) async {
        // A tab is free to type into when nothing but its shell is running on its tty.
        let table = demo ? [] : await engine.processTable()
        let busy = Set(table.filter { $0.tty?.isEmpty == false && Classifier.classify($0) != .shell }.compactMap(\.tty))
        var copied = false
        var failed: [HibernationRecord] = []
        for record in records {
            switch resumer.resume(record, preferred: settings.resumeTerminal, ttyIsBusy: { tty in busy.contains(tty) }) {
            case .copied: copied = true
            case .failed: failed.append(record)
            case .opened: break
            }
        }
        // A session that didn't resume keeps its record, so Wake can be tried again.
        let woken = records.filter { !failed.contains($0) }
        if !demo {
            model.hibernated = store.remove(Set(woken.map(\.id)))
            activity.append(woken.map { ActivityEntry(.woke, $0, source: .panel) })
            reloadActivity()
        } else {
            model.hibernated.removeAll { woken.contains($0) }
        }
        if !failed.isEmpty {
            show(Toast(
                message: "Couldn't wake \(Format.names(failed.map(\.title), limit: 1))",
                detail: "\(failed.count == 1 ? "It stays" : "They stay") in the list, so you can try again."
            ))
        } else if copied {
            show(Toast(message: "Resume command copied · paste it in a terminal"))
        } else if records.count == 1, records[0].host.bundleID == "com.anthropic.claudefordesktop" {
            // Some Claude Desktop builds ignore session links, so say where to look.
            show(Toast(message: "Pick “\(records[0].title.prefix(32))” in Claude Desktop to continue"))
        } else {
            show(Toast(message: records.count == 1 ? "Waking \(records[0].title)" : "Waking \(records.count) sessions"))
        }
    }

    /// Takes sessions off the Hibernated list, with Undo. Their agents still have them.
    func forget(_ records: [HibernationRecord]) {
        guard !records.isEmpty else { return }
        if demo {
            model.hibernated.removeAll { records.contains($0) }
        } else {
            model.hibernated = store.remove(Set(records.map(\.id)))
            activity.append(records.map { ActivityEntry(.forgot, $0, source: .panel) })
            reloadActivity()
        }
        show(Toast(
            message: records.count == 1 ? "Removed \(records[0].title)" : "Removed \(records.count) sessions",
            detail: "Still in \(records.count == 1 ? "its agent's" : "their agents'") history",
            action: .restore(records), actionTitle: "Undo"
        ), notifyIfHidden: false)
    }

    /// A toast's Undo, from its button or ⌘Z.
    func undo(_ action: Toast.Action) {
        switch action {
        case let .wake(ids):
            wake((demo ? model.hibernated : store.all()).filter { ids.contains($0.id) })
        case let .restore(records):
            if demo { model.hibernated += records } else { model.hibernated = store.add(records) }
        case let .putBack(ids):
            Task { await putBack(ids) }
        }
    }

    /// ⌘Z in the panel: the Undo of the toast on screen, if it has one.
    func undoLast() {
        guard let action = model.toast?.action else { return }
        model.toast = nil
        undo(action)
    }

    // MARK: Worktrees

    /// Forgets what was checked or unchecked about worktrees that are gone, once per launch.
    private func pruneChoices() {
        guard !prunedChoices, looked, let report = model.disk, !settings.diskChoices.isEmpty else { return }
        prunedChoices = true
        let choices = settings.diskChoices
        let listed = Set(report.worktrees.map(\.id))
        Task {
            let kept = await Task.detached(priority: .utility) {
                DiskChoices.pruned(choices, listed: listed) { DiskChoices.mayExist($0) }
            }.value
            // Only what was looked at: something may have been checked meanwhile.
            for path in choices.keys where kept[path] == nil { settings.diskChoices[path] = nil }
        }
    }

    private func refreshSavedCopies() {
        guard !demo else { return }
        Task {
            let copies = await worktrees.savedCopies()
            if copies != model.savedCopies { withAnimation(Motion.layout) { model.savedCopies = copies } }
        }
    }

    // MARK: Cleaning up

    /// Opens the review with these worktrees and looks inside each while the person reads.
    func review(_ items: [IdleWorktree]) {
        guard !refuseIfReadOnly("Nothing was moved."), model.cleaning == nil else { return }
        let targets = items.filter { $0.canTrash && !model.trashing.contains($0.id) }
        guard !targets.isEmpty else {
            show(Toast(message: "Nothing here can move right now", detail: items.first?.holds.first { !$0.isSaveable }?.reason), notifyIfHidden: false)
            return
        }
        model.open(CleanUpReview(rows: targets.map { CleanUpReview.Row(item: $0) }))
        check(targets)
    }

    private func check(_ targets: [IdleWorktree]) {
        checking?.cancel()
        checks = [:]
        if demo {
            checking = Task {
                for item in targets {
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled else { return }
                    model.finish(item.id, PreviewData.check(item))
                }
                announceReview()
            }
            return
        }
        checking = Task {
            await worktrees.check(targets) { found in
                guard !Task.isCancelled else { return }
                checks[found.id] = found
                model.finish(found.id, outlook(for: found), item: found.item)
            }
            guard !Task.isCancelled else { return }
            announceReview()
        }
    }

    /// Whether a worktree that was looked into can go, as far as anyone knows now: nothing wrong
    /// with it, and nothing working in it by the last sample, two seconds old at most. The move
    /// asks all of this once more.
    private func outlook(for found: WorktreeTrash.Checked) -> CleanUpReview.Check {
        if let problem = found.problem { return .stays(problem) }
        let item = found.item
        let holds = IdleWorktrees.holds(
            item.worktree, usage: item.usage, git: item.git, processes: IdleWorktrees.foreign(processes), hibernated: model.hibernated, running: Self.running(latest)
        )
        if let hold = holds.first(where: { !$0.isSaveable }) { return .stays(hold.reason) }
        return .ready(found.plan)
    }

    /// What runs where, by path.
    private static func running(_ snapshot: Snapshot) -> [String: String] {
        Dictionary(snapshot.checkouts.map { ($0.path, $0.groups.first?.displayTitle ?? "Something") }, uniquingKeysWith: { first, _ in first })
    }

    private func announceReview() {
        guard let review = model.review else { return }
        AccessibilityNotification.Announcement("\(DiskText.summary(review)). \(DiskText.saves(review))").post()
    }

    func cancelReview() {
        guard model.cleaning == nil else { return }
        checking?.cancel()
        checks = [:]
        model.closeReview()
    }

    /// A review left open when the panel closed is still there a moment later, say after a look
    /// in Finder. Later than that it may be out of date, so it closes.
    private func reopenReview() {
        guard let hidden = reviewHiddenAt else { return }
        reviewHiddenAt = nil
        guard model.cleaning == nil, model.review != nil else { return }
        if Date().timeIntervalSince(hidden) > 120 { cancelReview() } else { model.review?.openedAt = Date() }
    }

    /// Moves what the review has left checked, one worktree at a time, on the same page.
    func cleanUp() {
        guard !refuseIfReadOnly("Nothing was moved."), model.cleaning == nil, let review = model.review, review.accepts() else { return }
        checking?.cancel()
        let going = review.going
        let found = checks
        checks = [:]
        model.startCleaning()
        Task {
            await move(going.map { ($0.item, found[$0.id]) })
            model.finishCleaning()
            if !panelVisible, model.review != nil { reviewHiddenAt = Date() }
        }
    }

    /// A row's Trash button, clicked twice: a look inside first, like any other. If there's
    /// anything uncommitted in it, anything that wouldn't be saved, or a reason it can't go, the
    /// review opens with what was found instead of moving it.
    func trash(_ item: IdleWorktree) {
        guard !refuseIfReadOnly("Nothing was moved."), model.cleaning == nil, item.canTrash, !model.trashing.contains(item.id) else { return }
        withAnimation(Motion.swap) { _ = model.trashing.insert(item.id) }
        Task {
            var outcome = CleanUpReview.Check.stays("Corral couldn't check it.")
            var check: WorktreeTrash.Checked?
            if demo {
                outcome = PreviewData.check(item)
            } else {
                await worktrees.check([item]) { found in
                    check = found
                    outcome = outlook(for: found)
                }
            }
            if case let .ready(plan) = outcome, plan.changes == 0, plan.leftOut.isEmpty {
                await move([(item, check)])
            } else {
                model.trashing.remove(item.id)
                // Another review may have opened meanwhile, and it isn't this one's to replace.
                if model.review == nil {
                    checks = check.map { [item.id: $0] } ?? [:]
                    model.open(CleanUpReview(rows: [CleanUpReview.Row(item: check?.item ?? item, check: outcome)]))
                    if !panelVisible { reviewHiddenAt = Date() }
                } else {
                    var why = "It has files to go over first. Review it once you're done here."
                    if case let .stays(reason) = outcome { why = reason }
                    show(Toast(message: "Kept it where it is", detail: "\(item.worktree.label): \(why)"))
                }
            }
        }
    }

    /// Moves worktrees to the Trash one at a time, each after a fresh look at what's running, and
    /// writes each one down as it happens. One toast sums it up, with Undo.
    private func move(_ items: [(item: IdleWorktree, check: WorktreeTrash.Checked?)]) async {
        let ids = Set(items.map(\.item.id))
        model.trashing.formUnion(ids)
        var moved: [(worktree: TrashedWorktree, label: String)] = []
        var kept: [(label: String, reason: String)] = []
        for (item, check) in items {
            // Stop finishes the one that's moving, and so does turning on read-only mode.
            if model.stopsCleaning || settings.readOnly { break }
            model.startMoving(item.id)
            let label = item.worktree.label
            var reason: String?
            switch await moveOne(item, check) {
            case let .trashed(worktree):
                moved.append((worktree, label))
                // A worktree made there later is another one.
                settings.diskChoices[item.id] = nil
            case let .kept(stayed):
                kept.append((label, stayed.reason))
                reason = stayed.reason
            }
            model.finishMoving(item.id, kept: reason)
            model.trashing.remove(item.id)
            reloadActivity()
            publishDisk()
        }
        model.trashing.subtract(ids)
        refreshSavedCopies()

        var (message, detail) = DiskText.result(moved: moved.map { ($0.label, ($0.worktree.savedChanges ?? 0) + ($0.worktree.savedIgnored ?? 0), $0.worktree.branch) }, kept: kept, asked: items.count)
        // Rare: neither looking through it once more nor moving it back worked. Corral keeps trying.
        if let late = moved.first(where: { $0.worktree.unfinished == true }) {
            detail = "\(late.label): anything written while it moved may only be in the Trash, so don't empty it yet"
        }
        let toast = Toast(
            message: message, detail: detail, action: moved.isEmpty ? nil : .putBack(moved.map(\.worktree.id)), actionTitle: moved.isEmpty ? nil : "Undo"
        )
        // Missed if the panel closed while it was moving: shown when it opens again.
        lastTrash = panelVisible || toast.action == nil ? nil : (toast, Date())
        // Longer than most toasts, so there's time to Undo.
        show(toast, seconds: 12)
    }

    private func moveOne(_ item: IdleWorktree, _ check: WorktreeTrash.Checked?) async -> WorktreeTrash.Outcome {
        if demo { return await moveInDemo(item) }
        guard let check else { return .kept(.init(worktree: item, reason: "Corral hasn't looked inside it.")) }
        let engine = self.engine
        var outcome = WorktreeTrash.Outcome.kept(.init(worktree: item, reason: "Corral couldn't move it."))
        _ = await worktrees.cleanUp([check], hibernated: store.all()) {
            // What runs where right now, by the same reckoning as the list's.
            let snapshot = await engine.snapshot()
            return (await engine.processTable(), Self.running(snapshot))
        } each: { [activity] result in
            outcome = result
            // At once, so a crash later in the clean-up can't lose it.
            if case let .trashed(worktree) = result {
                var entry = ActivityEntry(.trashed, worktree, source: .panel)
                entry.title = item.worktree.label
                activity.append([entry])
            }
        }
        return outcome
    }

    private func moveInDemo(_ item: IdleWorktree) async -> WorktreeTrash.Outcome {
        try? await Task.sleep(for: .milliseconds(900))
        let worktree = item.worktree
        var plan = SavePlan()
        if case let .ready(found) = PreviewData.check(item) { plan = found }
        let trashed = TrashedWorktree(
            name: worktree.name, repoName: worktree.repoName, path: worktree.path, trashedPath: worktree.path, adminDir: worktree.adminDir,
            repoPath: worktree.repoPath, branch: worktree.branch, freeable: item.usage?.freeable ?? 0, trashedAt: Date(),
            savedChanges: plan.changes, savedIgnored: plan.ignored
        )
        withAnimation(Motion.layout) {
            model.disk?.worktrees.removeAll { $0.id == item.id }
            model.savedCopies.insert(SavedCopy(
                id: trashed.id, name: worktree.name, title: worktree.title, repoName: worktree.repoName, repoPath: worktree.repoPath,
                path: worktree.path, branch: worktree.branch, commit: "", plan: plan, isInTrash: true
            ), at: 0)
        }
        return .trashed(trashed)
    }

    // MARK: Bringing back

    /// Puts a cleaned-up worktree back out of the Trash while it's there, and makes it again from
    /// its copy after that.
    func restore(_ copy: SavedCopy) {
        guard !refuseIfReadOnly("Nothing was brought back."), !model.restoring.contains(copy.id) else { return }
        Task {
            if copy.isInTrash, await putBack([copy.id], quietIfGone: true) { return }
            withAnimation(Motion.swap) { _ = model.restoring.insert(copy.id) }
            let result = demo ? .onBranch : await worktrees.restore(copy)
            model.restoring.remove(copy.id)
            switch result {
            case let .failed(reason):
                show(Toast(message: "Couldn't restore it", detail: "\(copy.label): \(reason)"))
            case .onBranch, .offBranch:
                logBack(copy.label, repo: copy.repoName)
                var detail = "\(copy.label) · \(Format.path(copy.path))"
                if case let .offBranch(reason) = result { detail = Self.offBranch(copy.branch, reason) }
                show(Toast(message: "Restored 1 worktree", detail: detail))
            }
            if demo { withAnimation(Motion.layout) { model.savedCopies.removeAll { $0.id == copy.id } } }
            refreshSavedCopies()
            publishDisk()
        }
    }

    private func logBack(_ label: String, repo: String) {
        guard !demo else { return }
        activity.append([ActivityEntry(action: .restored, source: .panel, title: label, checkout: repo, memory: 0)])
        reloadActivity()
    }

    func revealSaved(_ copy: SavedCopy) {
        // Through the model, whose version closes the panel too.
        model.actions.reveal(SavedCopies.shared.url(of: copy).path)
    }

    func deleteSaved(_ copy: SavedCopy) {
        guard !refuseIfReadOnly("Nothing was deleted."), !copy.isInTrash else { return }
        Task {
            let deleted = demo ? true : await worktrees.deleteSaved(copy)
            if deleted { withAnimation(Motion.layout) { model.savedCopies.removeAll { $0.id == copy.id } } }
            show(deleted
                ? Toast(message: "Deleted the saved copy", detail: copy.label)
                : Toast(message: "Couldn't delete the saved copy", detail: "It's still in \(Format.path(SavedCopies.shared.url(of: copy).path))"))
            refreshSavedCopies()
        }
    }

    /// Undo for a clean-up: puts the worktrees back where they were, as they were. False when
    /// none of them was in the Trash any more, which `quietIfGone` leaves to the caller to say.
    @discardableResult
    func putBack(_ ids: [UUID], quietIfGone: Bool = false) async -> Bool {
        guard !ids.isEmpty else { return false }
        lastTrash = nil
        let wanted = Set(ids)
        // The Trash knows folders; the saved copies know what the sessions in them were called.
        let labels = Dictionary(model.savedCopies.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        func label(_ worktree: TrashedWorktree) -> String { labels[worktree.id] ?? worktree.name }
        if demo {
            withAnimation(Motion.layout) {
                model.savedCopies.removeAll { wanted.contains($0.id) }
                model.disk = PreviewData.disk()
            }
            show(Toast(message: "Put back \(DiskText.count(ids.count, "worktree", "worktrees"))", detail: ids.count == 1 ? labels[ids[0]] : nil))
            return true
        }
        withAnimation(Motion.swap) { model.restoring.formUnion(wanted) }
        let result = await worktrees.putBack(wanted)
        model.restoring.subtract(wanted)
        defer {
            refreshSavedCopies()
            publishDisk()
        }
        // The Trash was emptied since the list was drawn.
        if quietIfGone, result.failed.contains(where: \.isGone) { return false }
        let back = result.restored + result.offBranch.map(\.worktree) + result.unlinked
        for worktree in back { logBack(label(worktree), repo: worktree.repoName) }
        let names = DiskText.count(back.count, "worktree", "worktrees")
        if let failure = result.failed.first {
            let failed = result.failed.count
            let why = failure.isGone ? "The Trash was emptied. Restore it under Recently cleaned up." : failure.reason
            show(Toast(
                message: back.isEmpty ? "Couldn't put back \(DiskText.count(failed, "worktree", "worktrees"))" : "Put back \(back.count), couldn't put back \(failed)",
                detail: "\(label(failure.worktree)): \(why)"
            ))
        } else if let unlinked = result.unlinked.first {
            show(Toast(message: "Put back \(names)", detail: "Git no longer lists \(label(unlinked)) as a worktree. Its files are all there."))
        } else if let item = result.incomplete.first {
            show(Toast(message: "Put back \(names)", detail: "\(label(item)): some files were gone from the Trash. Corral's copy is under Recently cleaned up."))
        } else if let off = result.offBranch.first {
            show(Toast(message: "Put back \(names)", detail: Self.offBranch(off.worktree.branch, off.reason)))
        } else if !back.isEmpty {
            show(Toast(message: "Put back \(names)", detail: back.count == 1 ? label(back[0]) : nil))
        } else if quietIfGone {
            return false
        } else {
            show(Toast(message: "Nothing to put back", detail: "It's back already, or no longer in the Trash. Look under Recently cleaned up."))
        }
        return true
    }

    /// Why a worktree that's back isn't on its branch, and what to do about it.
    private static func offBranch(_ branch: String?, _ reason: WorktreeTrash.OffBranch.Reason) -> String {
        let branch = branch ?? "its branch"
        return switch reason {
        case .moved: "\(branch) has moved on since, so it's back without a branch. git switch \(branch) catches it up."
        case .ahead: "It has new commits that are on no branch yet. git switch -c with a new name keeps them."
        case .gone: "\(branch) was deleted or renamed, so it's back without a branch."
        case .taken: "\(branch) is open in another worktree now, so it's back without a branch."
        case .unknown: "Git couldn't switch it to \(branch), so it's back without a branch for now."
        }
    }

    /// A worktree put back from the Trash in Finder: worth a word only if it came back other
    /// than as it was.
    private func announce(_ returned: [WorktreeTrash.Returned]) {
        for item in returned {
            switch item.outcome {
            case .onBranch: continue
            case .unlinked:
                show(Toast(message: "\(item.worktree.name) is back from the Trash", detail: "Git no longer lists it as a worktree. Its files are all there."))
            case let .offBranch(reason):
                show(Toast(message: "\(item.worktree.name) is back from the Trash", detail: Self.offBranch(item.worktree.branch, reason)))
            }
            return
        }
    }

    private func autoHibernate(_ snapshot: Snapshot) async {
        guard settings.autoHibernate, !settings.readOnly else { return }
        let limit = TimeInterval(settings.autoHibernateHours * 3600)
        // Never automatically stop an agent that's waiting on a question for you.
        let stale = snapshot.agents.filter {
            model.canHibernate($0) && $0.agent?.state == .idle && ($0.agent?.idleFor(now: Date()) ?? 0) >= limit
                && !autoFailed.contains($0.agent?.sessionID ?? "")
        }
        if !stale.isEmpty { hibernate(stale, source: .auto) }
    }

    /// Shows a toast in the panel, or posts it as a notification when the panel is closed (an
    /// action from the menu bar's menu or a notification).
    private func show(_ toast: Toast, notifyIfHidden: Bool = true, seconds: Double = 6) {
        guard panelVisible || demo else {
            if notifyIfHidden {
                Notifier.shared.post(id: "result", title: toast.message, body: toast.detail ?? "", offerHibernate: false)
            }
            return
        }
        model.toast = toast
        AccessibilityNotification.Announcement([toast.message, toast.detail].compactMap { $0 }.joined(separator: ". ")).post()
        toastDismissal?.cancel()
        toastDismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            // Not while the pointer rests on it, and not the moment it leaves.
            var held = false
            while self?.model.holdsToast == true, !Task.isCancelled {
                held = true
                try? await Task.sleep(for: .milliseconds(250))
            }
            if held { try? await Task.sleep(for: .seconds(1.5)) }
            guard !Task.isCancelled else { return }
            if self?.model.toast?.id == toast.id { self?.model.toast = nil }
        }
    }

    /// Says what goes and asks first. Then removes Corral and quits.
    func uninstall() {
        guard !demo else { return }
        let sleeping = model.hibernated.count
        var detail = "Corral moves itself to the Trash and removes its settings, activity log, corral command and login item. Nothing else on your Mac changes."
        if sleeping > 0 {
            detail += sleeping == 1
                ? "\n\nThe hibernated session stays in its agent's history, so you can still resume it there."
                : "\n\nThe \(sleeping) hibernated sessions stay in their agents' history, so you can still resume them there."
        }
        if let saved = Uninstaller.savedCopies {
            detail += "\n\nThe files Corral saved from worktrees it cleaned up stay in \(Format.path(saved.path)). Delete that folder yourself once you don't need them."
        }
        guard confirm("Uninstall Corral?", detail: detail, button: "Uninstall") else { return }
        var leftovers = Uninstaller.removeData()
        do { try Uninstaller.trashApp() } catch { leftovers.append("Corral.app, so drag it to the Trash") }
        if !leftovers.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Corral couldn't remove everything"
            alert.informativeText = "Still there: " + leftovers.joined(separator: "; ") + "."
            alert.runModal()
        }
        Uninstaller.forgetSettingsAndQuit()
    }

    private func confirm(_ message: String, detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Pressure and swap notifications, with cool-downs so they never nag.
@MainActor
final class Alerts {
    private var lastPressure: SystemMemory.Pressure = .normal
    private var lastPosted: [String: Date] = [:]

    func evaluate(snapshot: Snapshot, idle: [ProcessGroup], settings: CorralSettings) {
        let pressure = snapshot.system.pressure
        defer { lastPressure = pressure }
        let freeable = idle.reduce(0) { $0 + $1.memory }
        let offer = idle.isEmpty
            ? "Open Corral to see what's using it."
            : "\(idle.count) idle agent\(idle.count == 1 ? " is" : "s are") holding \(Format.bytes(freeable)). Hibernate them?"

        if settings.pressureAlerts, pressure > .normal, pressure > lastPressure, cooled("pressure", minutes: 20) {
            Notifier.shared.post(
                id: "pressure",
                title: pressure == .critical ? "Memory pressure is critical" : "Memory pressure is high",
                body: offer,
                offerHibernate: !idle.isEmpty
            )
        }
        let threshold = UInt64(settings.swapAlertGB) << 30
        if settings.swapAlert, snapshot.system.swapUsed > threshold, cooled("swap", minutes: 60) {
            Notifier.shared.post(
                id: "swap",
                title: "Swap is at \(Format.bytes(snapshot.system.swapUsed))",
                body: offer,
                offerHibernate: !idle.isEmpty
            )
        }
    }

    private func cooled(_ key: String, minutes: Double) -> Bool {
        let now = Date()
        if let last = lastPosted[key], now.timeIntervalSince(last) < minutes * 60 { return false }
        lastPosted[key] = now
        return true
    }
}
