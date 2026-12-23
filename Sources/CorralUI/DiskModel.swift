import CorralCore
import Foundation
import SwiftUI

/// Where the keyboard can be on the Disk tab, in Tab's order. The list is one stop, and the
/// arrows move through it.
public enum DiskStop: Sendable, Equatable {
    case search, sort, list
    /// The footer's quieter button, Cancel.
    case secondary
    /// The footer's main one: Review, Move to Trash, Stop or Undo, whichever is there.
    case primary
    case more
}

/// A key the Disk tab understands.
public enum PanelKey: Sendable {
    case up, down, left, right, space, enter, tab, backTab, escape, find, delete
}

// MARK: Measuring

extension PanelModel {
    /// Takes in what Corral measured since. Worktrees that come, go or change section slide into
    /// place; a new size alone just shows, since sliding rows about for it would cost more than
    /// everything else a sample does.
    public func measured(_ report: DiskReport?) {
        guard report != disk else { return }
        var places: [String: DiskList.SectionID] = [:]
        for section in [list.finished, list.unfinished, list.blocked] {
            let id = section.first.map { DiskList.section(of: $0, now: now) }
            for item in section { places[item.id] = id }
        }
        let settled = (report?.worktrees.count ?? 0) == list.total && report?.worktrees.allSatisfy { places[$0.id] == DiskList.section(of: $0, now: now) } ?? true
        if settled {
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { disk = report }
        } else {
            withAnimation(Motion.data) { disk = report }
        }
        if report != nil, settings.hasLongList != isLong { settings.hasLongList = isLong }
    }
}

// MARK: Choosing

extension PanelModel {
    static let copyPrefix = "copy:"

    public func tier(of section: DiskList.SectionID) -> Tier? {
        if case let .tier(tier) = section, tier != .blocked { tier } else { nil }
    }

    /// Whether a section's worktrees have checkboxes.
    func isCheckable(_ section: DiskList.SectionID) -> Bool { canAct && tier(of: section) != nil }

    public func isChecked(_ item: IdleWorktree, in section: DiskList.SectionID) -> Bool {
        tier(of: section).map { DiskChoices.isChecked(item, tier: $0, choices: settings.diskChoices) } ?? false
    }

    /// Checks or unchecks worktrees, and remembers it.
    public func setChecked(_ items: [IdleWorktree], _ checked: Bool) {
        disarm()
        var choices = settings.diskChoices
        for item in items where !trashing.contains(item.id) {
            // Checked is what a finished one is anyway. Written down, it would stay checked with new work in it.
            choices[item.id] = checked && item.tier(now: now) == .finished ? nil : DiskChoice(checked, item)
        }
        if choices != settings.diskChoices { settings.diskChoices = choices }
    }

    /// Whether everything in a section is checked, for what its heading offers.
    public func allChecked(_ section: DiskList.Section) -> Bool {
        let choices = settings.diskChoices
        let tier = tier(of: section.id) ?? .blocked
        return section.items.allSatisfy { trashing.contains($0.id) || DiskChoices.isChecked($0, tier: tier, choices: choices) }
    }

    /// Checks everything in a section, or unchecks it when all of it is checked already.
    public func toggleAll(_ section: DiskList.Section) { setChecked(section.items, !allChecked(section)) }

    /// What Review opens with: every checked worktree, whatever the search is showing, minus
    /// any already on their way.
    public var checked: [IdleWorktree] {
        guard canAct else { return [] }
        let choices = settings.diskChoices
        return list.finished.filter { DiskChoices.isChecked($0, tier: .finished, choices: choices) && !trashing.contains($0.id) }
            + list.unfinished.filter { DiskChoices.isChecked($0, tier: .unfinished, choices: choices) && !trashing.contains($0.id) }
    }

    private var isLong: Bool { list.total > 8 }

    /// Whether the search field and sort menu are worth their line. While the list loads, they
    /// keep the place they had last time.
    public var showsTools: Bool { review == nil && ((disk == nil ? settings.hasLongList : isLong) || searching || !query.isEmpty) }

    static func armID(_ copy: SavedCopy) -> String { copyPrefix + copy.id.uuidString }

    /// Deletes a saved copy in two steps: the menu's item, or the Delete key, asks on the row,
    /// and a click there answers. Not while the worktree is in the Trash, where the copy is what
    /// restoring it checks against.
    public func pressDelete(_ copy: SavedCopy) {
        guard canAct, !copy.isInTrash, !restoring.contains(copy.id) else { return }
        if armed == Self.armID(copy) {
            disarm()
            actions.deleteSaved(copy)
        } else {
            // Longer than a click on a button: the pointer comes from a menu.
            arm(Self.armID(copy), for: 8)
        }
    }

    // MARK: Ones that can't be moved

    /// Opens a row to say why its worktree stays and what to do about it, or closes it.
    func toggleHelp(_ item: IdleWorktree) {
        withAnimation(Motion.layout) { opened.formSymmetricDifference([item.id]) }
    }

