import CorralCore
import Foundation

/// How the Disk tab orders its worktrees: the biggest first, the ones nobody has edited for
/// longest first, by repository and then size, or by name.
public enum DiskSort: String, CaseIterable, Sendable {
    case size, touched, repository, name

    public var label: String {
        switch self {
        case .size: "By size"
        case .touched: "By last edit"
        case .repository: "By repository"
        case .name: "By name"
        }
    }
}

/// What someone decided about a worktree. Without a choice, one is checked while it's finished
/// and unchecked while it isn't.
public enum DiskChoice: Sendable, Equatable {
    /// Unchecked. It stays that way whatever happens to it, until it's checked again.
    case keep
    /// Checked while it was unfinished, with what was in it then. Once that's different, nobody
    /// has said yes to it.
    case go(String)

    init(_ checked: Bool, _ item: IdleWorktree) { self = checked ? .go(Self.state(of: item)) : .keep }

    init?(stored: String) {
        if stored == "keep" { self = .keep } else if stored.hasPrefix("go ") { self = .go(String(stored.dropFirst(3))) } else { return nil }
    }

    var stored: String {
        switch self {
        case .keep: "keep"
        case let .go(state): "go " + state
        }
    }

    /// The commit it's on and how many uncommitted files it has.
    static func state(of item: IdleWorktree) -> String { "\(item.git?.head ?? "-") \(item.git?.changes ?? -1)" }
}

/// Choices by path, kept between launches until the worktree is cleaned up or gone.
public enum DiskChoices {
    public static func isChecked(_ item: IdleWorktree, tier: Tier, choices: [String: DiskChoice]) -> Bool {
        switch (tier, choices[item.id]) {
        case (.blocked, _), (_, .keep): false
        case (.finished, _): true
        case (.unfinished, let choice): choice == .go(DiskChoice.state(of: item))
        }
    }

    /// Forgets the choices about worktrees that are gone. One that isn't listed may only have
    /// something running in it, so `exists` has the last word.
    public static func pruned(_ choices: [String: DiskChoice], listed: Set<String>, exists: (String) -> Bool) -> [String: DiskChoice] {
        choices.filter { listed.contains($0.key) || exists($0.key) }
    }

    /// Whether a worktree may still be there: its folder is, or the disk it's on isn't connected.
    public static func mayExist(_ path: String) -> Bool {
        let parts = path.split(separator: "/", maxSplits: 2)
        if parts.count == 3, parts[0] == "Volumes", !FileManager.default.fileExists(atPath: "/Volumes/" + parts[1]) { return true }
        return FileManager.default.fileExists(atPath: path)
    }
}

/// The Disk tab's list, laid out: which sections there are, what's in each and in what order,
/// and where every line of it sits, so only the lines on screen have to exist. Worked out once
/// per change to the report, the search, the sort or what's folded, never per frame.
public struct DiskList: Sendable, Equatable {
    public enum SectionID: Hashable, Sendable {
        case tier(Tier)
        /// Not measured or not checked with git yet, and nothing else keeps it where it is.
        case pending
        /// In the Trash, or gone from it, with a saved copy.
        case recent

        /// What it is among the lists cut short.
        public var name: String {
            switch self {
            case .tier(.finished): "finished"
            case .tier(.unfinished): "unfinished"
            case .tier(.blocked): "blocked"
            case .pending: "pending"
            case .recent: "recent"
            }
        }

        /// The ones to choose from are always open. The others are there to look something up in.
        public var folds: Bool { self == .tier(.blocked) || self == .recent }
    }

    public struct Section: Sendable, Equatable, Identifiable {
        public let id: SectionID
        public let items: [IdleWorktree]
        public let copies: [SavedCopy]
        public let isOpen: Bool
        /// The space over it that sets it apart from what's above.
        let gap: CGFloat

        public var count: Int { id == .recent ? copies.count : items.count }
    }

    public enum Entry: Sendable, Equatable, Identifiable {
        case section(Section)
        /// `repo` is set when there are several to tell apart, and `dated` when the list goes by
        /// when each was last edited.
        case row(IdleWorktree, SectionID, repo: String?, dated: Bool)
        /// Under a row someone opened: why it stays, and what to do about that.
        case help(IdleWorktree)
        case copy(SavedCopy)
        /// The rest of a section, behind "Show more".
        case more(SectionID, Int, isOpen: Bool)

