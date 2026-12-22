import CorralCore
import Foundation

/// What the Disk tab says, in one place and as plain functions of what's known. The first thing
/// a line says is the one that matters most if there's only room for one.
public enum DiskText {
    public static func count(_ number: Int, _ one: String, _ many: String) -> String {
        number == 1 ? "1 \(one)" : "\(number.formatted()) \(many)"
    }

    /// Like `Format.bytes`, down to the kilobyte: saved files are often tiny.
    public static func size(_ bytes: UInt64) -> String {
        bytes >= 1 << 20 ? Format.bytes(bytes) : "\(max(1, Int((Double(bytes) / 1024).rounded()))) KB"
    }

    /// What they free, or a dash while none of them has been measured.
    static func freeable(_ items: [IdleWorktree]) -> String {
        items.contains { $0.usage != nil } ? Format.bytes(DiskReport.freeable(items)) : "—"
    }

    // MARK: Sections

    public static func title(_ section: DiskList.SectionID) -> String {
        switch section {
        case .tier(.ready): "Ready to clean up"
        case .tier(.review): "Review"
        case .tier(.keep): "Keeping"
        case .pending: "Not measured yet"
        case .recent: "Recently cleaned up"
        }
    }

    public static func help(_ section: DiskList.SectionID, canAct: Bool) -> String {
        switch section {
        case .tier(.ready):
            "Finished: their work is in the main branch, nothing in them is uncommitted and nobody has touched them for a day."
                + (canAct ? " They start checked. Uncheck any you want to keep." : "")
        case .tier(.review):
            "Maybe not finished: they have commits the main branch doesn't, uncommitted files, or edits from the last day."
                + (canAct ? " Check the ones you're done with, and Corral saves what's in them first." : "")
        case .tier(.keep):
            "Corral leaves these where they are. Something is running in them, git is busy in them, or they hold something Corral can't save."
        case .pending:
            "Each one joins a section once Corral knows its size and what's in it. Corral waits while your Mac is in Low Power Mode."
        case .recent:
            "Worktrees Corral moved to the Trash, with a copy of their files that git doesn't have. The size is what the copies take."
        }
    }

    // MARK: A row

    /// Where its work stands, the truth first: "40 uncommitted files, nothing committed",
    /// "3 commits not in main", "merged into main". Nothing is called merged while some of its
    /// work isn't.
    public static func work(_ item: IdleWorktree) -> [String] {
        if item.isStale { return ["may have changed, not checked yet"] }
        let changes = uncommitted(item)
        let files = changes > 0 ? count(changes, "uncommitted file", "uncommitted files") : nil
        switch item.landing {
        case .empty:
            return [files.map { $0 + ", nothing committed" } ?? "nothing was committed in it"]
        case let .landed(into):
            return files.map { [$0, "the rest is in \(into)"] } ?? ["merged into \(into)"]
        case let .open(commits, base):
            return [count(commits, "commit", "commits") + " not in \(base)", files].compactMap { $0 }
        case .noBase:
            return [files, "no main branch to compare with"].compactMap { $0 }
        case nil:
            return [files, "not compared with the main branch yet"].compactMap { $0 }
        }
    }

    /// Its uncommitted files, or 0 when all of them are ones tools leave behind.
    static func uncommitted(_ item: IdleWorktree) -> Int { item.git?.work == 0 ? 0 : item.saves }

    static func edited(_ item: IdleWorktree, now: Date) -> String? {
        item.lastTouched.map { "edited " + Format.ago(now.timeIntervalSince($0)) }
    }

