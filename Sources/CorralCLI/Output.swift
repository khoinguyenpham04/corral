import CorralCore
import Darwin
import Foundation

/// Terminal rendering for the CLI: aligned columns, ember orange where it helps.
struct Output {
    let color: Bool
    let width: Int

    init(color: Bool) {
        self.color = color
        var size = winsize()
        width = ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 40 ? min(Int(size.ws_col), 120) : 100
    }

    private func paint(_ text: String, _ code: String) -> String { color ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text }
    func bold(_ text: String) -> String { paint(text, "1") }
    func dim(_ text: String) -> String { paint(text, "2") }
    func ember(_ text: String) -> String { paint(text, "38;2;255;82;20") }
    func moon(_ text: String) -> String { paint(text, "38;2;255;184;52") }

    func tint(_ bucket: Bucket, _ text: String) -> String {
        switch bucket {
        case .agents: paint(text, "38;2;255;82;20")
        case .stacks: paint(text, "38;2;255;184;52")
        case .build: paint(text, "38;2;189;122;255")
        case .leaked: paint(text, "38;2;255;105;103")
        case .shared, .other: dim(text)
        }
    }

    func line(_ text: String) { print(text) }

    /// A column `length` characters wide that always ends in at least one space, truncating
    /// with an ellipsis when needed.
    func fit(_ text: String, _ length: Int) -> String {
        if text.count < length { return text.padding(toLength: length, withPad: " ", startingAt: 0) }
        return String(text.prefix(max(0, length - 2))) + "… "
    }

    func right(_ text: String, _ length: Int) -> String {
        String(repeating: " ", count: max(0, length - text.count)) + text
    }

    func list(_ snapshot: Snapshot, idleAfter: TimeInterval) {
        let now = Date()
        let system = snapshot.system
        var header = bold("Corral") + dim(" · ") + Format.bytes(snapshot.trackedMemory) + dim(" in worktrees")
        header += dim(" · pressure ") + (system.pressure == .normal ? system.pressure.rawValue : ember(system.pressure.rawValue))
        if system.swapUsed > 0 { header += dim(" · swap ") + Format.bytes(system.swapUsed) }
        line(header)
        line("")

        if snapshot.checkouts.isEmpty { line(dim("  Nothing is running in a git checkout.")) }
        let nameWidth = max(24, width - 46)
        for checkout in snapshot.checkouts {
            let idle = checkout.agents.filter { ($0.agent?.idleFor(now: now) ?? 0) >= idleAfter }.count
            var context: [String] = []
            if checkout.kind == .worktree { context.append(checkout.repoName) }
            if checkout.kind == .main { context.append("main checkout") }
            if checkout.kind == .project { context.append("not in git") }
            if let edited = checkout.lastEdited { context.append("edited " + Format.ago(now.timeIntervalSince(edited))) }
            let moonText = idle > 0 ? moon(" ☾\(idle)") : ""
            line(bold(fit(checkout.name, nameWidth)) + dim(fit(context.joined(separator: " · "), 30)) + right(Format.bytes(checkout.memory), 9) + moonText)
            for group in checkout.groups where group.memory >= 5 << 20 || group.agent != nil {
                groupLine(group, now: now, nameWidth: nameWidth)
            }
        }

        if !snapshot.shared.isEmpty {
            line("")
            line(bold(fit("Shared", nameWidth)) + dim(fit("not tied to one checkout", 30)) + right(Format.bytes(snapshot.sharedMemory), 9))
            for group in snapshot.shared.prefix(8) { groupLine(group, now: now, nameWidth: nameWidth) }
        }

        line("")
        line(bold(fit("Other apps", nameWidth)) + dim(fit("everything else you run", 30)) + right(Format.bytes(snapshot.elsewhereMemory), 9))
        for app in snapshot.elsewhere.prefix(6) {
            let count = app.processCount > 1 ? "\(app.processCount) processes" : ""
            line("  " + fit(app.name, nameWidth - 2) + dim(fit(count, 30)) + right(Format.bytes(app.memory), 9))
        }

        let idle = snapshot.agents.filter { ($0.agent?.canHibernate ?? false) && ($0.agent?.idleFor(now: now) ?? 0) >= idleAfter }
        line("")
        if idle.isEmpty {
            line(dim("No agents idle for \(Format.duration(idleAfter)) or more."))
        } else {
            let freed = Format.bytes(idle.reduce(0) { $0 + $1.memory })
            line(moon("☾ ") + "\(idle.count) idle agent\(idle.count == 1 ? "" : "s") · \(freed)" + dim("  →  ") + bold("corral hibernate"))
        }
    }