    func take(_ way: DiskHelp.Way, for item: IdleWorktree) {
        switch way {
        case let .fix(fix):
            guard canAct, !fixing.contains(item.id) else { return }
            actions.fix(fix, item)
        case .terminal: actions.openTerminal(item.worktree.path)
        case let .finder(path): actions.reveal(path)
        }
    }

    /// The agents asleep in a worktree.
    func sleepers(in item: IdleWorktree) -> [HibernationRecord] {
        hibernated.filter { record in item.worktree.isAround(record.cwd) }
    }

    // MARK: Reviewing

    /// "Review", with everything that's checked, in the list's order.
    func pressReview() { actions.review(DiskList.sorted(checked, by: settings.diskSort)) }

    /// "Move to Trash" on the review page. A click that comes too soon, or before every
    /// worktree has been looked at, does nothing.
    public func confirmReview(at now: Date = Date()) {
        guard canAct, cleaning == nil, review?.accepts(at: now) == true else { return }
        actions.cleanUp()
    }

    /// Opens the review in the list's place. Whatever Corral measures from here on, the page
    /// shows these worktrees as they are now, until each one's check comes back.
    public func open(_ review: CleanUpReview) {
        disarm()
        toast = nil
        if self.review == nil { listReturn = listTop }
        withAnimation(Motion.layout) { self.review = review }
        if stop != nil { stop = .list }
        cursor = review.rows.first?.id
    }

    public func closeReview() {
        guard review != nil else { return }
        withAnimation(Motion.layout) { review = nil }
        if stop != nil { stop = .primary }
        cursor = nil
    }

    /// A check came back.
    public func finish(_ id: String, _ check: CleanUpReview.Check, item: IdleWorktree? = nil) {
        guard cleaning == nil else { return }
        withAnimation(Motion.layout) { review?.finish(id, check, item: item) }
    }

    /// Leaves a worktree out of the clean-up, or puts it back in. The list remembers it, unless
    /// the review is about that one worktree.
    public func setIncluded(_ row: CleanUpReview.Row, _ included: Bool) {
        guard cleaning == nil, row.stays == nil, let review else { return }
        self.review?.setIncluded(row.id, included)
        if review.rows.count > 1 { setChecked([row.item], included) }
    }

    func toggleFiles(_ id: String) {
        withAnimation(Motion.layout) { review?.toggleFiles(id) }
    }

    /// The page turns from asking to doing: only the worktrees that are going stay on it.
    public func startCleaning(at now: Date = Date()) {
        guard let going = review?.going else { return }
        stopsCleaning = false
        cleaningSince = now
        cleaning = DiskReport.Progress(done: 0, total: going.count)
        withAnimation(Motion.layout) {
            review?.rows = going
            review?.expanded = []
        }
        if stop != nil { stop = .primary }
    }

    /// Turns to the next worktree.
    public func startMoving(_ id: String) {
        guard review?.rows.contains(where: { $0.id == id }) == true else { return }
        withAnimation(Motion.layout) { review?.moving = id }
    }

    /// One is done: its row leaves, or stays and says why.
    public func finishMoving(_ id: String, kept: String?) {
        guard cleaning != nil, review?.rows.contains(where: { $0.id == id }) == true else { return }
        withAnimation(Motion.layout) {
            review?.moving = nil
            if let kept { review?.finish(id, .stays(kept)) } else { review?.rows.removeAll { $0.id == id } }
            cleaning?.done += 1
        }
    }

    /// Back to the list. When several stayed, the page stays too and says why each did: a toast
    /// has room for one.
    public func finishCleaning() {
        cleaning = nil
        stopsCleaning = false
        guard let staying = review?.staying, staying.count > 1 else { return closeReview() }
        withAnimation(Motion.layout) { review?.rows = staying }
        if stop != nil { stop = .secondary }
    }

    /// Stop takes the place of the button that started it, so the second half of a double-click
    /// or a double Return on that one doesn't count.
    public func stopCleaning(at now: Date = Date()) {
        guard cleaning != nil, now.timeIntervalSince(cleaningSince) >= CleanUpReview.deaf else { return }
        stopsCleaning = true
    }
}

// MARK: Keyboard

extension PanelModel {
    /// The stops there are now, in Tab's order.
    var stops: [DiskStop] {
        var stops: [DiskStop] = []
        if showsTools { stops += [.search, .sort] }
        if !cursorIDs.isEmpty { stops.append(.list) }
        if toast == nil, review != nil, cleaning == nil { stops.append(.secondary) }
        if toast != nil || review != nil || !checked.isEmpty { stops.append(.primary) }
        if review == nil, toast == nil { stops.append(.more) }
        return stops
    }

    /// What the arrows move through: every line of the list, or the review's worktrees.
    private var cursorIDs: [String] {
        if let review { return review.rows.map(\.id) }
        return list.entries.map(\.id)
    }

