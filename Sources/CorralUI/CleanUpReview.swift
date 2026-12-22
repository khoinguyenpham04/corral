import CorralCore
import Foundation

/// The review before a clean-up: every worktree that would go, what Corral would save from
/// each and what it wouldn't, checked while it's being read. A copy of its own, taken when it
/// opened: what Corral measures meanwhile never changes what someone is about to agree to.
public struct CleanUpReview: Sendable {
    public enum Check: Sendable, Equatable {
        case checking
        case ready(SavePlan)
        /// It stays, and why.
        case stays(String)
    }

    public struct Row: Sendable, Identifiable, Equatable {
        public var item: IdleWorktree
        public var check: Check
        /// Left checked by the person, so it goes when it can.
        public var included: Bool
        public var id: String { item.id }

        public init(item: IdleWorktree, check: Check = .checking, included: Bool = true) {
            self.item = item
            self.check = check
            self.included = included
        }

        public var plan: SavePlan? {
            if case let .ready(plan) = check { plan } else { nil }
        }

        public var stays: String? {
            if case let .stays(why) = check { why } else { nil }
        }
    }

    public var rows: [Row]
    /// When it opened: a click meant for the button that opened it doesn't count as the go-ahead.
    public var openedAt: Date
    /// Rows showing their files.
    public var expanded: Set<String> = []
    /// The one on its way to the Trash.
    public var moving: String?

    public init(rows: [Row], openedAt: Date = Date()) {
        self.rows = Self.byRepository(rows)
        self.openedAt = openedAt
    }

    /// Repositories in the order they first come up, with their worktrees together.
    private static func byRepository(_ rows: [Row]) -> [Row] {
        var order: [String: Int] = [:]
        for row in rows where order[row.item.worktree.repoPath] == nil { order[row.item.worktree.repoPath] = order.count }
        return rows.enumerated()
            .sorted { (order[$0.element.item.worktree.repoPath] ?? 0, $0.offset) < (order[$1.element.item.worktree.repoPath] ?? 0, $1.offset) }
            .map(\.element)
    }

    /// The ones that will move: checked by Corral, and left checked by the person.
    public var going: [Row] { rows.filter { $0.included && $0.plan != nil } }
    /// The ones still checked, whether Corral is done with them or not.
    public var wanted: [Row] { rows.filter { $0.included && $0.stays == nil } }
    public var staying: [Row] { rows.filter { $0.stays != nil } }
    public var isChecking: Bool { rows.contains { $0.included && $0.check == .checking } }
    /// How many Corral has looked at.
    public var checked: Int { rows.count { $0.check != .checking } }
    public var bytes: UInt64 { DiskReport.freeable(wanted.map(\.item)) }

    /// How long the button that moves them ignores clicks after the page opens, so the second
    /// half of a double-click on "Review" can't agree to anything.
    public static let deaf: TimeInterval = 0.6

    /// Everything still checked has been looked at, and something can go.
    public var isReady: Bool { !isChecking && !going.isEmpty }

    /// Whether a click on "Move to Trash" counts now.
    public func accepts(at now: Date = Date()) -> Bool { isReady && now.timeIntervalSince(openedAt) >= Self.deaf }

    /// A check finished. `item` is the worktree as the check found it.
    public mutating func finish(_ id: String, _ check: Check, item: IdleWorktree? = nil) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].check = check
        if let item, item.id == id { rows[index].item = item }
    }

    public mutating func setIncluded(_ id: String, _ included: Bool) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].included = included
    }

    public mutating func toggleFiles(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    // MARK: Laid out

    public enum Entry: Sendable, Equatable, Identifiable {
        case repository(path: String, name: String)
        case row(Row, isOpen: Bool)
        case file(row: String, DiskText.FileLine)
        case more(row: String, Int)

        public var id: String {
            switch self {
            case let .repository(path, _): "repository:" + path
            case let .row(row, _): row.id
            case let .file(row, file): row + "\n" + file.path
            case let .more(row, _): row + "\n"
            }
        }

        public var height: CGFloat {
            switch self {
            case .repository: 26
            case let .row(row, _): row.stays.map { 36 + 14 * CGFloat(CleanUpReview.lines($0)) } ?? 50
            case .file, .more: 20
            }
        }
    }

    /// How many lines a reason takes, near enough: a row's height is set before it's drawn.
    static func lines(_ reason: String) -> Int { min(3, max(1, (reason.count + 43) / 44)) }

    /// The most files one row lists. Past that it says how many more there are.
    static let fileLimit = 200

    public var entries: [Entry] {
        let grouped = Set(rows.map(\.item.worktree.repoPath)).count > 1
        var entries: [Entry] = []
        entries.reserveCapacity(rows.count)
        var repository: String?
        for row in rows {
            let worktree = row.item.worktree
            if grouped, worktree.repoPath != repository {
                repository = worktree.repoPath
                entries.append(.repository(path: worktree.repoPath, name: worktree.repoName))
            }
            let open = expanded.contains(row.id)
            entries.append(.row(row, isOpen: open))
            guard open, let plan = row.plan else { continue }
            let files = DiskText.files(plan)
            entries += files.prefix(Self.fileLimit).map { .file(row: row.id, $0) }
            if files.count > Self.fileLimit { entries.append(.more(row: row.id, files.count - Self.fileLimit)) }
        }
        return entries
    }
}