    func groupLine(_ group: ProcessGroup, now: Date, nameWidth: Int) {
        let kind: String
        var status: String
        switch group.bucket {
        case .agents: kind = "agent"
        case .stacks: kind = "stack"
        case .build: kind = "build"
        case .shared: kind = "shared"
        case .leaked: kind = "leaked"
        case .other: kind = "other"
        }
        var working = false
        if let agent = group.agent {
            working = agent.state == .working
            let idle = agent.state == .waiting ? "needs you" : Format.idle(agent.idleFor(now: now)).lowercased()
            status = agent.host.name + " · " + (working ? "working" : idle)
        } else if group.isOrphaned {
            status = "orphaned · started " + Format.ago(now.timeIntervalSince(group.startedAt))
        } else {
            status = group.detail ?? ""
        }
        let cell = fit(status, 30)
        line("  " + tint(group.bucket, fit(kind, 7)) + fit(group.displayTitle, nameWidth - 9) + (working ? ember(cell) : dim(cell)) + right(Format.bytes(group.memory), 9))
    }

    func agents(_ groups: [ProcessGroup], snapshot: Snapshot) {
        if groups.isEmpty { line(dim("No agent sessions running.")); return }
        for group in groups { agentLine(group, snapshot: snapshot) }
    }

    func agentLine(_ group: ProcessGroup, snapshot: Snapshot) {
        guard let agent = group.agent else { return }
        let now = Date()
        let place = snapshot.checkout(containing: group.id)?.name ?? "—"
        let state = agent.state == .working ? ember(fit("working", 12))
            : agent.state == .waiting ? moon(fit("needs you", 12)) : fit(Format.idle(agent.idleFor(now: now)).lowercased(), 12)
        let id = dim(fit(String(group.rootPID), 7))
        line(id + fit(agent.displayTitle, max(20, width - 70)) + "  " + state + dim(fit(agent.host.name, 16)) + dim(fit(place, 22)) + right(Format.bytes(group.memory), 9))
    }

    /// "Oct 16 15:02  stopped     astro dev :4323     post-haste      2.3 GB  from the panel".
    /// `copies` are the names of the saved copies there still are.
    func activityLine(_ entry: ActivityEntry, copies: Set<String>) {
        let date = entry.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        let verb: String
        switch entry.action {
        case .hibernated: verb = moon(fit("hibernated", 12))
        case .stopped: verb = ember(fit("stopped", 12))
        case .failed: verb = paint(fit("didn't stop", 12), "38;2;255;105;103")
        case .woke: verb = fit("woke", 12)
        case .forgot: verb = dim(fit("forgot", 12))
        case .trashed: verb = paint(fit("trashed", 12), "38;2;255;105;103")
        case .restored: verb = fit("put back", 12)
        }
        let memory = [.woke, .forgot, .restored].contains(entry.action) ? "" : Format.bytes(entry.memory)
        line(dim(fit(date, 15)) + verb + fit(entry.title, max(20, width - 76)) + dim(fit(entry.checkout ?? "", 22)) + right(memory, 8) + "  " + dim(entry.source.label))
        // What's in its copy, and how to get it back while the copy is still there.
        guard let saved = entry.saved, copies.contains(saved.copy) else { return }
        let restore = "corral restore " + saved.copy.suffix(8)
        line(String(repeating: " ", count: 27) + dim([entry.savedSummary, restore].compactMap { $0 }.joined(separator: " · ")))
    }

