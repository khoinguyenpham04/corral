import CorralCore
import Foundation

/// How the Disk tab orders its worktrees. Rows group by repository in all but `name`, where the
/// alphabet runs across repositories.
public enum DiskSort: String, CaseIterable, Sendable {
    case size, touched, repository, name

    public var label: String {
        switch self {
        case .size: "Biggest first"
        case .touched: "Oldest first"
        case .repository: "By repository"
        case .name: "By name"
        }
    }

    public var help: String {
        switch self {
        case .size: "The biggest repository first, and the biggest worktree first in each"
        case .touched: "The ones nobody has touched for longest first"
        case .repository: "Repositories from A to Z, the biggest worktree first in each"
        case .name: "From A to Z, across repositories"
        }
    }
}

/// What someone decided about a worktree. Without a choice, one is checked while it's Ready and
/// unchecked while it's in Review.
public enum DiskChoice: Sendable, Equatable {
    /// Unchecked. It stays that way whatever happens to it, until it's checked again.
    case keep
    /// Checked while it was in Review, with what was in it then. Once that's different, nobody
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
        case (.keep, _), (_, .keep): false
        case (.ready, _): true
        case (.review, let choice): choice == .go(DiskChoice.state(of: item))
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

/// A checkbox over several worktrees: on, off, or some of each.
public enum CheckState: Sendable {
    case on, off, mixed

    public static func of<Item>(_ items: [Item], isChecked: (Item) -> Bool) -> CheckState {
        var on = false
        var off = false
        for item in items {
            if isChecked(item) { on = true } else { off = true }
            if on, off { return .mixed }
        }
        return on ? .on : .off
    }
}

/// The Disk tab's list, laid out: which sections there are, what's in each and in what order,
/// and where every line of it sits, so only the lines on screen have to exist. Worked out once
/// per change to the report, the search, the sort or what's folded, never per frame.
public struct DiskList: Sendable, Equatable {
    public enum SectionID: Hashable, Sendable {
        case tier(Tier)
        /// Not measured or not checked with git yet, and nothing else holds it: it has no tier
        /// of its own until then, rather than counting as kept.
        case pending
        /// Cleaned up, with a saved copy.
        case recent
    }

    public struct Section: Sendable, Equatable, Identifiable {
        public let id: SectionID
        public let items: [IdleWorktree]
        public let copies: [SavedCopy]
        public let isOpen: Bool

        public var count: Int { id == .recent ? copies.count : items.count }
    }

    public struct Repository: Sendable, Equatable {
        public let section: SectionID
        public let path: String
        public let name: String
        public let items: [IdleWorktree]
    }

    public enum Entry: Sendable, Equatable, Identifiable {
        case section(Section)
        case repository(Repository)
        /// `repo` is set where no repository header above it says whose it is.
        case row(IdleWorktree, SectionID, repo: String?)
        case copy(SavedCopy)

        public var id: String {
            switch self {
            case let .section(section): DiskList.id(section.id)
            case let .repository(repository): "\(DiskList.id(repository.section)):\(repository.path)"
            case let .row(item, _, _): item.id
            case let .copy(copy): "copy:" + copy.id.uuidString
            }
        }

        /// Fixed, so the whole list's height is known without laying it out.
        public var height: CGFloat {
            switch self {
            case .section: 38
            case .repository: 30
            case .row, .copy: 50
            }
        }
    }

    public private(set) var sections: [Section] = []
    public private(set) var entries: [Entry] = []
    /// Where each entry starts, and after the last one, where the list ends.
    public private(set) var offsets: [CGFloat] = [0]
    /// Every worktree in the report by section, whatever the search says.
    public private(set) var ready: [IdleWorktree] = []
    public private(set) var review: [IdleWorktree] = []
    public private(set) var keep: [IdleWorktree] = []
    /// What all of them take.
    public private(set) var freeable: UInt64 = 0
    public private(set) var total = 0

    public init() {}

    public var height: CGFloat { offsets[offsets.count - 1] }

    static func id(_ section: SectionID) -> String {
        switch section {
        case let .tier(tier): "section:\(tier.rawValue)"
        case .pending: "section:pending"
        case .recent: "section:recent"
        }
    }

    static func isPending(_ item: IdleWorktree) -> Bool {
        !item.canTrash && item.holds.allSatisfy(\.isSaveable)
    }

    static func section(of item: IdleWorktree, now: Date) -> SectionID {
        isPending(item) ? .pending : .tier(item.tier(now: now))
    }

