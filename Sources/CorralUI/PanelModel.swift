import CorralCore
import Foundation
import Observation
import SwiftUI

/// What the panel's buttons do. The app wires these to the engine; previews leave them empty.
public struct PanelActions {
    public var hibernate: @MainActor ([ProcessGroup]) -> Void = { _ in }
    /// Stops groups the user already confirmed in place, with a two-click Stop button.
    public var stop: @MainActor ([ProcessGroup]) -> Void = { _ in }
    public var open: @MainActor (String) -> Void = { _ in }
    public var setOpenAtLogin: @MainActor (Bool) -> Void = { _ in }
    public var checkForUpdates: @MainActor () -> Void = {}
    public var sendFeedback: @MainActor () -> Void = {}
    /// A toast's Undo, from its button or ⌘Z.
    public var undo: @MainActor (Toast.Action) -> Void = { _ in }
    public var installUpdate: @MainActor (UpdateCheck.Release) -> Void = { _ in }
    public var wake: @MainActor ([HibernationRecord]) -> Void = { _ in }
    public var forget: @MainActor ([HibernationRecord]) -> Void = { _ in }
    /// Opens the review before a clean-up with these worktrees, and starts checking each.
    public var review: @MainActor ([IdleWorktree]) -> Void = { _ in }
    public var cancelReview: @MainActor () -> Void = {}
    /// Moves the worktrees left checked in the review to the Trash.
    public var cleanUp: @MainActor () -> Void = {}
    /// Brings a cleaned-up worktree back: out of the Trash while it's there, else made again.
    public var restore: @MainActor (SavedCopy) -> Void = { _ in }
    public var revealSaved: @MainActor (SavedCopy) -> Void = { _ in }
    public var deleteSaved: @MainActor (SavedCopy) -> Void = { _ in }
    /// Does something about what keeps a worktree where it is.
    public var fix: @MainActor (WorktreeFix, IdleWorktree) -> Void = { _, _ in }
    public var reveal: @MainActor (String) -> Void = { _ in }
    public var openTerminal: @MainActor (String) -> Void = { _ in }
    public var copy: @MainActor (String) -> Void = { _ in }
    public var openSettings: @MainActor () -> Void = {}
    public var refresh: @MainActor () -> Void = {}
    public var quit: @MainActor () -> Void = {}

    public init() {}
}

public struct Toast: Identifiable, Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Undo a hibernate: wake these records.
        case wake([UUID])
        /// Undo a forget: put these records back.
        case restore([HibernationRecord])
        /// Undo a move to the Trash: put these worktrees back where they were.
        case putBack([UUID])
    }

    public let id = UUID()
    public var message: String
    /// A second line, for when something didn't go as asked.
    public var detail: String?
    /// What its Undo does, if it has one.
    public var action: Action?

    public init(message: String, detail: String? = nil, action: Action? = nil) {
        self.message = message
        self.detail = detail
        self.action = action
    }
}

/// The panel's two views: what's using memory, by worktree, and what idle worktrees take on disk.
public enum PanelTab: String, Sendable {
    case memory, disk
}

