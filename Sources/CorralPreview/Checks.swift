// `corral-preview --check` tests the panel's logic: what's chosen on the Disk tab, what a review
// freezes, what counts as a yes, how the list sorts, searches and holds still, and what the
// Memory tab offers. The test target sees
// only CorralCore, so these live here, next to the previews. Exits 1 if any fail.
import AppKit
import CorralCore
import CorralUI
import SwiftUI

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
        list.entries.compactMap { if case let .row(item, _, _, _) = $0 { item.worktree.name } else { nil } }
    }
    defer { defaults.removePersistentDomain(forName: suite) }

    // What's checked to begin with: what's finished, and nothing else.
    do {
        let model = fresh()
        t.equal(Set(names(model.checked)), ["edit-reliability", "admin-dropdown-transition", "comments-page-header", "publish-preview", "calendar-polish"], "what's finished starts checked")
        t.expect(!model.isChecked(item(model, "epic-sanderson"), in: .tier(.blocked)), "one that can't be moved can't be checked")
    }

    // The hour over the list goes with what it's about, and words over it stay easy to read.
    do {
        let model = fresh()
        var skies: [String: Double] = [:]
        func look(_ name: String) {
            for isDark in [true, false] { skies["\(name), \(isDark ? "dark" : "light")"] = model.headerContrast(isDark: isDark) }
        }
        model.volume = VolumeSpace(available: 61 << 30, total: 994 << 30, device: 1)
        look("night")
        model.volume = VolumeSpace(available: 18 << 30, total: 494 << 30, device: 1)
        look("night on a full disk")
        model.open(CleanUpReview(rows: model.checked.map { CleanUpReview.Row(item: $0) }, openedAt: now.addingTimeInterval(-60)))
        for row in model.review!.rows { model.finish(row.id, PreviewData.check(row.item)) }
        model.startCleaning()
        look("dawn")
        for row in model.review!.rows.dropLast() { model.finishMoving(row.id, kept: nil) }
        look("sunrise")
        model.tab = .memory
        model.snapshot = PreviewData.snapshot(now: now)
        look("sunset")
        model.snapshot.system.pressure = .warning
        look("red")
        model.snapshot.system.pressure = .critical
        look("deep red")
        model.snapshot = Snapshot.empty
        model.snapshot.takenAt = now
        look("dusk")
        for (name, contrast) in skies.sorted(by: { $0.key < $1.key }) {
            t.expect(contrast >= 4.5, "words are easy to read over \(name): \((contrast * 10).rounded() / 10)")
        }
        t.equal(skies.count, 16, "every sky was looked at")
        t.expect(PanelModel.buttonContrast >= 4.5, "words are easy to read on the main button: \((PanelModel.buttonContrast * 10).rounded() / 10)")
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

        // It turns unfinished and back again, and stays unchecked all along.
        let before = model.disk!
        var edited = before
        let index = edited.worktrees.firstIndex { $0.id == reload.id }!
        edited.worktrees[index].isStale = true
        model.disk = edited
        t.expect(model.list.unfinished.contains { $0.id == reload.id }, "a changed worktree is unfinished")
        t.expect(!model.checked.contains { $0.id == reload.id }, "and is still unchecked there")
        model.disk = before
        t.expect(!model.checked.contains { $0.id == reload.id }, "and when it comes back")

        // One nobody chose follows its section.
        let other = before.worktrees.firstIndex { $0.worktree.name == "publish-preview" }!
        var moved = before
        moved.worktrees[other].isStale = true
        model.disk = moved
        t.expect(!model.checked.contains { $0.worktree.name == "publish-preview" }, "an unchosen worktree that turns unfinished is unchecked")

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
        t.equal(model.settings.diskChoices[reload.id], nil, "checking a finished one again leaves nothing behind")
        var report = model.disk!
        for index in report.worktrees.indices where [feed.id, reload.id].contains(report.worktrees[index].id) {
            report.worktrees[index].git?.changes = 41
            report.worktrees[index].git?.work = 41
            report.worktrees[index].landing = .open(commits: 6, base: "main")
        }
        model.disk = report
        t.expect(!model.checked.contains { [feed.id, reload.id].contains($0.id) }, "neither is checked with new work in it")
    }

    // "Select all" and "Deselect all", from the heading or with the space bar on it.
    do {
        let model = fresh()
        guard case let .section(finished) = model.list.entries[0], case let .section(unfinished) = model.list.entries[6] else { fatalError() }
        t.expect(model.allChecked(finished) && !model.allChecked(unfinished), "a heading knows whether all of it is checked")
        _ = model.press(.down) // the first heading
        _ = model.press(.space)
        t.equal(model.checked.count, 0, "Deselect all unchecks everything under it")
        _ = model.press(.space)
        t.equal(model.checked.count, 5, "and Select all checks it again")
        model.setChecked([finished.items[0]], false)
        _ = model.press(.space)
        t.equal(model.checked.count, 5, "with some unchecked, it checks the rest")
        model.toggleAll(unfinished)
        t.equal(model.checked.count, 13, "unfinished ones can all be checked too")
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
        model.finish(before.last!.id, .stays("zsh is running in it."))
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
        model.finishMoving(ids[1], kept: "zsh is running in it.")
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
        for (index, row) in model.review!.rows.enumerated() { model.finishMoving(row.id, kept: index < 2 ? "zsh is running in it." : nil) }
        model.finishCleaning()
        t.equal(model.review?.rows.count, 2, "the ones that stayed are still on the page")
        t.equal(model.review?.staying.count, 2, "with nothing left to agree to")
        model.closeReview()
    }

    // While a row asks for a second click, the list holds still, and catches up after.
    do {
        let model = fresh()
        model.savedCopies = PreviewData.savedCopies(now: now)
        var deleted: [String] = []
        model.actions.deleteSaved = { deleted.append($0.name) }
        model.pressDelete(model.savedCopies[2])
        let before = model.list
        var report = model.disk!
        report.worktrees.removeAll { $0.worktree.name == "admin-dropdown-transition" }
        report.worktrees[0].usage?.freeable = 1
        model.disk = report
        t.expect(model.list == before, "nothing moves while a button waits for its second click")
        model.pressDelete(model.savedCopies[2])
        t.equal(deleted, ["import-csv"], "the second click deletes that one")
        t.expect(model.list != before, "then the list catches up")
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
        func finished() -> [String] { model.list.sections[0].items.map(\.worktree.name) }
        t.equal(finished(), ["edit-reliability", "publish-preview", "admin-dropdown-transition", "comments-page-header", "calendar-polish"], "biggest first, whichever repository")
        model.sort(by: .touched)
        t.equal(finished(), ["comments-page-header", "edit-reliability", "admin-dropdown-transition", "publish-preview", "calendar-polish"], "longest unedited first")
        t.expect(model.list.entries.contains { if case .row(_, _, _, dated: true) = $0 { true } else { false } }, "and rows say when that was")
        model.sort(by: .repository)
        t.equal(finished(), ["edit-reliability", "admin-dropdown-transition", "comments-page-header", "publish-preview", "calendar-polish"], "repositories together")
        model.sort(by: .name)
        t.equal(finished(), ["admin-dropdown-transition", "comments-page-header", "publish-preview", "edit-reliability", "calendar-polish"], "by what they're called")
        t.equal(CorralSettings(defaults: defaults).diskSort, .name, "the order is remembered")
    }

    // With one repository there's nothing to tell apart, and a finished row needs one line.
    do {
        let model = fresh()
        t.expect(model.list.entries.allSatisfy { if case .row(_, _, nil, _) = $0 { false } else { true } }, "with several repositories every row names its own")
        let one = DiskReport(worktrees: model.disk!.worktrees.filter { $0.worktree.repoName == "studio" })
        model.disk = one
        t.expect(model.list.entries.allSatisfy { if case .row(_, _, .some, _) = $0 { false } else { true } }, "with one, none does")
        let heights = model.list.entries.compactMap { if case .row(_, .tier(.finished), _, _) = $0 { $0.height } else { nil } }
        t.equal(Set(heights), [32], "and finished rows are one line")
    }

    // Long sections are cut short until someone asks for the rest. A search has done that already.
    do {
        let model = fresh(PreviewData.disk(count: 60, repositories: 5, now: now))
        let all = model.list.finished.count
        func shown() -> Int { model.list.entries.count { if case .row(_, .tier(.finished), _, _) = $0 { true } else { false } } }
        t.equal(shown(), 8, "eight show")
        t.expect(model.list.entries.contains(.more(.tier(.finished), all - 8, isOpen: false)), "and a line says how many more there are")
        model.toggleCap("finished")
        t.equal(shown(), all, "which shows them all")
        model.toggleCap("finished")
        model.query = "fix"
        t.equal(shown(), model.list.finished.count { $0.worktree.label.contains("Fix") }, "a search shows everything it finds")
        t.equal(model.checked.count, all, "and what's checked doesn't depend on what shows")
    }

    // Searching.
    do {
        let model = fresh()
        model.savedCopies = PreviewData.savedCopies(now: now)
        t.expect(!model.list.isOpen(.tier(.blocked)), "what can't be moved starts folded")
        model.query = "CHANGELOG"
        t.equal(rows(model.list), ["epic-sanderson"], "finds a title in a folded section, whatever the case")
        model.query = "studio publish"
        t.equal(rows(model.list), ["publish-preview"], "every word has to match, in any field")
        model.query = "noah/rss"
        t.equal(rows(model.list), ["rss-feed"], "finds a branch")
        model.query = "カレンダー"
        t.equal(rows(model.list), ["calendar-polish"], "in any script")
        model.query = "csv"
        t.expect(model.list.entries.contains { if case .copy = $0 { true } else { false } }, "finds what was deleted")
        model.query = "nothing like it"
        t.equal(model.list.entries.count, 0, "or nothing")
        t.equal(model.checked.count, 5, "a search never changes what's checked")
        t.expect(model.press(.escape), "Escape clears the search")
        t.expect(model.query.isEmpty && !model.list.isOpen(.tier(.blocked)), "and the sections fold back")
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
        _ = model.press(.right)
        t.expect(model.list.isOpen(.tier(.blocked)), "Right opens a section")
        _ = model.press(.left)
        t.expect(!model.list.isOpen(.tier(.blocked)), "Left folds it")
        for _ in 0..<200 { _ = model.press(.up) }
        t.equal(model.cursor, model.list.entries.first?.id, "and the start")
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

    // What rows say: why they aren't finished, in a few words, and nothing when they are.
    do {
        let model = fresh()
        let said = Dictionary(model.disk!.worktrees.map { ($0.worktree.name, $0.reason(now: now)) }, uniquingKeysWith: { first, _ in first })
        t.equal(said["rss-feed"], "40 uncommitted files", "nothing committed")
        t.equal(said["sync-blog-demos"], "3 commits and 2 files not in main", "both at once")
        t.equal(said["playground-toolbar"], "2 uncommitted files", "files left over")
        t.equal(said["admin-dropdown-transition"], .some(nil), "a tool's own file isn't work")
        t.equal(said["image-toolbar"], "Changed recently", "changed since Corral looked")
        t.equal(said["marketing-template"], "Edited 7 h ago", "edited today")
        t.equal(said["theme-tokens"], "No main branch", "nothing to compare with")
        t.equal(said["search-rebase"], "Rebase in progress", "in the middle of something")
        t.equal(said["epic-sanderson"], "In use by zsh", "in use")
        for one in model.disk!.worktrees { t.equal(one.reason(now: now) == nil, one.tier(now: now) == .finished, "only a finished one says nothing: \(one.worktree.name)") }

        let some = DiskText.result(moved: 3, kept: [("docs", "zsh is running in it.")], asked: 4)
        t.equal(some.message, "Moved 3 of 4 worktrees to the Trash", "how many went")
        t.equal(some.detail, "“docs” stayed. zsh is running in it.", "and why one didn't")
        t.equal(DiskText.result(moved: 2, kept: [], asked: 5).message, "Moved 2 of 5 worktrees to the Trash", "stopped part way")
        t.equal(DiskText.result(moved: 1, kept: [], asked: 1).message, "Moved 1 worktree to the Trash", "all of it")
        t.expect(DiskText.result(moved: 1, kept: [], asked: 1).detail == nil, "with nothing to add")
        t.equal(DiskText.result(moved: 0, kept: [("docs", "It's locked.")], asked: 1).message, "Nothing was moved", "none of it")

        t.equal(DiskText.commits(of: item(model, "sync-blog-demos")), "3 commits stay on its branch", "a review says where commits stay")
        t.expect(DiskText.commits(of: item(model, "edit-reliability")) == nil, "and nothing when main has them")
        var detached = item(model, "sync-blog-demos")
        detached.worktree.branch = nil
        t.equal(DiskText.commits(of: detached), "3 commits not in main", "without promising a branch it isn't on")
    }

    // The figure is what the rows someone can choose add up to, and the notice about a full disk
    // says the same.
    do {
        let model = fresh()
        let movable = model.list.finished + model.list.unfinished
        t.equal(model.list.freeable, DiskReport.freeable(movable), "what can be moved")
        t.expect(DiskReport.freeable(model.list.blocked) > 0, "though what can't takes room too")
        model.tab = .memory
        model.volume = VolumeSpace(available: 5 << 30, total: 500 << 30, device: movable[0].usage!.device)
        t.equal(model.diskNudge, model.list.freeable, "the notice agrees")
    }

    // The search field keeps its place while a long list loads.
    do {
        let model = fresh()
        model.measured(PreviewData.disk(count: 40, now: now))
        t.expect(model.showsTools && model.settings.hasLongList, "a long list can be searched")
        t.expect(PanelModel(settings: model.settings, now: now).showsTools, "and next time from the start")
        model.measured(PreviewData.disk(count: 3, now: now))
        t.expect(!model.showsTools && !model.settings.hasLongList, "a short one can't")
    }

    // A leaked server someone keeps isn't suggested again, on its row or in the footer.
    do {
        let model = fresh()
        model.snapshot = PreviewData.snapshot(now: now)
        let row = model.snapshot.checkouts.first { !model.leakedOnly($0).isEmpty }!
        let before = model.leakedServers.count
        model.keep(model.leakedOnly(row))
        t.expect(model.leakedOnly(row).isEmpty, "its row stops saying so")
        t.equal(model.leakedServers.count, before - row.groups.count, "and the footer stops counting it")
    }

    // An agent waiting for an answer isn't idle, however long it has waited.
    do {
        let model = fresh()
        var snapshot = PreviewData.snapshot(now: now)
        model.snapshot = snapshot
        let idle = model.idleAgents.count
        let place = snapshot.checkouts.firstIndex { !model.idleAgents(in: $0).isEmpty }!
        let agent = snapshot.checkouts[place].groups.firstIndex { model.isIdle($0) && model.canHibernate($0) }!
        snapshot.checkouts[place].groups[agent].agent?.state = .waiting
        model.snapshot = snapshot
        t.equal(model.idleAgents.count, idle - 1, "sleep leaves it alone")
        t.expect(model.canHibernate(snapshot.checkouts[place].groups[agent]), "though it can go to sleep from its own row")
    }

    // A page's height is known before it's drawn, so what's drawn has to match it, row by row.
    do {
        func chrome(_ model: PanelModel, _ content: CGFloat) -> CGFloat {
            model.scrolls = false
            let host = NSHostingView(rootView: PanelView(model: model))
            return host.fittingSize.height - content - (model.showsTools ? 40 : 0)
        }
        let model = fresh()
        model.savedCopies = PreviewData.savedCopies(now: now)
        let expected = chrome(model, model.list.height)
        model.folded = []
        t.equal(chrome(model, model.list.height), expected, "with every section open")
        model.opened = Set(model.list.blocked.map(\.id))
        t.equal(chrome(model, model.list.height), expected, "and what can't be moved saying why")
        model.query = "studio"
        t.equal(chrome(model, model.list.height), expected, "while searching")
        model.query = ""
        model.open(CleanUpReview(rows: (model.list.finished + model.list.unfinished).map { CleanUpReview.Row(item: $0) }, openedAt: now))
        for row in model.review!.rows { model.finish(row.id, PreviewData.check(row.item)) }
        model.review!.expanded = Set(model.review!.rows.prefix(3).map(\.id))
        t.equal(chrome(model, model.review!.entries.reduce(6) { $0 + $1.height }), expected, "and under review, with files showing")
    }

    // Every reason a worktree stays fits the lines its row keeps for it.
    do {
        let holds: [Hold] = [
            .unsavedCommits(2), .inUse("zsh"), .inUse("Fix the flaky publish test on the CI runners"), .hibernated, .locked, .submodules, .busy("cherry-pick"),
            .nested("/Users/someone/Developer/meadow/.claude/worktrees/table-color/packages/theme"), .unchecked, .unreadable, .untrackable, .tooBigToSave(212 << 20),
        ]
        let sample = fresh().disk!.worktrees[0]
        for reason in holds.map(\.reason) {
            guard case let .row(row, _) = CleanUpReview(rows: [.init(item: sample, check: .stays(reason))]).entries[0] else { fatalError() }
            let kept = Int((CleanUpReview.Entry.row(row, isOpen: false).height - 44) / 14) + 1
            let drawn = (reason as NSString).boundingRect(
                with: NSSize(width: 326, height: 1000), options: .usesLineFragmentOrigin, attributes: [.font: NSFont.systemFont(ofSize: 11.5)]
            )
            t.expect(Int((drawn.height / 14).rounded()) <= kept, "\(kept) lines for “\(reason)”")
        }
    }

    // One that can't be moved says why and what to do about it, by pointer or by keyboard.
    do {
        let model = fresh()
        var fixed: [String] = []
        model.actions.fix = { fix, item in fixed.append("\(fix) \(item.worktree.name)") }
        var opened: [String] = []
        model.actions.openTerminal = { opened.append($0) }
        model.toggleSection(.tier(.blocked))
        let detached = item(model, "review-pr3582")
        while model.cursor != detached.id { _ = model.press(.down) }
        let closed = model.list.height
        t.expect(model.press(.enter) && model.opened == [detached.id], "Return opens the row")
        t.expect(model.list.height > closed + 40, "and the list has room for what's under it")
        t.expect(model.press(.down) && model.cursor == "help:" + detached.id, "Down goes to its buttons")
        t.expect(model.press(.space) && fixed == ["branch review-pr3582"], "Space presses the first, which makes a branch: \(fixed)")
        t.expect(model.press(.right) && model.press(.enter) && opened == [detached.worktree.path], "Right goes to the next")
        _ = model.press(.right)
        _ = model.press(.right)
        t.equal(model.choice, 2, "and stops at the last")
        for _ in 0..<3 { _ = model.press(.left) }
        t.expect(model.opened.isEmpty && model.cursor == detached.id, "Left past the first closes it")
        t.equal(model.list.height, closed, "and the list is as it was")
        model.fixing = [detached.id]
        model.opened = [detached.id]
        _ = model.press(.down)
        _ = model.press(.enter)
        t.equal(fixed.count, 1, "nothing is done twice at once")
        model.fixing = []
        model.settings.readOnly = true
        _ = model.press(.enter)
        t.expect(fixed.count == 1 && opened.count == 2, "in read-only mode the first button is another")
    }

    // An agent asleep in a worktree doesn't keep it, but it isn't finished either.
    do {
        let model = fresh()
        let sleeping = item(model, "cache-headers")
        t.expect(names(model.list.unfinished).contains("cache-headers") && !model.checked.contains(sleeping), "it's unfinished, and starts unchecked")
        t.equal(sleeping.reason(now: now), "Has a sleeping agent", "and says why")
        model.setChecked([sleeping], true)
        t.expect(model.checked.contains(sleeping), "and can go")
    }

    // Pressing the icon while the panel is open closes it, and letting go doesn't open it again.
    do {
        var press = ClosingPress()
        let icon = CGPoint(x: 1200, y: 1100)
        t.expect(!press.began(icon, time: 100), "the first click opens it")
        press.note(at: icon, time: 105)
        t.expect(press.began(CGPoint(x: 1202, y: 1099), time: 105.2), "the second one closed it already")
        t.expect(!press.began(icon, time: 105.4), "and the third opens it, however soon")
        press.note(at: CGPoint(x: 600, y: 400), time: 110)
        t.expect(!press.began(icon, time: 110.3), "a click elsewhere closed it: the icon opens it")
        press.note(at: icon, time: 120)
        t.expect(!press.began(icon, time: 300), "and one that ended somewhere else is forgotten")
    }

    // Only what's on screen.
    do {
        let list = DiskList(PreviewData.disk(count: 1000, now: now), now: now, uncapped: ["finished", "unfinished"])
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
