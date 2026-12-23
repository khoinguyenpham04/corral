import CorralCore
import Foundation

/// What the Disk tab says, in one place and as plain functions of what's known. A row says only
/// what someone needs to decide about it, and its tooltip has the rest.
public enum DiskText {
    public static func count(_ number: Int, _ one: String, _ many: String) -> String {
        number == 1 ? "1 \(one)" : "\(number.formatted()) \(many)"
    }

    // MARK: The list

    public static func title(_ section: DiskList.SectionID, isChecking: Bool = false) -> String {
        switch section {
        case .tier(.finished): "Finished"
        case .tier(.unfinished): "Unfinished"
        case .tier(.blocked): "Can’t be moved"
        case .pending: isChecking ? "Checking" : "Not checked yet"
        case .recent: "Recently deleted"
        }
    }

    public static func help(_ section: DiskList.SectionID, isChecking: Bool = false) -> String {
        switch section {
        case .tier(.finished): "All their commits are in the main branch, and nobody has edited them for a day"
        case .tier(.unfinished): "They have commits or files that aren’t in the main branch, someone edited them in the last day, or an agent is asleep in them"
        case .tier(.blocked): "Something is running in them, or they have something Corral can’t save"
        case .pending: isChecking ? "" : "Corral waits while your Mac is in Low Power Mode"
        case .recent: "They stay in the Trash until you empty it. After that, Corral can make them again from git and the files it saved."
        }
    }

    /// Everything a row leaves out: where the worktree is, its branch, its commits, what else is
    /// in it, and why it stays if it does.
    static func tooltip(_ item: IdleWorktree, now: Date) -> String {
        let worktree = item.worktree
        var lines = [worktree.label, Format.path(worktree.path), worktree.branch.map { "Branch \($0)" } ?? "On no branch"]
        switch item.landing {
        case let .landed(into): lines.append("Its commits are in \(Landing.short(into))")
        case .empty: lines.append("Nothing was committed in it")
        case let .open(commits, base): lines.append(count(commits, "commit", "commits") + " not in \(Landing.short(base))")
        case .noBase: lines.append("Its repository has no main branch to compare it with")
        case nil: break
        }
        if let touched = item.lastTouched { lines.append("Edited " + Format.ago(now.timeIntervalSince(touched))) }
        if let usage = item.usage {
            // What Finder says it takes, when moving it frees less than that.
            if usage.sampled == true {
                lines.append("Its packages stay in pnpm’s or bun’s store, so they don’t count")
            } else if usage.shared >= 100 << 20 {
                lines.append("Finder shows \(Format.size(usage.allocated)), because it shares files with other folders")
            }
        }
        if item.saves > 0 {
            let files = item.git?.changedFiles ?? []
            let shown = files.prefix(8)
            var block = [count(item.saves, "uncommitted file", "uncommitted files") + (shown.isEmpty ? "" : ":")]
            block += shown.map { "    " + $0 }
            let more = max(item.saves, files.count) - shown.count
            if !shown.isEmpty, more > 0 { block.append("    and \(more.formatted()) more") }
            lines.append(block.joined(separator: "\n"))
        }
        for hold in item.holds where hold.keepsIt || hold == .hibernated { lines.append(hold.reason) }
        return lines.joined(separator: "\n")
    }

    static func tooltip(_ copy: SavedCopy, now: Date) -> String {
        var lines = [copy.label, Format.path(copy.path), copy.branch.map { "Branch \($0)" } ?? "On no branch"]
        lines.append("Deleted " + Format.ago(now.timeIntervalSince(copy.cleanedAt)))
        lines.append(copy.isInTrash ? "It’s in the Trash" : "It’s no longer in the Trash. Corral makes it again from git and the files it saved.")
        let files = files(copy.plan).filter(\.isSaved)
        if !files.isEmpty {
            lines.append(count(files.count, "saved file", "saved files") + ", \(Format.size(copy.plan.bytes)):")
            lines += files.prefix(8).map { "    " + $0.path }
            if files.count > 8 { lines.append("    and \((files.count - 8).formatted()) more") }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: The review

    /// What a reviewed worktree's files come to: the ones that aren't saved if there are any,
    /// else the ones that are. Nil when git has everything.
    static func files(of plan: SavePlan) -> (text: String, isUnsaved: Bool)? {
        if !plan.leftOut.isEmpty { return (count(plan.leftOut.count, "file", "files") + " not saved", true) }
        let saved = plan.files.count + plan.deleted.count
        return saved > 0 ? ("Saves " + count(saved, "file", "files"), false) : nil
    }

    /// What becomes of commits the main branch doesn't have: they stay in the repository.
    public static func commits(of item: IdleWorktree) -> String? {
        guard case let .open(commits, base) = item.landing else { return nil }
        let what = count(commits, "commit", "commits")
        return item.worktree.branch == nil ? "\(what) not in \(Landing.short(base))" : "\(what) \(commits == 1 ? "stays" : "stay") on its branch"
    }

    /// "2 files not saved", across everything that's going.
    public static func unsaved(_ review: CleanUpReview) -> String? {
        let files = review.going.compactMap(\.plan).reduce(0) { $0 + $1.leftOut.count }
        return files > 0 ? count(files, "file", "files") + " not saved" : nil
    }

    /// One file in a row's list: what isn't saved first, then what is.
    public struct FileLine: Sendable, Equatable {
        public var path: String
        public var size: String?
        public var isSaved: Bool
        public var isDeleted = false

        var name: String { (path as NSString).lastPathComponent }
        var folder: String { (path as NSString).deletingLastPathComponent }
    }

    static func files(_ plan: SavePlan) -> [FileLine] {
        plan.leftOut.map { FileLine(path: $0.path, size: Format.size($0.bytes), isSaved: false) }
            + [SavePlan.Kind.changed, .new].flatMap { kind in
                plan.files.filter { $0.kind == kind }.map { FileLine(path: $0.path, size: Format.size($0.bytes), isSaved: true) }
            }
            + plan.deleted.map { FileLine(path: $0, size: nil, isSaved: true, isDeleted: true) }
            + plan.files.filter { $0.kind == .ignored }.map { FileLine(path: $0.path, size: Format.size($0.bytes), isSaved: true) }
    }

    // MARK: Afterwards

    /// What came of doing something about a worktree that can't be moved.
    public static func result(_ outcome: WorktreeFix.Outcome, for worktree: LinkedWorktree) -> (message: String, detail: String?) {
        switch outcome {
        case let .branched(names):
            switch names.count {
            case 0: ("Every commit has a branch", nil)
            case 1: ("Created branch “\(names[0])”", nil)
            default: ("Created \(count(names.count, "branch", "branches"))", "Its commits weren’t in one line: " + names.joined(separator: ", "))
            }
        case .unlocked: ("Unlocked “\(worktree.label)”", nil)
        case .checked: ("Checking “\(worktree.label)”", nil)
        case let .failed(why): ("“\(worktree.label)” is as it was", why)
        }
    }

    /// What moving them did: how many went, and why the first one that stayed did. `asked` is
    /// more than went and stayed together when someone pressed Stop.
    public static func result(moved: Int, kept: [(label: String, reason: String)], asked: Int) -> (message: String, detail: String?) {
        let why = kept.first.map { "“\($0.label)” stayed. \($0.reason)" }
        if moved == 0 { return ("Nothing was moved", why) }
        let what = moved == asked ? count(moved, "worktree", "worktrees") : "\(moved.formatted()) of \(asked.formatted()) worktrees"
        return ("Moved \(what) to the Trash", why)
    }
}