    /// A row's line in the list, in the order its parts drop out when there's no room.
    static func status(_ item: IdleWorktree, in section: DiskList.SectionID, repo: String?, measuring: Bool, now: Date) -> [String] {
        switch section {
        case .pending:
            return [repo, item.usage == nil ? (measuring ? "measuring…" : "waiting to be measured") : "checking with git…"].compactMap { $0 }
        case .tier(.keep):
            let hold = item.holds.first { !$0.isSaveable }?.caption
            return [hold, repo, edited(item, now: now)].compactMap { $0 }
        default:
            let work = work(item)
            return [work[0]] + [repo].compactMap { $0 } + work.dropFirst() + (item.isStale ? [] : [edited(item, now: now)].compactMap { $0 })
        }
    }

    /// Everything the row leaves out: where it is, its branch and the tool that made it, where
    /// its work stands, what it frees, its uncommitted files, and why it stays if it does.
    static func tooltip(_ item: IdleWorktree, canAct: Bool, now: Date) -> String {
        let worktree = item.worktree
        var lines = [worktree.label, Format.path(worktree.path)]
        var about = [worktree.repoName, worktree.branch.map { "branch \($0)" } ?? "on no branch"]
        if let manager = worktree.manager { about.append("made by \(manager)") }
        if worktree.title != nil { about.append("folder \(worktree.name)") }
        lines.append(about.joined(separator: " · "))
        if item.isStale {
            lines.append("Something in it may have changed since Corral last looked. It isn't Ready until Corral has looked again.")
        }
        switch item.landing {
        case let .landed(into):
            lines.append("Every commit made in it is in \(into): merged, rebased or squashed in.")
        case let .empty(base):
            lines.append("Nothing was ever committed in it. It's still on a commit \(base) has.")
        case .noBase:
            lines.append("Corral can't find a main branch in its repository to compare it with.")
        case let .open(commits, base):
            lines.append("It has \(count(commits, "commit", "commits")) that \(base) doesn't.")
        case nil:
            if item.canTrash { lines.append("Corral hasn't compared it with the main branch yet.") }
        }
        if let usage = item.usage {
            var line = "Moving it to the Trash frees \(Format.bytes(usage.freeable)) once you empty the Trash."
            if usage.sampled == true {
                line += " Its packages are shared with pnpm's or bun's store, so they stay."
            } else if usage.shared >= 100 << 20 {
                line += " The rest of its \(Format.bytes(usage.allocated)) is shared with other copies, like pnpm's store, so it stays."
            }
            lines.append(line)
        }
        if let edited = edited(item, now: now) { lines.append("Last " + edited + ".") }
        if item.saves > 0 {
            let files = item.git?.changedFiles ?? []
            let shown = files.prefix(8)
            var block = [count(item.saves, "uncommitted file", "uncommitted files") + (shown.isEmpty ? "." : ":")]
            block += shown.map { "  " + $0 }
            let more = max(item.saves, files.count) - shown.count
            if !shown.isEmpty, more > 0 { block.append("  and \(more) more") }
            if canAct, item.canTrash { block.append("Corral saves a copy before moving it.") }
            lines.append(block.joined(separator: "\n"))
        }
        for hold in item.holds where !hold.isSaveable { lines.append(hold.caption + ": " + hold.reason) }
        return lines.joined(separator: "\n")
    }

    // MARK: The review

    /// "4 worktrees in 2 repositories · frees 3.4 GB".
    public static func summary(_ review: CleanUpReview) -> String {
        let rows = review.wanted
        guard !rows.isEmpty else {
            let staying = review.staying.count
            return staying < review.rows.count ? "Nothing checked" : staying == 1 ? "It stays where it is" : "\(staying.formatted()) worktrees stay where they are"
        }
        let repositories = Set(rows.map(\.item.worktree.repoPath)).count
        let what = count(rows.count, "worktree", "worktrees")
        let place = repositories > 1 ? " in \(count(repositories, "repository", "repositories"))" : " in \(rows[0].item.worktree.repoName)"
        return what + place + " · frees " + Format.bytes(review.bytes)
    }