    /// "Put back table-color · ~/dev/meadow/.claude/worktrees/table-color", and why it isn't on its branch.
    func restored(_ name: String, to path: String, branch: String?, reason: WorktreeTrash.OffBranch.Reason? = nil) {
        let branch = branch ?? "its branch"
        let note = switch reason {
        case nil: ""
        case .moved?: ". \(branch) has moved on since, so it's detached: git switch \(branch) to catch up"
        case .ahead?: ". It has new commits that are on no branch yet: git switch -c NAME in it keeps them"
        case .gone?: ". \(branch) was deleted or renamed, so it's detached"
        case .taken?: ". \(branch) is checked out in another worktree now, so it's detached"
        case .unknown?: ". Git couldn't put it back on \(branch), so it's detached"
        }
        line("Put back " + bold(name) + dim(" · " + Format.path(path) + note))
    }

    /// The worktrees there's still a copy of, newest first: what `corral restore` takes, its name
    /// and repo, when it went, what the copy has, and where the worktree is.
    func saved(_ copies: [SavedCopy], in folder: URL) {
        guard !copies.isEmpty else {
            line(dim("No saved copies. Corral keeps one of each worktree it moves to the Trash, until it's back or you delete the copy."))
            return
        }
        let bytes = Format.bytes(copies.reduce(0) { $0 + $1.plan.bytes })
        line(bold("Saved copies") + dim(" · \(copies.count) · ") + bytes)
        let nameWidth = min(max(20, width - 84), max(12, (copies.map(\.label.count).max() ?? 0) + 2))
        let now = Date()
        for copy in copies {
            var what = copy.plan.summary ?? "nothing git doesn't have"
            if !copy.plan.leftOut.isEmpty { what += ", \(copy.plan.leftOut.count) too big to keep" }
            line(
                dim(fit(String(copy.folder.suffix(8)), 10)) + fit(copy.label, nameWidth) + dim(fit(copy.repoName, 16))
                    + dim(fit(Format.ago(now.timeIntervalSince(copy.cleanedAt)), 12)) + (copy.isInTrash ? moon(fit("in the Trash", 14)) : dim(fit("not in Trash", 14))) + what
            )
        }
        line("")
        line(dim("Bring one back by its name or ID with ") + bold("corral restore NAME") + dim(". Copies are in " + Format.path(folder.path)))
    }

    /// Idle worktrees in their tiers, ready first, each biggest first by what moving it to the
    /// Trash frees.
    func disk(_ report: DiskReport) {
        let items = report.worktrees
        guard !items.isEmpty else {
            line(dim("No idle worktrees. Corral looks in repos it has seen something run in, and in agents' worktree folders."))
            return
        }
        let now = Date()
        line(bold("Idle worktrees") + dim(" · \(items.count) with nothing running in them · removing them all would free ") + Format.bytes(report.freeable))
        // Names get the room they need and the reason gets the rest.
        let longest = items.map(\.worktree.label.count).max() ?? 0
        let nameWidth = min(max(24, width - 64), max(16, longest + 2))
        let cellWidth = max(42, width - nameWidth - 22)
        let tiers = Dictionary(grouping: items) { $0.tier(now: now) }
        for tier in Tier.allCases {
            guard let rows = tiers[tier] else { continue }
            let (title, about) = switch tier {
            case .ready: ("Ready", "nothing in them main doesn't have, and untouched for a day")
            case .review: ("Review", "work main doesn't have, edited in the last day, or Corral can't tell")
            case .keep: ("Keeping", "something holds these where they are")
            }
            line("")
            line(bold(title) + dim(" · \(rows.count) · \(Format.bytes(DiskReport.freeable(rows))) · \(about)"))
            for item in rows { diskLine(item, tier: tier, nameWidth: nameWidth, cellWidth: cellWidth, now: now) }
        }
        line("")
        let ready = tiers[.ready] ?? []
        if !ready.isEmpty {
            let freed = Format.bytes(DiskReport.freeable(ready))
            line("\(ready.count) \(ready.count == 1 ? "is" : "are") ready to go to the Trash and free \(freed)" + dim(": Clean Up in the Disk tab of Corral's panel."))
        } else if let review = tiers[.review] {
            line("None are ready yet. \(review.count) can go to the Trash once you've looked" + dim(": the Disk tab in Corral's panel."))
        }
        if items.contains(where: { $0.tier(now: now) != .keep && $0.saves > 0 }) {
            line(dim("Corral keeps a copy of changes that aren't committed before it moves a worktree."))
        }
        line(dim("Sizes are what moving to the Trash frees. Files shared with other copies, like pnpm's store, stay, so they don't count."))
    }