@MainActor @Observable
public final class PanelModel {
    public var snapshot: Snapshot { didSet { Icons.prepare(for: snapshot) } }
    public var tab: PanelTab { didSet { if tab != oldValue { settings.tab = tab } } }
    public var hibernated: [HibernationRecord]
    public var expanded: Set<String> = []
    /// The lists someone asked to see all of.
    public var uncapped: Set<String> = [] { didSet { layOut(moving: true) } }
    public var toast: Toast?
    /// The pointer is on the footer, so the toast there stays until it leaves.
    public var holdsToast = false
    /// The menu bar has no room for Corral's icon, and nobody has put the notice about it away.
    public var hidesIcon = false
    /// Tallest the list may grow before it scrolls; the app sets it from the screen.
    public var maxListHeight: CGFloat = 560
    /// Previews render without a ScrollView, which ImageRenderer can't draw.
    public var scrolls = true
    /// Bumped each time the panel opens.
    public var openCount = 0
    /// The panel is on screen, so its sky moves.
    public var isShown = false
    /// The Stop button waiting for its second click. Only one is armed at a time.
    public private(set) var armed: String? {
        didSet { if armed == nil, isBehind { layOut() } }
    }
    @ObservationIgnored private var disarming: Task<Void, Never>?
    /// Corral doesn't open at login, and nobody has said no to that yet.
    public var offersLogin = false
    /// Groups being stopped or hibernated right now. Their rows say so and offer nothing to click.
    public var stopping: Set<String> = []
    /// What Corral stopped, hibernated and woke, newest first.
    public var activity: [ActivityEntry] = []
    /// Linked worktrees with nothing running in them, and what moving each to the Trash
    /// frees. Nil until Corral has looked for them.
    public var disk: DiskReport? { didSet { layOut() } }
    /// Worktrees Corral cleaned up and can bring back, newest first.
    public var savedCopies: [SavedCopy] = [] { didSet { layOut() } }
    /// The Disk tab's list, sorted, searched and laid out.
    public private(set) var list = DiskList()
    /// What the Disk tab's search field says. Searching opens the sections it finds something in.
    public var query = "" {
        didSet {
            guard query != oldValue else { return }
            foldedInSearch = []
            listReturn = 0
            layOut(moving: true)
        }
    }
    /// The search field is showing though the list is short, because someone asked with ⌘F.
    public var searching = false
    /// Disk sections folded down to their name.
    public var folded: Set<DiskList.SectionID> = [.tier(.blocked), .recent] { didSet { layOut(moving: true) } }
    /// Worktrees that can't be moved whose rows are open, to say why and what to do.
    public var opened: Set<String> = [] { didSet { layOut(moving: true) } }
    /// Worktrees something is being done about right now.
    public var fixing: Set<String> = []
    /// Which button the keyboard is on under an open row.
    public internal(set) var choice = 0
    /// The same while searching, when every section starts open.
    @ObservationIgnored private var foldedInSearch: Set<DiskList.SectionID> = []
    /// The pointer is on the list, so rows keep their places while new measurements come in.
    @ObservationIgnored public var pointsAtList = false {
        didSet { if oldValue, !pointsAtList { layOut() } }
    }
    /// How far the list is scrolled, and how far it was when the review took its place.
    @ObservationIgnored var listTop: CGFloat = 0
    @ObservationIgnored var listReturn: CGFloat = 0
    /// A line that has to come into view.
    var scrollRequest: ScrollRequest?
    /// Something changed while the list was holding still.
    @ObservationIgnored private var isBehind = false
    /// The review before a clean-up, while it's open. It takes the Disk tab's place.
    public var review: CleanUpReview?
    /// How far a clean-up under way has got.
    public internal(set) var cleaning: DiskReport.Progress?
    /// Someone pressed Stop: the clean-up ends with the worktree it's on.
    public internal(set) var stopsCleaning = false
    @ObservationIgnored var cleaningSince = Date.distantPast
    /// Worktrees going to the Trash right now. Their rows say so and offer nothing to click.
    public var trashing: Set<String> = []
    /// Worktrees coming back right now.
    public var restoring: Set<UUID> = []
    /// Where the keyboard is on the Disk tab. Nil until a key moves it there.
    public internal(set) var stop: DiskStop?
    /// The row, header or review row it's on, in the list.
    public internal(set) var cursor: String? { didSet { choice = 0 } }
    /// A menu the keyboard asked for, open until it's been shown.
    var opensMenu: DiskStop?
    /// Whether the header's figure rolls to its next value. Drawing the roll takes the processor
    /// longer than all the rest of the panel, so on the Disk tab it's for what someone did,
    /// switching tabs or cleaning up, and not for every size that comes in.
    public private(set) var rollsFigure = true
    /// Free space on the home disk, for the heads-up when it's nearly full.
    public var volume: VolumeSpace?
    /// Someone put that heads-up away until then.
    public var diskNudgeHiddenUntil: Date?
    /// A newer release, once the daily check finds one.
    public var update: UpdateCheck.Release?
    /// The installer is running; Corral is about to quit and reopen.
    public var installing = false
    public var now: Date {
        didSet {
            let current = Self.minute(now)
            guard current != minute else { return }
            minute = current
            layOut()
        }
    }
    /// `now` to the minute, for the text that counts in minutes, hours and days: reading this
    /// instead spares a row from being drawn again with every sample.
    public private(set) var minute: Date
    public let settings: CorralSettings
    @ObservationIgnored public var actions = PanelActions()