    /// What's kept a copy of: "Saves 12 changed files and 48 local files like .dev.vars, 21 MB".
    public static func saves(_ review: CleanUpReview) -> String {
        guard !review.isChecking else {
            return "Checking what each one holds: \(review.checked) of \(review.rows.count)…"
        }
        let going = review.going
        guard !going.isEmpty else {
            return review.staying.count < review.rows.count ? "Check a worktree to move it." : review.rows.count == 1 ? "Its row says why." : "Each row says why."
        }
        let plans = going.compactMap(\.plan)
        let changes = plans.reduce(0) { $0 + $1.changes }
        let local = plans.reduce(0) { $0 + $1.ignored }
        let bytes = plans.reduce(0) { $0 + $1.bytes }
        var parts: [String] = []
        if changes > 0 { parts.append(count(changes, "changed file", "changed files")) }
        if local > 0 {
            parts.append(count(local, "local file", "local files") + (example(plans).map { " like \($0)" } ?? ""))
        }
        guard !parts.isEmpty else {
            return "Nothing to save: \(going.count == 1 ? "its" : "all their") work is in git."
        }
        return "Saves " + parts.joined(separator: " and ") + ", " + size(bytes) + "."
    }

    /// The local file people will recognise: settings like .env first, then whatever comes first.
    private static func example(_ plans: [SavePlan]) -> String? {
        let names = plans.lazy.flatMap(\.files).filter { $0.kind == .ignored }.map { ($0.path as NSString).lastPathComponent }
        return names.first { $0.hasPrefix(".env") || $0.hasPrefix(".dev") } ?? names.first { $0.hasPrefix(".") } ?? names.first
    }

    /// "2 large ignored files go to the Trash and aren't saved.", or nil when everything is.
    public static func leftOut(_ review: CleanUpReview) -> String? {
        let files = review.going.compactMap(\.plan).reduce(0) { $0 + $1.leftOut.count }
        guard files > 0 else { return nil }
        return files == 1
            ? "1 large ignored file goes to the Trash and isn't saved."
            : "\(files.formatted()) large ignored files go to the Trash and aren't saved."
    }

    /// What a clean-up leaves alone, in one line. One on no branch has none to promise.
    public static func stays(_ review: CleanUpReview) -> String? {
        let rows = review.wanted
        guard !rows.isEmpty else { return nil }
        let onBranch = rows.contains { $0.item.worktree.branch != nil }
        return rows.count == 1
            ? (onBranch ? "Its branch stays. " : "") + "The Trash keeps the folder until you empty it."
            : (onBranch ? "Branches stay. " : "") + "The Trash keeps the folders until you empty it."
    }

    /// "2 stay where they are.", or nil when everything can go.
    public static func staying(_ review: CleanUpReview) -> String? {
        let count = review.staying.count
        guard count > 0, count < review.rows.count else { return nil }
        return count == 1 ? "1 stays where it is, and its row says why." : "\(count) stay where they are, and their rows say why."
    }

    /// Where a reviewed worktree's work stands, without the files, which `keeps` counts.
    static func landing(_ item: IdleWorktree) -> String {
        switch item.landing {
        case .empty: "nothing committed"
        case let .landed(into): uncommitted(item) > 0 ? "commits are in \(into)" : "merged into \(into)"
        case let .open(commits, base): count(commits, "commit", "commits") + " not in \(base)"
        case .noBase: "no main branch"
        case nil: "not compared yet"
        }
    }

    /// "saves 3 files, 12 KB".
    static func keeps(_ plan: SavePlan, sized: Bool = true) -> String {
        let files = plan.files.count + plan.deleted.count
        guard files > 0 else { return "nothing to save" }
        return "saves " + count(files, "file", "files") + (sized ? ", " + size(plan.bytes) : "")
    }

    /// One file in a row's list: what isn't saved first, then what is.
    public struct FileLine: Sendable, Equatable {
        public var path: String
        public var note: String
        public var size: String?
        public var isSaved: Bool

