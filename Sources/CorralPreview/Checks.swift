// `corral-preview --check` tests the Disk tab's logic: what's chosen, what a review freezes,
// what counts as a yes, and how the list sorts, searches and holds still. The test target sees
// only CorralCore, so these live here, next to the previews. Exits 1 if any fail.
import CorralCore
import CorralUI
import Foundation

@MainActor
private final class Checks {
    var failed = 0
    var passed = 0

    func expect(_ condition: Bool, _ what: String, line: Int = #line) {
        if condition { passed += 1 } else {
            failed += 1
            print("✗ \(what) (Checks.swift:\(line))")
        }
    }

    func equal<T: Equatable>(_ a: T, _ b: T, _ what: String, line: Int = #line) {
        expect(a == b, "\(what): got \(a), expected \(b)", line: line)
    }
}

@MainActor
func runChecks() -> Int32 {
    let t = Checks()
    let suite = "io.github.khoinguyenpham04.corral.check"
    let defaults = UserDefaults(suiteName: suite)!
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func fresh(_ report: DiskReport? = nil) -> PanelModel {
        defaults.removePersistentDomain(forName: suite)
        let model = PanelModel(settings: CorralSettings(defaults: defaults), now: now)
        model.tab = .disk
        model.disk = report ?? PreviewData.disk(now: now)
        return model
    }
    func item(_ model: PanelModel, _ name: String) -> IdleWorktree { model.disk!.worktrees.first { $0.worktree.name == name }! }
    func names(_ items: [IdleWorktree]) -> [String] { items.map(\.worktree.name) }
    func rows(_ list: DiskList) -> [String] {
        list.entries.compactMap { if case let .row(item, _, _) = $0 { item.worktree.name } else { nil } }
    }
    defer { defaults.removePersistentDomain(forName: suite) }

    // What's checked to begin with: Ready, and nothing else.
    do {
        let model = fresh()
        t.equal(Set(names(model.checked)), ["edit-reliability", "admin-dropdown-transition", "comments-page-header", "publish-preview", "calendar-polish"], "Ready starts checked")
        t.expect(!model.isChecked(item(model, "epic-sanderson"), in: .tier(.keep)), "Keeping can't be checked")
    }

    // A choice is remembered, across launches, and by path rather than by section.
    do {
        let model = fresh()
        let reload = item(model, "edit-reliability")
        model.setChecked([reload], false)
        model.setChecked([item(model, "rss-feed")], true)
        let again = CorralSettings(defaults: defaults)
        let feed = item(model, "rss-feed")
        t.equal(again.diskChoices, [reload.id: .keep, feed.id: DiskChoice.go("\(feed.git?.head ?? "-") \(feed.git?.changes ?? -1)")], "choices are saved")

        // It turns into Review work and back to Ready, and stays unchecked all along.
        let before = model.disk!
        var edited = before
        let index = edited.worktrees.firstIndex { $0.id == reload.id }!
        edited.worktrees[index].isStale = true
        model.disk = edited
        t.expect(model.list.review.contains { $0.id == reload.id }, "a changed worktree leaves Ready")
        t.expect(!model.checked.contains { $0.id == reload.id }, "and is still unchecked there")
        model.disk = before
        t.expect(!model.checked.contains { $0.id == reload.id }, "and when it comes back")

        // One nobody chose follows its section.
        let other = before.worktrees.firstIndex { $0.worktree.name == "publish-preview" }!
        var moved = before
        moved.worktrees[other].isStale = true
        model.disk = moved
        t.expect(!model.checked.contains { $0.worktree.name == "publish-preview" }, "an unchosen worktree that leaves Ready is unchecked")

        // Something starts running in a checked one: it leaves the list, not the memory.
        let running = DiskReport(worktrees: before.worktrees.filter { $0.worktree.name != "rss-feed" })
        model.disk = running
        model.disk = before
        t.expect(model.checked.contains { $0.worktree.name == "rss-feed" }, "a worktree back from being in use is still checked")
    }
    let kept = DiskChoices.pruned(["/a": .go("1"), "/b": .keep, "/c": .go("1")], listed: ["/a"]) { $0 == "/b" }
    t.equal(kept, ["/a": .go("1"), "/b": .keep], "only worktrees that are gone are forgotten")
    t.expect(DiskChoices.mayExist("/Volumes/not-connected-\(getpid())/w/a"), "one on a disk that isn't connected may still be there")
    t.expect(!DiskChoices.mayExist("/not-there-\(getpid())/w/a"), "one whose folder is gone isn't")

    // A yes is about what was there: new work in it takes it back.
    do {
        let model = fresh()
        let (feed, reload) = (item(model, "rss-feed"), item(model, "edit-reliability"))
        model.setChecked([feed], true)
        model.setChecked([reload], false)
        model.setChecked([reload], true)
        t.equal(model.settings.diskChoices[reload.id], nil, "checking a Ready one again leaves nothing behind")
        var report = model.disk!
        for index in report.worktrees.indices where [feed.id, reload.id].contains(report.worktrees[index].id) {
            report.worktrees[index].git?.changes = 41
            report.worktrees[index].git?.work = 41
            report.worktrees[index].landing = .open(commits: 6, base: "main")
        }
        model.disk = report
        t.expect(!model.checked.contains { [feed.id, reload.id].contains($0.id) }, "neither is checked with new work in it")
    }

    // Header checkboxes.
    do {
        let model = fresh()
        guard case let .section(ready) = model.list.entries[0] else { fatalError() }
        t.equal(CheckState.of(ready.items.map(\.id)) { _ in true }, .on, "all on")
        t.equal(CheckState.of(["a", "b"]) { $0 == "a" }, .mixed, "some on")
        t.equal(CheckState.of([]) { _ in true }, .off, "none there")
        _ = model.press(.down) // the Ready header
        _ = model.press(.space)
        t.equal(model.checked.count, 0, "a full header unchecks everything under it")
        _ = model.press(.space)
        t.equal(model.checked.count, 5, "and checks it all again")
        model.setChecked([ready.items[0]], false)
        _ = model.press(.space)
        t.equal(model.checked.count, 5, "a mixed header checks the rest")
    }

    // Under review: a copy, frozen when it opened.
    do {
        let model = fresh()
        var agreed = 0
        model.actions.cleanUp = { agreed += 1 }
        model.open(CleanUpReview(rows: model.checked.map { CleanUpReview.Row(item: $0) }, openedAt: now))
        let before = model.review!.rows
        var report = model.disk!
        for index in report.worktrees.indices { report.worktrees[index].usage?.freeable = 1 }
        report.worktrees.removeFirst(5)
        model.disk = report
        t.expect(model.review!.rows == before, "new measurements don't change the page")

        // Not before everything's checked, not in the first 0.6 s, and then once.
        for row in before.dropLast() { model.finish(row.id, .ready(SavePlan())) }
        model.confirmReview(at: now.addingTimeInterval(5))
        t.equal(agreed, 0, "not while one is still being checked")
        model.finish(before.last!.id, .stays("zsh is working in it."))
        t.equal(model.review!.going.count, before.count - 1, "one that stays doesn't hold up the others")
        model.confirmReview(at: now.addingTimeInterval(0.59))
        t.equal(agreed, 0, "a double-click's second click doesn't count")
        model.confirmReview(at: now.addingTimeInterval(0.6))
        t.equal(agreed, 1, "a click after that does")

        // Unchecking the last one still being looked at is enough to go on.
        var waiting = CleanUpReview(rows: before.map { CleanUpReview.Row(item: $0.item) }, openedAt: now)
        for row in before.dropFirst() { waiting.finish(row.id, .ready(SavePlan())) }
        t.expect(waiting.isChecking && !waiting.isReady, "waits for the ones still checked")
        waiting.setIncluded(before[0].id, false)
        t.expect(waiting.isReady, "doesn't wait for one that was unchecked")
        for row in before.dropFirst() { waiting.setIncluded(row.id, false) }
        t.expect(!waiting.isReady, "nothing checked, nothing to agree to")

        model.setIncluded(model.review!.rows[0], false)
        t.expect(model.settings.diskChoices[before[0].id] == .keep, "leaving one out of several is remembered")

        // Read-only turned on meanwhile.
        model.settings.readOnly = true
        model.confirmReview(at: now.addingTimeInterval(9))
        t.equal(agreed, 1, "read-only mode never says yes")
        t.equal(model.checked.count, 0, "or offers anything")
    }

    // Cleaning, one row after another, with Stop.
    do {
        let model = fresh()
        model.open(CleanUpReview(rows: model.checked.map { CleanUpReview.Row(item: $0) }, openedAt: now))
        for row in model.review!.rows { model.finish(row.id, .ready(SavePlan())) }
        model.setIncluded(model.review!.rows[4], false)
        model.startCleaning(at: now)
        t.equal(model.review!.rows.count, 4, "only the ones going stay on the page")
        let ids = model.review!.rows.map(\.id)
        model.startMoving(ids[0])
        model.finishMoving(ids[0], kept: nil)
        model.finishMoving(ids[1], kept: "zsh is working in it.")
        model.finishMoving("/somewhere/else", kept: nil)
        t.equal(model.cleaning, DiskReport.Progress(done: 2, total: 4), "progress counts both")
        t.equal(model.review!.rows.count, 3, "the moved one leaves, the kept one stays")
        t.expect(!model.press(.escape), "Escape closes the panel, not the clean-up")
        t.expect(model.review != nil, "which goes on")
        _ = model.press(.tab)
        _ = model.press(.tab)
        model.stopCleaning(at: now.addingTimeInterval(0.5))
        t.expect(!model.stopsCleaning, "the second half of a double-click on Move doesn't stop it")
        model.stopCleaning(at: now.addingTimeInterval(0.6))
        t.expect(model.stopsCleaning, "Stop is heard")
        model.finishCleaning()
        t.expect(model.review == nil && model.cleaning == nil && !model.stopsCleaning, "and the list is back")

        // Several that stayed: the page says why for each.
        model.open(CleanUpReview(rows: model.checked.map { CleanUpReview.Row(item: $0) }, openedAt: now))
        for row in model.review!.rows { model.finish(row.id, .ready(SavePlan())) }
        model.startCleaning(at: now)
        for (index, row) in model.review!.rows.enumerated() { model.finishMoving(row.id, kept: index < 2 ? "zsh is working in it." : nil) }
        model.finishCleaning()
        t.equal(model.review?.rows.count, 2, "the ones that stayed are still on the page")
        t.equal(DiskText.summary(model.review!), "2 worktrees stay where they are", "which says so")
        t.equal(DiskText.saves(model.review!), "Each row says why.", "and where to look")
        t.expect(DiskText.staying(model.review!) == nil && DiskText.stays(model.review!) == nil, "once")
        model.closeReview()
    }

    // Armed: the list holds still under the pointer, and catches up after.
    do {
        let model = fresh()
        let target = item(model, "edit-reliability")
        var moved: [String] = []
        model.actions.trash = { moved.append($0.worktree.name) }
        t.equal(model.button(for: target), .trash, "a clean one goes in two clicks")
        model.pressButton(of: target)
        let before = model.list
        var report = model.disk!
        report.worktrees.removeAll { $0.worktree.name == "admin-dropdown-transition" }
        report.worktrees[0].usage?.freeable = 1
        model.disk = report
        t.expect(model.list == before, "nothing moves while a button waits for its second click")
        model.pressButton(of: target)
        t.equal(moved, ["edit-reliability"], "the second click moves that one")
        t.expect(model.list != before, "then the list catches up")

        var reviewed: [String] = []
        model.actions.review = { reviewed = names($0) }
        t.equal(model.button(for: item(model, "rss-feed")), .review, "uncommitted files ask for a review")
        model.pressButton(of: item(model, "rss-feed"))
        t.equal(reviewed, ["rss-feed"], "in one click")
        t.expect(model.button(for: item(model, "epic-sanderson")) == nil, "a kept one has no button")
    }

    // Pointing at the list: rows keep their order while sizes come in.
    do {
        let model = fresh()
        let before = rows(model.list)
        model.pointsAtList = true
        var report = model.disk!
        let index = report.worktrees.firstIndex { $0.worktree.name == "calendar-polish" }!
        report.worktrees[index].usage!.freeable = 90 << 30
        model.disk = report
        t.equal(rows(model.list), before, "rows keep their places under the pointer")
        t.expect(model.list.freeable > 90 << 30, "while the numbers move on")
        model.pointsAtList = false
        t.expect(rows(model.list) != before, "and are sorted again once it leaves")
    }

    // Sorting.
    do {
        let model = fresh()
        func ready() -> [String] { model.list.sections[0].items.map(\.worktree.name) }
        t.equal(ready(), ["edit-reliability", "admin-dropdown-transition", "comments-page-header", "publish-preview", "calendar-polish"], "by size, repositories together")
        model.sort(by: .touched)
        t.equal(ready(), ["comments-page-header", "edit-reliability", "admin-dropdown-transition", "publish-preview", "calendar-polish"], "longest untouched first")
        model.sort(by: .name)
        t.equal(ready(), ["admin-dropdown-transition", "comments-page-header", "publish-preview", "edit-reliability", "calendar-polish"], "by what they're called, across repositories")
        t.expect(!model.list.entries.contains { if case .repository = $0 { true } else { false } }, "with no repository headers")
        t.equal(CorralSettings(defaults: defaults).diskSort, .name, "the order is remembered")
    }

    // Searching.
    do {
        let model = fresh()
        model.savedCopies = PreviewData.savedCopies(now: now)
        t.expect(!model.list.isOpen(.tier(.keep)), "Keeping starts folded")
        model.query = "CHANGELOG"
        t.equal(rows(model.list), ["epic-sanderson"], "finds a title in a folded section, whatever the case")
        model.query = "studio publish"
        t.equal(rows(model.list), ["publish-preview"], "every word has to match, in any field")
        model.query = "noah/rss"
        t.equal(rows(model.list), ["rss-feed"], "finds a branch")
        model.query = "カレンダー"
        t.equal(rows(model.list), ["calendar-polish"], "in any script")
        model.query = "csv"
        t.expect(model.list.entries.contains { if case .copy = $0 { true } else { false } }, "finds what was cleaned up")
        model.query = "nothing like it"
        t.equal(model.list.entries.count, 0, "or nothing")
        t.equal(model.checked.count, 5, "a search never changes what's checked")
        t.expect(model.press(.escape), "Escape clears the search")
        t.expect(model.query.isEmpty && !model.list.isOpen(.tier(.keep)), "and the sections fold back")
        t.expect(!model.press(.escape), "then closes the panel")
    }

    // The keyboard.
    do {
        let model = fresh()
        var reviewed = 0
        model.actions.review = { reviewed = $0.count }
        var stops: [DiskStop?] = []
        for _ in 0..<6 {
            _ = model.press(.tab)
            stops.append(model.stop)
        }
        t.equal(stops, [.search, .sort, .list, .primary, .more, .search], "Tab goes round")
        t.expect(!model.press(.space, typing: true) && !model.press(.left, typing: true), "typing is the field's")
        _ = model.press(.enter, typing: true)
        t.equal(model.stop, .list, "Return goes to what was found")
        for _ in 0..<200 { _ = model.press(.down) }
        t.equal(model.cursor, model.list.entries.last?.id, "arrows stop at the end")
        for _ in 0..<200 { _ = model.press(.up) }
        t.equal(model.cursor, model.list.entries.first?.id, "and the start")
        _ = model.press(.left)
        t.expect(!model.list.isOpen(.tier(.ready)), "Left folds a section")
        _ = model.press(.right)
        t.expect(model.list.isOpen(.tier(.ready)), "Right opens it")
        _ = model.press(.tab)
        _ = model.press(.enter)
        t.equal(reviewed, 5, "Return on Review opens it")
        model.pointerUsed()
        t.expect(model.stop == nil, "a click puts the ring away")
    }

    // Saved copies.
    do {
        let model = fresh()
        model.savedCopies = PreviewData.savedCopies(now: now)
        var deleted = 0
        model.actions.deleteSaved = { _ in deleted += 1 }
        model.pressDelete(model.savedCopies[0])
        t.expect(model.armed == nil, "a copy can't go while its worktree is in the Trash")
        model.pressDelete(model.savedCopies[2])
        t.equal(deleted, 0, "asks first")
        model.pressDelete(model.savedCopies[2])
        t.equal(deleted, 1, "then deletes")
    }

    // What rows say.
    do {
        let model = fresh()
        func said(_ name: String) -> [String] { DiskText.work(item(model, name)) }
        t.equal(said("rss-feed"), ["40 uncommitted files, nothing committed"], "nothing committed")
        t.equal(said("sync-blog-demos"), ["3 commits not in main", "2 uncommitted files"], "commits first")
        t.equal(said("playground-toolbar"), ["2 uncommitted files", "the rest is in main"], "never merged with files left over")
        t.equal(said("admin-dropdown-transition"), ["merged into main"], "a tool's own file isn't work")
        t.equal(said("image-toolbar"), ["may have changed, not checked yet"], "stale")
        t.equal(said("theme-tokens"), ["no main branch to compare with"], "no base")
        for one in model.disk!.worktrees where DiskText.work(one).joined().contains("merged") {
            t.expect(one.landing.map { if case .landed = $0 { true } else { false } } == true && one.git?.work == 0, "merged means all of it: \(one.worktree.name)")
        }
        t.equal(DiskText.result(moved: [("a", 0, nil), ("b", 0, nil), ("c", 0, nil)], kept: [("d", "zsh is working in it.")], asked: 4).message, "Moved 3, kept 1", "both halves")
        t.equal(DiskText.result(moved: [("a", 1, nil)], kept: [], asked: 1).detail, "a · saved 1 file", "no branch, no promise about one")
        t.equal(DiskText.result(moved: [("a", 0, "b"), ("c", 0, nil)], kept: [], asked: 5).message, "Moved 2 of 5, then stopped", "stopped")
        t.equal(DiskText.size(0), "1 KB", "never 0 KB")
    }

    // Only what's on screen.
    do {
        let list = DiskList(PreviewData.disk(count: 1000, now: now), now: now)
        t.equal(list.offsets.count, list.entries.count + 1, "every line has a place")
        t.equal(list.height, list.entries.reduce(0) { $0 + $1.height }, "and the list a height")
        for top in stride(from: CGFloat(-300), through: list.height + 300, by: 137) {
            let shown = list.visible(from: top, to: top + 700)
            let expected = list.entries.indices.filter { list.offsets[$0 + 1] > top && list.offsets[$0] <= top + 700 }
            t.expect(Set(expected).subtracting(shown).isEmpty && shown.count <= expected.count + 2, "visible at \(top): \(shown) of \(expected.first ?? -1)...\(expected.last ?? -1)")
        }
        t.expect(DiskList().visible(from: 0, to: 500).isEmpty, "an empty list shows nothing")
    }

    print(t.failed == 0 ? "✓ \(t.passed) checks passed" : "\(t.failed) of \(t.passed + t.failed) checks failed")
    return t.failed == 0 ? 0 : 1
}
