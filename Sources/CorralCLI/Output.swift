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
        case .leaked: paint(text, "38;2;255;105;103")
        default: dim(text)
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
        let total = snapshot.checkouts.isEmpty
            ? bold(Format.bytes(system.used)) + dim(" of \(Format.capacity(system.physical)) used")
            : bold(Format.bytes(snapshot.checkoutMemory)) + dim(" in worktrees")
        line(total + (system.pressure.label.map { moon("  " + $0) } ?? ""))
        line("")

        if snapshot.checkouts.isEmpty { line(dim("Nothing is running in a worktree.")) }
        let nameWidth = max(24, width - 46)
        for checkout in snapshot.checkouts {
            let idle = checkout.agents.filter { $0.agent?.isIdle(for: idleAfter, now: now) == true }.count
            let place = switch checkout.kind {
            case .main: checkout.branch
            case .worktree: checkout.repoName
            case .project: nil as String?
            }
            line(bold(fit(checkout.name, nameWidth)) + dim(fit(place ?? "", 30)) + right(Format.bytes(checkout.memory), 9) + (idle > 0 ? moon(" ☾\(idle)") : ""))
            for group in checkout.groups where group.memory >= 5 << 20 || group.agent != nil {
                groupLine(group, now: now, nameWidth: nameWidth)
            }
        }

        if !snapshot.shared.isEmpty {
            line("")
            line(bold(fit("Shared services", nameWidth)) + fit("", 30) + right(Format.bytes(snapshot.sharedMemory), 9))
            for group in snapshot.shared.prefix(8) { groupLine(group, now: now, nameWidth: nameWidth) }
        }

        line("")
        line(bold(fit("Other apps", nameWidth)) + fit("", 30) + right(Format.bytes(snapshot.elsewhereMemory), 9))
        for app in snapshot.elsewhere.prefix(6) {
            line("  " + fit(app.name, nameWidth - 2) + fit("", 30) + right(Format.bytes(app.memory), 9))
        }

        let idle = snapshot.agents.filter { $0.agent?.canHibernate == true && $0.agent?.isIdle(for: idleAfter, now: now) == true }
        guard !idle.isEmpty else { return }
        line("")
        let freed = Format.bytes(idle.reduce(0) { $0 + $1.memory })
        line(moon("☾ ") + "\(idle.count) idle agent\(idle.count == 1 ? " uses" : "s use") \(freed). Free it with " + bold("corral hibernate"))
    }

    func groupLine(_ group: ProcessGroup, now: Date, nameWidth: Int) {
        let kind = switch group.bucket {
        case .agents: "agent"
        case .stacks: "server"
        case .build: "build"
        case .shared: "shared"
        case .leaked: "leaked"
        case .other: "other"
        }
        let status: String
        if let agent = group.agent {
            status = switch agent.state {
            case .working: "working"
            case .waiting: "needs you"
            case .idle: Format.idle(agent.idleFor(now: now)).lowercased()
            }
        } else if group.isOrphaned {
            status = "started " + Format.ago(now.timeIntervalSince(group.startedAt))
        } else {
            status = ""
        }
        let cell = fit(status, 30)
        line("  " + tint(group.bucket, fit(kind, 8)) + fit(group.displayTitle, nameWidth - 10) + (group.agent?.state == .waiting ? moon(cell) : dim(cell)) + right(Format.bytes(group.memory), 9))
    }

    func agents(_ groups: [ProcessGroup], snapshot: Snapshot) {
        if groups.isEmpty { line(dim("No agents are running.")); return }
        for group in groups { agentLine(group, snapshot: snapshot) }
    }

    func agentLine(_ group: ProcessGroup, snapshot: Snapshot) {
        guard let agent = group.agent else { return }
        let now = Date()
        let place = snapshot.checkout(containing: group.id)?.name ?? "—"
        let state = agent.state == .working ? fit("working", 12)
            : agent.state == .waiting ? moon(fit("needs you", 12)) : fit(Format.idle(agent.idleFor(now: now)).lowercased(), 12)
        let id = dim(fit(String(group.rootPID), 7))
        line(id + fit(agent.displayTitle, max(20, width - 70)) + "  " + state + dim(fit(agent.host.name, 16)) + dim(fit(place, 22)) + right(Format.bytes(group.memory), 9))
    }

    /// "Oct 16      15:02  stopped     astro dev :4323     post-haste      2.3 GB  from the panel".
    /// `copies` are the names of the saved copies there still are.
    func activityLine(_ entry: ActivityEntry, copies: Set<String>) {
        let day = entry.date.formatted(.dateTime.month(.abbreviated).day())
        let time = entry.date.formatted(date: .omitted, time: .shortened)
        let verb: String
        switch entry.action {
        case .hibernated: verb = fit("hibernated", 16)
        case .stopped: verb = fit("stopped", 16)
        case .failed: verb = moon(fit("didn’t stop", 16))
        case .woke: verb = fit("woke", 16)
        case .forgot: verb = fit("removed", 16)
        case .trashed: verb = fit("moved to Trash", 16)
        case .restored: verb = fit("restored", 16)
        }
        let memory = switch entry.action {
        case .woke, .forgot, .restored: ""
        case .trashed: Format.size(entry.memory)
        case .hibernated, .stopped, .failed: Format.bytes(entry.memory)
        }
        line(dim(fit(day, 9) + right(time, 8) + "  ") + verb + fit(entry.title, max(20, width - 84)) + dim(fit(entry.checkout ?? "", 22)) + right(memory, 8) + "  " + dim(entry.source.label))
        // What's in its copy, and how to get it back while the copy is still there.
        guard let saved = entry.saved, copies.contains(saved.copy) else { return }
        let restore = "corral restore " + saved.copy.suffix(8)
        line(String(repeating: " ", count: 35) + dim((entry.savedSummary.map { $0 + ", " } ?? "") + "get it back with " + restore))
    }

    /// "Restored table-color to ~/dev/meadow/.claude/worktrees/table-color", and why it isn't on its branch.
    func restored(_ name: String, to path: String, branch: String?, reason: WorktreeTrash.OffBranch.Reason? = nil) {
        let note = reason.map { ". " + $0.note(branch: branch) } ?? ""
        line("Restored " + bold(name) + dim(" to " + Format.path(path) + note))
    }

    /// The worktrees there's still a copy of, newest first: what `corral restore` takes, its name
    /// and repo, when it went, what the copy has, and where the worktree is.
    func saved(_ copies: [SavedCopy], in folder: URL) {
        guard !copies.isEmpty else {
            line(dim("No deleted worktrees. Ones you move to the Trash in Corral show up here."))
            return
        }
        line(bold("Recently deleted"))
        let nameWidth = min(max(20, width - 84), max(12, (copies.map(\.label.count).max() ?? 0) + 2))
        let now = Date()
        for copy in copies {
            var what = copy.plan.summary.map { "saved " + $0 } ?? ""
            if !copy.plan.leftOut.isEmpty { what += (what.isEmpty ? "" : ", ") + "\(copy.plan.leftOut.count) not saved" }
            line(
                dim(fit(String(copy.folder.suffix(8)), 10)) + fit(copy.label, nameWidth) + dim(fit(copy.repoName, 16))
                    + dim(fit(Format.ago(now.timeIntervalSince(copy.cleanedAt)), 12)) + dim(fit(copy.isInTrash ? "in the Trash" : "", 14)) + what
            )
        }
        line("")
        line(dim("Bring one back with ") + bold("corral restore NAME") + dim(", or its ID. The saved files are in " + Format.path(folder.path)))
    }

    /// Idle worktrees by section, each biggest first by what moving it to the Trash frees.
    func disk(_ report: DiskReport) {
        let items = report.worktrees
        guard !items.isEmpty else {
            line(dim("No idle worktrees."))
            return
        }
        let now = Date()
        let movable = report.movable.count
        if movable > 0 { line(bold(Format.size(report.freeable)) + dim(" in \(movable == 1 ? "1 idle worktree" : "\(movable) idle worktrees")")) }
        // Names get the room they need and the reason gets the rest.
        let nameWidth = min(max(24, width - 64), max(16, (items.map(\.worktree.label.count).max() ?? 0) + 2))
        let repoWidth = min(22, (items.map(\.worktree.repoName.count).max() ?? 0) + 2)
        let reasonWidth = max(34, width - nameWidth - repoWidth - 9)
        let tiers = Dictionary(grouping: items) { $0.tier(now: now) }
        for tier in Tier.allCases {
            guard let rows = tiers[tier] else { continue }
            let title = switch tier {
            case .finished: "Finished"
            case .unfinished: "Unfinished"
            case .blocked: "Can’t be moved"
            }
            line("")
            line(bold(title))
            for item in rows {
                let worktree = item.worktree
                let reason = fit(item.reason(now: now) ?? (tier == .blocked ? "Not checked yet" : ""), reasonWidth)
                line(fit(worktree.label, nameWidth) + dim(fit(worktree.repoName, repoWidth)) + dim(reason) + right(item.usage.map { Format.size($0.freeable) } ?? "", 9))
                // Where a worktree is, when it's called something else than its folder.
                if worktree.title != nil { line(dim("  " + Format.path(worktree.path))) }
            }
        }
        guard let finished = tiers[.finished] else { return }
        line("")
        line("\(finished.count == 1 ? "1 is" : "\(finished.count) are") finished. Move \(finished.count == 1 ? "it" : "them") to the Trash on Corral’s Disk tab to free \(Format.size(DiskReport.freeable(finished))).")
    }

    func recordLine(_ record: HibernationRecord) {
        let id = String(record.id.uuidString.prefix(6)).lowercased()
        let age = Format.ago(Date().timeIntervalSince(record.hibernatedAt))
        line(moon("☾ ") + dim(id + "  ") + fit(record.title, max(20, width - 56)) + dim(fit(record.host.name, 16)) + dim(fit(age, 12)) + right(Format.bytes(record.memory), 9))
    }
}