    /// One worktree: what it's called, why it's in its tier, and what moving it frees. Its repo
    /// and folder follow on a line of their own when the folder is called something else.
    func diskLine(_ item: IdleWorktree, tier: Tier, nameWidth: Int, cellWidth: Int, now: Date) {
        var context: [String] = []
        let work = item.git?.work ?? 0
        let uncommitted = work == 1 ? "1 uncommitted file" : "\(work) uncommitted files"
        // The remote's copy of main is still main to whoever reads this.
        func short(_ base: String) -> String { base.hasPrefix("origin/") ? String(base.dropFirst("origin/".count)) : base }
        let hold = item.holds.first { !$0.isSaveable }
        switch (tier, item.landing) {
        case (.keep, _):
            context.append(hold?.caption ?? (item.usage == nil ? "Not measured yet" : Hold.unchecked.caption))
        case (_, .empty?):
            context.append(work > 0 ? "\(uncommitted), nothing committed" : "nothing committed")
        case let (_, .landed(into: base)?):
            context.append("merged into \(short(base))")
            if work > 0 { context.append(uncommitted) }
        case let (_, .open(commits, base)?):
            context.append("\(commits == 1 ? "1 commit" : "\(commits) commits") not in \(short(base))")
            if work > 0 { context.append(uncommitted) }
        case (_, .noBase?):
            context.append("no main branch to compare with")
            if work > 0 { context.append(uncommitted) }
        case (_, nil):
            context.append("git couldn't compare it with main")
            if work > 0 { context.append(uncommitted) }
        }
        if tier == .review {
            if item.isStale { context.append("just changed") }
            // What's uncommitted says more, unless it was only just worked on.
            if let touched = item.lastTouched, work == 0 || now.timeIntervalSince(touched) < Tier.quiet {
                context.append("edited " + Format.ago(now.timeIntervalSince(touched)))
            }
        }
        let folder = folder(item.worktree)
        let place = [item.worktree.repoName, folder, item.worktree.manager].compactMap { $0 }
        if folder == nil { context += place }
        let cell = fit(context.joined(separator: " · "), cellWidth)
        let size = item.usage.map { Format.bytes($0.freeable) } ?? "—"
        // Not when pnpm's or bun's packages were left out of what it takes on disk.
        let shared = item.usage.map { $0.shared >= 100 << 20 && $0.sampled != true ? dim("  of " + Format.bytes($0.allocated)) : "" } ?? ""
        line(fit(item.worktree.label, nameWidth) + (tier == .keep ? moon(cell) : dim(cell)) + right(size, 9) + shared)
        if folder != nil { line(dim("  " + place.joined(separator: " · "))) }
    }

    /// The worktree's folder, when what it's called doesn't give it away: the last part of its
    /// path, or the last two when that's only the repo's name again.
    func folder(_ worktree: LinkedWorktree) -> String? {
        let parts = worktree.path.split(separator: "/")
        guard let last = parts.last else { return nil }
        let folder = last == worktree.repoName ? parts.suffix(2).joined(separator: "/") : String(last)
        return folder.hasPrefix(worktree.label) ? nil : folder
    }

    func recordLine(_ record: HibernationRecord) {
        let id = String(record.id.uuidString.prefix(6)).lowercased()
        let age = Format.ago(Date().timeIntervalSince(record.hibernatedAt))
        line(moon("☾ ") + dim(id + "  ") + fit(record.title, max(20, width - 56)) + dim(fit(record.host.name, 16)) + dim(fit(age, 12)) + right(Format.bytes(record.memory), 9))
    }
}