    public func isOpen(_ id: SectionID) -> Bool { sections.first { $0.id == id }?.isOpen ?? false }

    /// `keeping` is a list someone is pointing at: worktrees it already shows stay in its
    /// order, so a new measurement doesn't slide a row away from under the pointer.
    public init(
        _ report: DiskReport?, copies: [SavedCopy] = [], now: Date, sort: DiskSort = .size, query: String = "",
        folded: Set<SectionID> = [], keeping: DiskList? = nil
    ) {
        let items = report?.worktrees ?? []
        var pending: [IdleWorktree] = []
        for item in items {
            switch Self.section(of: item, now: now) {
            case .tier(.ready): ready.append(item)
            case .tier(.review): review.append(item)
            case .tier(.keep): keep.append(item)
            default: pending.append(item)
            }
        }
        total = items.count
        freeable = DiskReport.freeable(items)

        let words = Self.words(query)
        let rank = keeping.map { Dictionary($0.entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        let tiers: [(SectionID, [IdleWorktree])] = [(.tier(.ready), ready), (.tier(.review), review), (.tier(.keep), keep), (.pending, pending)]
        for (id, all) in tiers {
            let found = words.isEmpty ? all : all.filter { Self.matches($0.worktree, words) }
            guard !found.isEmpty else { continue }
            add(id, found, sort: sort, isOpen: !folded.contains(id), rank: rank)
        }
        let found = words.isEmpty ? copies : copies.filter { Self.matches($0, words) }
        if !found.isEmpty {
            let open = !folded.contains(.recent)
            let section = Section(id: .recent, items: [], copies: found, isOpen: open)
            sections.append(section)
            entries.append(.section(section))
            if open { entries += found.map(Entry.copy) }
        }
        offsets.reserveCapacity(entries.count + 1)
        for entry in entries { offsets.append(offsets[offsets.count - 1] + entry.height) }
    }

    private mutating func add(_ id: SectionID, _ found: [IdleWorktree], sort: DiskSort, isOpen: Bool, rank: [String: Int]?) {
        let repositories: [Repository]
        if sort == .name {
            repositories = [Repository(section: id, path: "", name: "", items: Self.sorted(found, by: sort))]
        } else {
            repositories = Dictionary(grouping: found) { $0.worktree.repoPath }.map { path, items in
                (Repository(section: id, path: path, name: items[0].worktree.repoName, items: Self.sorted(items, by: sort)), DiskReport.freeable(items))
            }
            .sorted { a, b in
                switch sort {
                case .size where a.1 != b.1: return a.1 > b.1
                case .touched:
                    let (left, right) = (a.0.items[0].lastTouched ?? .distantFuture, b.0.items[0].lastTouched ?? .distantFuture)
                    if left != right { return left < right }
                default: break
                }
                let order = a.0.name.localizedStandardCompare(b.0.name)
                return order == .orderedSame ? a.0.path < b.0.path : order == .orderedAscending
            }
            .map(\.0)
        }
        let placed = rank.map { Self.keepingPlaces(repositories, rank: $0) } ?? repositories
        let section = Section(id: id, items: placed.flatMap(\.items), copies: [], isOpen: isOpen)
        sections.append(section)
        entries.append(.section(section))
        guard isOpen else { return }
        let grouped = sort != .name && placed.count > 1
        let severalRepos = sort == .name && Set(found.map(\.worktree.repoPath)).count > 1
        for repository in placed {
            if grouped { entries.append(.repository(repository)) }
            for item in repository.items {
                entries.append(.row(item, id, repo: severalRepos ? item.worktree.repoName : nil))
            }
        }
    }

    /// The same repositories and rows, with the ones already on screen back in the order they
    /// were in, and new ones after them.
    private static func keepingPlaces(_ repositories: [Repository], rank: [String: Int]) -> [Repository] {
        func place<T>(_ list: [T], _ id: (T) -> String) -> [T] {
            list.enumerated().map { (rank[id($1)] ?? .max, $0, $1) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
        }
        return place(repositories.map { repository in
            Repository(section: repository.section, path: repository.path, name: repository.name, items: place(repository.items) { $0.id })
        }) { Entry.repository($0).id }
    }

    static func sorted(_ items: [IdleWorktree], by sort: DiskSort) -> [IdleWorktree] {
        switch sort {
        case .size, .repository:
            // Ties go by name, so the order never depends on what was measured first.
            items.sorted {
                let (left, right) = ($0.usage?.freeable ?? 0, $1.usage?.freeable ?? 0)
                return left != right ? left > right : $0.worktree.name < $1.worktree.name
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