        public var id: String {
            switch self {
            case let .section(section): "section:" + section.id.name
            case let .row(item, _, _, _): item.id
            case let .help(item): "help:" + item.id
            case let .copy(copy): "copy:" + copy.id.uuidString
            case let .more(section, _, _): "more:" + section.name
            }
        }

        /// The room above a section's name.
        var gap: CGFloat { if case let .section(section) = self { section.gap } else { 0 } }

        var isHelp: Bool { if case .help = self { true } else { false } }

        /// Fixed, so the whole list's height is known without laying it out.
        public var height: CGFloat {
            switch self {
            case let .section(section): section.gap + (section.id.folds ? Metrics.singleRow : Metrics.heading)
            // One that's finished has nothing more to say.
            case .row(_, .tier(.finished), nil, false), .row(_, .pending, nil, _), .more: Metrics.singleRow
            case .row, .copy: Metrics.row
            case let .help(item): DiskHelp.height(item)
            }
        }
    }

    /// How many of a section show before someone asks for the rest.
    static let cap = 8

    public private(set) var sections: [Section] = []
    public private(set) var entries: [Entry] = []
    /// Where each entry starts, and after the last one, where the list ends.
    public private(set) var offsets: [CGFloat] = [0]
    /// Every worktree in the report by section, whatever the search says.
    public private(set) var finished: [IdleWorktree] = []
    public private(set) var unfinished: [IdleWorktree] = []
    public private(set) var blocked: [IdleWorktree] = []
    /// What moving everything Corral can move would free.
    public private(set) var freeable: UInt64 = 0
    public private(set) var total = 0

    public init() {}

    public var height: CGFloat { offsets[offsets.count - 1] }

    static func isPending(_ item: IdleWorktree) -> Bool {
        !item.canTrash && !item.holds.contains(where: \.keepsIt)
    }

    static func section(of item: IdleWorktree, now: Date) -> SectionID {
        isPending(item) ? .pending : .tier(item.tier(now: now))
    }

    public func isOpen(_ id: SectionID) -> Bool { sections.first { $0.id == id }?.isOpen ?? false }