    public init(snapshot: Snapshot = .empty, hibernated: [HibernationRecord] = [], settings: CorralSettings, now: Date = Date()) {
        self.snapshot = snapshot
        self.hibernated = hibernated
        self.settings = settings
        self.now = now
        tab = settings.tab
        minute = Self.minute(now)
    }

    private static func minute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }

    public var idleThreshold: TimeInterval { TimeInterval(settings.idleMinutes * 60) }

    /// The update to mention, unless the user put this one off.
    public var visibleUpdate: UpdateCheck.Release? {
        guard let update, update.version != settings.skippedUpdate else { return nil }
        return update
    }

    /// False in read-only mode, when the panel offers no stop or hibernate buttons.
    public var canAct: Bool { !settings.readOnly }

    /// What the panel offers for a group: the shared policy, plus the user's settings.
    public func policy(for group: ProcessGroup) -> StopPolicy {
        let policy = StopPolicy.of(group)
        if policy == .hibernate, let agent = group.agent, agent.host.bundleID == "com.anthropic.claudefordesktop",
           !settings.hibernateDesktopSessions {
            return .managed(.init(reason: "Putting Claude Desktop sessions to sleep is off in Corral’s settings."))
        }
        return policy
    }

    /// Whether Hibernate may stop this agent now. Agents in the middle of a task are left alone.
    public func canHibernate(_ group: ProcessGroup) -> Bool {
        policy(for: group) == .hibernate && group.agent?.state != .working && !stopping.contains(group.id)
    }

    public func isIdle(_ group: ProcessGroup) -> Bool { group.agent?.isIdle(for: idleThreshold, now: now) == true }

    /// Agents the footer's Hibernate button will stop.
    public var idleAgents: [ProcessGroup] { idleAgents(in: snapshot) }

    public func idleAgents(in snapshot: Snapshot, now: Date = Date()) -> [ProcessGroup] {
        snapshot.agents.filter { canHibernate($0) && $0.agent?.isIdle(for: idleThreshold, now: now) == true }
    }

    public func idleAgents(in checkout: Checkout) -> [ProcessGroup] {
        checkout.agents.filter { canHibernate($0) && isIdle($0) }
    }

    /// A checkout's leaked servers when nothing else runs in it, minus any the user chose to keep.
    public func leakedOnly(_ checkout: Checkout) -> [ProcessGroup] {
        guard checkout.groups.allSatisfy({ $0.bucket == .leaked }) else { return [] }
        return checkout.groups.filter { !settings.keptServers.contains($0.id) }
    }

    /// What time it is over the list.
    var hour: Sky.Hour {
        if tab == .disk {
            // The sun comes up with every worktree that goes, and stays while the footer says so.
            if let cleaning { return .dawn(Float(cleaning.done) / Float(max(1, cleaning.total))) }
            if case .putBack = toast?.action { return .dawn(1) }
            return .night
        }
        // Night falls on agents that were just hibernated.
        if case .wake = toast?.action { return .night }
        if snapshot.system.pressure != .normal { return .red }
        return snapshot.checkouts.isEmpty && snapshot.takenAt != .distantPast ? .dusk : .sunset
    }

    enum Page {
        case memory, disk, review
    }

    /// What the list's place shows.
    var page: Page { tab == .memory ? .memory : review == nil ? .disk : .review }

    /// Switches tabs on the panel's spring, from the tabs or ⌘1 and ⌘2.
    public func select(_ tab: PanelTab) {
        guard tab != self.tab else { return }
        disarm()
        stop = nil
        rollsFigure = true
        withAnimation(Motion.layout) { self.tab = tab }
    }

    /// Leaked servers, biggest first, minus any the user chose to keep.
    public var leakedServers: [ProcessGroup] {
        snapshot.checkouts.flatMap(\.groups)
            .filter { $0.bucket == .leaked && policy(for: $0) == .stop && !settings.keptServers.contains($0.id) }
            .sorted { $0.memory > $1.memory }
    }

    /// Stops suggesting these. Ids name one run of a process, so a restarted server shows up again.
    public func keep(_ groups: [ProcessGroup]) {
        let live = Set(snapshot.checkouts.flatMap(\.groups).map(\.id))
        settings.keptServers = settings.keptServers.filter(live.contains).union(groups.map(\.id))
    }

    /// Arms a Stop button for its second click, until it's used or a few seconds pass.
    public func arm(_ id: String, for seconds: Double = 4) {
        armed = id
        disarming?.cancel()
        disarming = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.armed == id else { return }
            self?.armed = nil
        }
    }

    public func disarm() {
        disarming?.cancel()
        armed = nil
    }

    /// Sorts, searches and lays out the Disk tab's list again. It holds still while a row's
    /// button waits for its second click, and catches up after; `moving` is for changes someone
    /// just asked for, which always go through.
    private func layOut(moving: Bool = false) {
        guard moving || armed?.hasPrefix(Self.copyPrefix) != true else {
            isBehind = true
            return
        }
        isBehind = false
        let next = DiskList(
            disk, copies: savedCopies, now: now, sort: settings.diskSort, query: query,
            folded: query.isEmpty ? folded : foldedInSearch, uncapped: uncapped, opened: opened, keeping: pointsAtList && !moving ? list : nil
        )
        guard next != list else { return }
        let rolls = tab == .memory || cleaning != nil || !trashing.isEmpty
        if rolls != rollsFigure { rollsFigure = rolls }
        list = next
    }

    /// Orders the list another way, and remembers it.
    public func sort(by sort: DiskSort) {
        settings.diskSort = sort
        layOut(moving: true)
    }

    /// Folds a section down to its name, or opens it.
    public func toggleSection(_ id: DiskList.SectionID) {
        disarm()
        if query.isEmpty {
            folded.formSymmetricDifference([id])
        } else {
            foldedInSearch.formSymmetricDifference([id])
            layOut(moving: true)
        }
    }

    public func toggle(_ id: String) { expanded.formSymmetricDifference([id]) }

    // MARK: Long lists

    static let worktrees = "worktrees"

    /// Shows all of a list that was cut short, or cuts it short again.
    public func toggleCap(_ id: String) { uncapped.formSymmetricDifference([id]) }

    /// How many of `count` a list shows before someone asks for the rest. One more than fits
    /// takes no more room than the line that would stand for it.
    nonisolated static func shown(_ count: Int, of limit: Int) -> Int { count <= limit + 1 ? count : limit }

    // MARK: Notices

    public func dismissLogin() {
        UserDefaults.standard.set(true, forKey: "welcomeDismissed")
        offersLogin = false
    }

    func hideNudge() {
        let until = now.addingTimeInterval(86_400)
        UserDefaults.standard.set(until, forKey: "diskNudgeHiddenUntil")
        diskNudgeHiddenUntil = until
    }

    /// What the heads-up above the list says: the disk is nearly full, and moving the idle
    /// worktrees on it to the Trash could free at least a gigabyte. Not on the Disk tab, or for a
    /// day after someone puts it away.
    public var diskNudge: UInt64? {
        guard let volume, volume.isLow, let disk, tab != .disk else { return nil }
        if let until = diskNudgeHiddenUntil, until > now { return nil }
        let freeable = DiskReport.freeable(disk.worktrees.filter { $0.canTrash && $0.usage?.device == volume.device })
        return freeable >= 1 << 30 ? freeable : nil
    }

    /// The worktrees that get their own row, and the smaller ones behind "Show more".
    public var layout: (primary: [Checkout], smaller: [Checkout]) {
        let all = snapshot.checkouts
        let floor = max(UInt64(300) << 20, snapshot.checkoutMemory / 50)
        var primary: [Checkout] = []
        var smaller: [Checkout] = []
        for checkout in all {
            let working = checkout.agents.contains { $0.agent?.state == .working }
            // An open row stays in view when the smaller ones fold away. While they show, rows
            // keep their places, so opening one doesn't move it.
            if primary.count < 8, checkout.memory >= floor || working || (expanded.contains(checkout.id) && !uncapped.contains(Self.worktrees)) {
                primary.append(checkout)
            } else {
                smaller.append(checkout)
            }
        }
        if smaller.count == 1 { return (primary + smaller, []) }
        return (primary, smaller)
    }
}