    /// A key pressed on the Disk tab, and whether it meant something. `typing` is while the
    /// search field has the keyboard, and then letters, spaces and sideways arrows are its own.
    public func press(_ key: PanelKey, typing: Bool = false) -> Bool {
        guard tab == .disk else { return false }
        switch key {
        case .escape:
            return escape()
        case .find:
            guard review == nil, list.total > 0 || !list.entries.isEmpty else { return false }
            withAnimation(Motion.layout) { searching = true }
            stop = .search
            return true
        case .tab: return moveStop(1)
        case .backTab: return moveStop(-1)
        case .up, .down:
            moveCursor(key == .down ? 1 : -1)
            return true
        case .enter where typing:
            moveCursor(1)
            return true
        default:
            guard !typing, let stop else { return false }
            return act(key, at: stop)
        }
    }

    /// Escape takes back one thing at a time: the search, a waiting button, the review. False
    /// when there's nothing left but to close the panel.
    private func escape() -> Bool {
        if armed != nil {
            disarm()
            return true
        }
        if review != nil {
            guard cleaning == nil else { return false }
            actions.cancelReview()
            return true
        }
        guard searching || !query.isEmpty else { return false }
        let had = !query.isEmpty
        withAnimation(Motion.layout) {
            query = ""
            searching = false
        }
        stop = nil
        return had
    }

    private func moveStop(_ step: Int) -> Bool {
        let stops = self.stops
        guard !stops.isEmpty else { return true }
        let index = stop.flatMap { stops.firstIndex(of: $0) }.map { ($0 + step + stops.count) % stops.count } ?? (step > 0 ? 0 : stops.count - 1)
        stop = stops[index]
        if stop == .list, cursor.map({ !cursorIDs.contains($0) }) ?? true { cursor = cursorIDs.first }
        return true
    }

    private func moveCursor(_ step: Int) {
        let ids = cursorIDs
        guard !ids.isEmpty else { return }
        let at = cursor.flatMap { id in ids.firstIndex(of: id) }
        cursor = if stop == .list, let at { ids[min(max(at + step, 0), ids.count - 1)] } else { ids[at ?? 0] }
        stop = .list
    }

    func focusSearch() {
        stop = .search
        cursor = nil
    }

    /// The field lost the keyboard some other way than Tab.
    func leaveSearch() { stop = nil }

    /// The pointer took over: the keyboard's ring goes, except from the field being typed in.
    public func pointerUsed() {
        if stop != nil, stop != .search { stop = nil }
    }

    private func act(_ key: PanelKey, at stop: DiskStop) -> Bool {
        let pressed = key == .space || key == .enter
        switch stop {
        case .list: return review == nil ? actInList(key) : actInReview(key)
        case .primary where pressed: pressPrimary()
        case .secondary where pressed: actions.cancelReview()
        case .sort where pressed: opensMenu = .sort
        case .more where pressed: opensMenu = .more
        default: return false
        }
        return true
    }

    /// The footer's main button, whatever it is right now.
    func pressPrimary() {
        if let toast {
            self.toast = nil
            if let action = toast.action { actions.undo(action) }
        } else if cleaning != nil {
            stopCleaning()
        } else if review != nil {
            confirmReview()
        } else if !checked.isEmpty {
            pressReview()
        }
    }

    private func actInList(_ key: PanelKey) -> Bool {
        guard let entry = list.entries.first(where: { $0.id == cursor }) else { return false }
        let pressed = key == .space || key == .enter
        switch entry {
        case let .section(section) where section.id.folds:
            guard pressed || (key == .right && !section.isOpen) || (key == .left && section.isOpen) else { return false }
            withAnimation(Motion.layout) { toggleSection(section.id) }
        case let .section(section):
            guard pressed, isCheckable(section.id) else { return false }
            toggleAll(section)
        case let .row(item, .tier(.blocked), _, _):
            let open = opened.contains(item.id)
            guard pressed || key == .right && !open || key == .left && open else { return false }
            toggleHelp(item)
        case let .help(item):
            let ways = DiskHelp.ways(item, canAct: canAct)
            switch key {
            case .left where choice == 0:
                cursor = item.id
                toggleHelp(item)
            case .left: choice -= 1
            case .right: choice = min(choice + 1, ways.count - 1)
            case .space, .enter: take(ways[min(choice, ways.count - 1)], for: item)
            default: return false
            }
        case let .row(item, section, _, _):
            guard pressed, isCheckable(section) else { return false }
            setChecked([item], !isChecked(item, in: section))
        case let .copy(copy):
            guard canAct, pressed || key == .delete else { return false }
            if key == .delete { pressDelete(copy) } else if !restoring.contains(copy.id) { actions.restore(copy) }
        case let .more(section, _, _):
            guard pressed else { return false }
            withAnimation(Motion.layout) { toggleCap(section.name) }
        }
        return true
    }

    private func actInReview(_ key: PanelKey) -> Bool {
        guard let review, let row = review.rows.first(where: { $0.id == cursor }) else { return false }
        let open = review.expanded.contains(row.id)
        switch key {
        case .space: setIncluded(row, !row.included)
        case .enter: toggleFiles(row.id)
        case .right where !open, .left where open: toggleFiles(row.id)
        default: return false
        }
        return true
    }
}