    /// `keeping` is a list someone is pointing at: worktrees it already shows stay in its
    /// order, so a new measurement doesn't slide a row away from under the pointer.
    public init(
        _ report: DiskReport?, copies: [SavedCopy] = [], now: Date, sort: DiskSort = .size, query: String = "",
        folded: Set<SectionID> = [], uncapped: Set<String> = [], opened: Set<String> = [], keeping: DiskList? = nil
    ) {
        let items = report?.worktrees ?? []
        var pending: [IdleWorktree] = []
        for item in items {
            switch Self.section(of: item, now: now) {
            case .tier(.finished): finished.append(item)
            case .tier(.unfinished): unfinished.append(item)
            case .tier(.blocked): blocked.append(item)
            default: pending.append(item)
            }
        }
        total = items.count
        freeable = DiskReport.freeable(finished + unfinished)

        let words = Self.words(query)
        let rank = keeping.map { Dictionary($0.entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        let severalRepos = Set(items.map(\.worktree.repoPath)).count > 1
        let tiers: [(SectionID, [IdleWorktree])] = [(.tier(.finished), finished), (.tier(.unfinished), unfinished), (.pending, pending), (.tier(.blocked), blocked)]
        for (id, all) in tiers {
            let found = words.isEmpty ? all : all.filter { Self.matches($0.worktree, words) }
            guard !found.isEmpty else { continue }
            var rows = Self.sorted(found, by: sort)
            if let rank { rows = Self.keepingPlaces(rows, rank) }
            add(id, items: rows, isOpen: !(id.folds && folded.contains(id)))
            // A search has already cut the list short.
            add(rows.map { Entry.row($0, id, repo: severalRepos ? $0.worktree.repoName : nil, dated: sort == .touched) }, to: id, showsAll: !words.isEmpty, uncapped, opened)
        }
        let found = words.isEmpty ? copies : copies.filter { Self.matches($0, words) }
        if !found.isEmpty {
            add(.recent, copies: found, isOpen: !folded.contains(.recent))
            add(found.map(Entry.copy), to: .recent, showsAll: !words.isEmpty, uncapped)
        }
        offsets.reserveCapacity(entries.count + 1)
        for entry in entries { offsets.append(offsets[offsets.count - 1] + entry.height) }
    }

    private mutating func add(_ id: SectionID, items: [IdleWorktree] = [], copies: [SavedCopy] = [], isOpen: Bool) {
        // The folded ones are a group of their own.
        let gap: CGFloat = sections.isEmpty ? 6 : sections.last?.id.folds == true && sections.last?.isOpen == false ? 0 : 14
        let section = Section(id: id, items: items, copies: copies, isOpen: isOpen, gap: gap)
        sections.append(section)
        entries.append(.section(section))
    }

    private mutating func add(_ rows: [Entry], to id: SectionID, showsAll: Bool, _ uncapped: Set<String>, _ opened: Set<String> = []) {
        guard sections.last?.isOpen == true else { return }
        let shown = showsAll ? rows.count : PanelModel.shown(rows.count, of: Self.cap)
        let isOpen = uncapped.contains(id.name)
        for row in isOpen ? rows[...] : rows.prefix(shown) {
            entries.append(row)
            if id == .tier(.blocked), opened.contains(row.id), case let .row(item, _, _, _) = row { entries.append(.help(item)) }
        }
        if shown < rows.count { entries.append(.more(id, rows.count - shown, isOpen: isOpen)) }
    }

    /// The same rows, with the ones already on screen back in the order they were in, and new
    /// ones after them.
    private static func keepingPlaces(_ rows: [IdleWorktree], _ rank: [String: Int]) -> [IdleWorktree] {
        rows.enumerated().map { (rank[$1.id] ?? .max, $0, $1) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    static func sorted(_ items: [IdleWorktree], by sort: DiskSort) -> [IdleWorktree] {
        switch sort {
        case .size: items.sorted(by: isBigger)
        case .repository:
            items.sorted {
                let order = $0.worktree.repoName.localizedStandardCompare($1.worktree.repoName)
                if order != .orderedSame { return order == .orderedAscending }
                // Two repositories of one name keep theirs together.
                return $0.worktree.repoPath != $1.worktree.repoPath ? $0.worktree.repoPath < $1.worktree.repoPath : isBigger($0, $1)
            }
        case .touched:
            items.sorted {
                let (left, right) = ($0.lastTouched ?? .distantFuture, $1.lastTouched ?? .distantFuture)
                return left != right ? left < right : $0.worktree.name < $1.worktree.name
            }
        case .name:
            items.sorted {
                let order = $0.worktree.label.localizedStandardCompare($1.worktree.label)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
    }

    /// Ties go by name, so the order never depends on what was measured first.
    private static func isBigger(_ a: IdleWorktree, _ b: IdleWorktree) -> Bool {
        let (left, right) = (a.usage?.freeable ?? 0, b.usage?.freeable ?? 0)
        return left != right ? left > right : a.worktree.name < b.worktree.name
    }

    // MARK: Search

    private static let folding: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    /// The words to look for; a worktree matches when it has all of them, in any order.
    static func words(_ query: String) -> [String] {
        query.folding(options: folding, locale: nil).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func matches(_ worktree: LinkedWorktree, _ words: [String]) -> Bool {
        matches([worktree.title, worktree.name, (worktree.path as NSString).lastPathComponent, worktree.repoName, worktree.branch], words)
    }

    static func matches(_ copy: SavedCopy, _ words: [String]) -> Bool {
        matches([copy.title, copy.name, (copy.path as NSString).lastPathComponent, copy.repoName, copy.branch], words)
    }

    private static func matches(_ fields: [String?], _ words: [String]) -> Bool {
        let text = fields.compactMap { $0 }.joined(separator: "\n").folding(options: folding, locale: nil)
        return words.allSatisfy(text.contains)
    }

    // MARK: What's on screen

    /// The entries that show anywhere between `top` and `bottom`.
    public func visible(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        Self.visible(offsets, from: top, to: bottom)
    }

    static func visible(_ offsets: [CGFloat], from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        let count = offsets.count - 1
        guard count > 0, bottom > top else { return 0..<0 }
        /// The entry `y` is in.
        func index(at y: CGFloat) -> Int {
            var low = 0
            var high = count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if offsets[middle] <= y { low = middle } else { high = middle - 1 }
            }
            return low
        }
        guard top < offsets[count], bottom > 0 else { return top >= offsets[count] ? count..<count : 0..<0 }
        return index(at: max(0, top))..<(index(at: min(bottom, offsets[count])) + 1)
    }
}