        var name: String { (path as NSString).lastPathComponent }
        var folder: String { (path as NSString).deletingLastPathComponent }
    }

    static func files(_ plan: SavePlan) -> [FileLine] {
        plan.leftOut.map { FileLine(path: $0.path, note: "not saved", size: size($0.bytes), isSaved: false) }
            + [SavePlan.Kind.changed, .new].flatMap { kind in
                plan.files.filter { $0.kind == kind }.map { FileLine(path: $0.path, note: kind == .new ? "new" : "changed", size: size($0.bytes), isSaved: true) }
            }
            + plan.deleted.map { FileLine(path: $0, note: "deleted", size: nil, isSaved: true) }
            + plan.files.filter { $0.kind == .ignored }.map { FileLine(path: $0.path, note: "local", size: size($0.bytes), isSaved: true) }
    }

    // MARK: Afterwards

    /// What a clean-up did. `moved` and `kept` pair a worktree's name with how many files were
    /// saved from it, or why it stayed. `asked` is more than the two together when someone pressed Stop.
    public static func result(
        moved: [(label: String, files: Int, branch: String?)], kept: [(label: String, reason: String)], asked: Int
    ) -> (message: String, detail: String?) {
        func trimmed(_ reason: String) -> String { reason.hasSuffix(".") ? String(reason.dropLast()) : reason }
        guard !moved.isEmpty else {
            guard let first = kept.first else { return ("Nothing moved", nil) }
            return (kept.count == 1 ? "Kept it where it is" : "Kept all \(kept.count) where they are", "\(first.label): \(trimmed(first.reason))")
        }
        if let first = kept.first { return ("Moved \(moved.count), kept \(kept.count)", "\(first.label): \(trimmed(first.reason))") }
        if moved.count < asked { return ("Moved \(moved.count) of \(asked), then stopped", "The rest are where they were") }
        let files = moved.reduce(0) { $0 + $1.files }
        let branches = moved.contains { $0.branch != nil } ? "branches stay" : nil
        let saved = files > 0 ? "saved \(count(files, "file", "files"))" : nil
        // A title can be longer than the line, so it goes in the second one, where it can be cut.
        if moved.count == 1 { return ("Moved to the Trash", [moved[0].label, saved].compactMap { $0 }.joined(separator: " · ")) }
        let detail = [saved, branches].compactMap { $0 }.joined(separator: " · ")
        return ("Moved \(moved.count) worktrees to the Trash", detail.isEmpty ? nil : detail.prefix(1).uppercased() + detail.dropFirst())
    }

    /// "meadow · 2 h ago · 12 files saved, 21 MB".
    static func status(_ copy: SavedCopy, now: Date) -> [String] {
        let files = copy.plan.files.count + copy.plan.deleted.count
        return [
            copy.repoName, Format.ago(now.timeIntervalSince(copy.cleanedAt)),
            files == 0 ? "nothing to save" : "\(count(files, "file", "files")) saved, \(size(copy.plan.bytes))",
        ]
    }

    static func tooltip(_ copy: SavedCopy, now: Date) -> String {
        var lines = [copy.label, "Was at \(Format.path(copy.path))"]
        lines.append([copy.repoName, copy.branch.map { "branch \($0)" } ?? "on no branch"].joined(separator: " · "))
        lines.append("Cleaned up \(Format.ago(now.timeIntervalSince(copy.cleanedAt))).")
        lines.append(copy.isInTrash
            ? "It's in the Trash. Put back moves it to where it was, with everything in it."
            : "It's no longer in the Trash. Restore makes it again from git and puts its saved files back.")
        let files = files(copy.plan).filter(\.isSaved)
        if !files.isEmpty {
            lines.append(count(files.count, "file", "files") + " saved:")
            lines += files.prefix(8).map { "  " + $0.path }
            if files.count > 8 { lines.append("  and \(files.count - 8) more") }
        }
        return lines.joined(separator: "\n")
    }
}
