import Foundation

/// When each worktree last changed or had something running in it, as far as Corral heard, so
/// it knows which of the things it says about them may no longer be true, and when to look again.
/// Nothing is ever crossed off: what's known is compared with when it was found out.
public struct WorktreeFreshness: Sendable {
    /// When Corral heard that something in a worktree, or in git's entry for it, changed.
    private var changed: [String: Date] = [:]
    /// When something was last seen running in it.
    private var ran: [String: Date] = [:]
    /// When Corral last began looking, for looks that came to nothing.
    private var asked: [String: Date] = [:]
    private var measured: [String: Date] = [:]
    /// Until then nobody can say what changed: nothing was listening, or events were lost.
    public private(set) var unheardUntil: Date?

    /// How long a worktree is left alone before Corral looks at it again, so it isn't at it all
    /// through a build. Shorter while someone's looking.
    public static func quiet(isOpen: Bool) -> TimeInterval { isOpen ? 10 : 90 }

    public init() {}

    // MARK: What Corral hears

    public mutating func noteChange(_ paths: some Sequence<String>, at date: Date = Date()) {
        for path in paths { changed[path] = max(changed[path] ?? date, date) }
    }

    public mutating func noteRunning(_ path: String, at date: Date = Date()) { ran[path] = date }

    /// Anything may have changed up to now.
    public mutating func lostTrack(at date: Date = Date()) { unheardUntil = max(unheardUntil ?? date, date) }

    public mutating func noteAsked(_ path: String, at date: Date) { asked[path] = date }
    public mutating func noteMeasured(_ path: String, at date: Date) { measured[path] = date }

    /// Whether Corral has tried to measure it, since it started.
    public func wasMeasured(_ path: String) -> Bool { measured[path] != nil }

    /// Forgets worktrees that aren't listed any more.
    public mutating func keep(_ paths: Set<String>) {
        changed = changed.filter { paths.contains($0.key) }
        ran = ran.filter { paths.contains($0.key) }
        asked = asked.filter { paths.contains($0.key) }
        measured = measured.filter { paths.contains($0.key) }
    }

    // MARK: What follows

    /// When it last changed or had something running in it.
    func touched(_ path: String) -> Date? {
        guard let changed = changed[path] else { return ran[path] }
        return ran[path].map { max($0, changed) } ?? changed
    }

    /// Whether anything happened in it since `date`, or nobody can say.
    public func hasChanged(_ path: String, since date: Date) -> Bool {
        if let touched = touched(path), touched >= date { return true }
        return unheardUntil.map { $0 >= date } ?? false
    }

    /// Whether what Corral says about it may be out of date: it changed, or may have, since git
    /// was asked; it's on another commit than the one compared with the default branch; or it
    /// was worked in today and Corral hasn't been through its files since, so when it was last
    /// edited isn't known. An older Corral's answer always is.
    public func isStale(_ path: String, entry: WorktreeStore.Measured, landing: LandingRecord?, now: Date = Date()) -> Bool {
        if entry.git.isFromOlderCorral || entry.git.checkedAt > now.addingTimeInterval(5) { return true }
        let touched = touched(path)
        if let touched, touched >= entry.git.checkedAt { return true }
        if let unheardUntil, unheardUntil > entry.git.checkedAt { return true }
        if let head = entry.git.head, let landing, landing.head != head { return true }
        if let touched, touched >= entry.measuredAt, now.timeIntervalSince(touched) < Tier.quiet { return true }
        return false
    }

    /// The worktrees whose row may be out of date.
    public func stale(
        _ worktrees: [LinkedWorktree], measured: [String: WorktreeStore.Measured], landings: [String: LandingRecord], now: Date = Date()
    ) -> Set<String> {
        var stale = Set<String>()
        for worktree in worktrees {
            guard let entry = measured[worktree.path] else { continue }
            if isStale(worktree.path, entry: entry, landing: landings[worktree.path], now: now) { stale.insert(worktree.path) }
        }
        return stale
    }

    /// Whether to ask git about it now: it changed since and has been left alone a while, or,
    /// for someone looking, an older Corral asked or nobody can say what changed since.
    public func shouldAsk(_ path: String, entry: WorktreeStore.Measured, isOpen: Bool, now: Date = Date()) -> Bool {
        // Asked before the clock was set back: as good as never.
        let isFromFuture = entry.git.checkedAt > now.addingTimeInterval(5)
        let last = max(isFromFuture ? .distantPast : entry.git.checkedAt, asked[path] ?? .distantPast)
        if let touched = touched(path), touched >= last { return now.timeIntervalSince(touched) >= Self.quiet(isOpen: isOpen) }
        guard isOpen else { return false }
        if let unheardUntil, unheardUntil > last { return true }
        return (entry.git.isFromOlderCorral || isFromFuture) && asked[path] == nil
    }

    /// Whether to measure it again now: something in it changed since, and it has been left
    /// alone a while.
    public func shouldMeasure(_ path: String, entry: WorktreeStore.Measured, isOpen: Bool, now: Date = Date()) -> Bool {
        let last = max(entry.measuredAt, measured[path] ?? .distantPast)
        guard let touched = touched(path), touched >= last else { return false }
        return now.timeIntervalSince(touched) >= Self.quiet(isOpen: isOpen)
    }

    /// The worktrees that changed since git was asked, to remember between launches.
    public func unasked(_ entries: [String: WorktreeStore.Measured]) -> Set<String> {
        Set(changed.filter { path, date in entries[path].map { date >= $0.git.checkedAt || date >= $0.measuredAt } ?? false }.keys)
    }
}
