import CorralCore
import SwiftUI

/// One of the Disk tab's sections: the idle worktrees in a tier, grouped by repository.
struct DiskSection: Identifiable {
    struct Repository: Identifiable {
        let id: String
        let name: String
        let items: [IdleWorktree]
        var freeable: UInt64 { DiskReport.freeable(items) }
    }

    let tier: Tier
    /// Biggest repository first, and the biggest worktree first inside each.
    let repositories: [Repository]

    var id: Tier { tier }
    /// Every row in the order it shows.
    var items: [IdleWorktree] { repositories.flatMap(\.items) }
    var freeable: UInt64 { repositories.reduce(0) { $0 + $1.freeable } }
    /// What it frees, or a dash while none of it has been measured.
    var size: String { Self.size(items) }

    static func size(_ items: [IdleWorktree]) -> String {
        items.contains { $0.usage != nil } ? Format.bytes(DiskReport.freeable(items)) : "—"
    }

    /// The legend's word for it.
    static func label(_ tier: Tier) -> String {
        switch tier {
        case .ready: "Ready"
        case .review: "Review"
        case .keep: "Keeping"
        }
    }

    /// Its header's.
    static func title(_ tier: Tier) -> String {
        switch tier {
        case .ready: "Ready to clean up"
        case .review: "Review"
        case .keep: "Keeping"
        }
    }

    static func help(_ tier: Tier) -> String {
        switch tier {
        case .ready:
            "Their work is in the default branch and nobody has edited them for a day. Clean Up moves the checked ones to the Trash, saving any uncommitted changes to git first."
        case .review:
            "Corral can move these, but take a look first: their branch has commits the default branch doesn't, they were edited in the last day, or Corral hasn't checked their branch yet."
        case .keep:
            "Corral leaves these where they are: they hold commits on no branch, something is running in them, or git is busy in them."
        }
    }

    /// Not measured or not checked with git yet, and nothing else holds it: it has no tier of
    /// its own until then, rather than counting as kept.
    static func isPending(_ item: IdleWorktree) -> Bool {
        !item.canTrash && item.holds.allSatisfy(\.isSaveable)
    }

    /// The report's worktrees by tier, leaving out tiers with none and those still pending.
    static func sections(_ report: DiskReport, now: Date) -> [DiskSection] {
        let byTier = Dictionary(grouping: report.worktrees.filter { !isPending($0) }) { $0.tier(now: now) }
        return Tier.allCases.compactMap { tier in
            guard let items = byTier[tier], !items.isEmpty else { return nil }
            // The report is biggest first already, and grouping keeps that order.
            let byRepo = Dictionary(grouping: items) { $0.worktree.repoPath }
            let repositories = byRepo.map { path, items in Repository(id: path, name: items[0].worktree.repoName, items: items) }
                .sorted { $0.freeable != $1.freeable ? $0.freeable > $1.freeable : $0.name < $1.name }
            return DiskSection(tier: tier, repositories: repositories)
        }
    }
}

/// The Disk tab: linked worktrees with nothing running in them, in three sections. Ready ones
/// are done with, and Clean Up moves those that are checked; Review ones can go one at a
/// time; Keeping ones stay, and say why.
struct DiskPage: View {
    let model: PanelModel

    /// How many rows a section shows before "N more".
    static let preview = 4

    var body: some View {
        VStack(spacing: 0) {
            Banners(model: model)
            if let report = model.disk, !report.worktrees.isEmpty {
                let pending = report.worktrees.filter(DiskSection.isPending).count
                VStack(spacing: 6) {
                    ForEach(DiskSection.sections(report, now: model.now)) { section in
                        DiskSectionView(section: section, model: model, measuring: report.progress != nil)
                    }
                    if pending > 0 { PendingLine(count: pending, measuring: report.progress != nil) }
                }
                .padding(8)
            } else {
                DiskEmpty(looking: model.disk == nil)
            }
        }
    }
}

struct DiskSectionView: View {
    let section: DiskSection
    let model: PanelModel
    let measuring: Bool

    var body: some View {
        let tier = section.tier
        let open = !model.foldedTiers.contains(tier)
        let all = section.items
        let showsAll = model.showsAllIn.contains(tier)
        let rest = Array(all.dropFirst(DiskPage.preview))
        let shown = Set((showsAll ? all : Array(all.prefix(DiskPage.preview))).map(\.id))
        let grouped = section.repositories.count > 1
        VStack(spacing: 0) {
            DiskSectionHeader(section: section, open: open) {
                withAnimation(Motion.layout) {
                    if open { model.foldedTiers.insert(tier) } else { model.foldedTiers.remove(tier) }
                }
            }
            Fold(open: open) {
                ForEach(section.repositories) { repository in
                    let rows = repository.items.filter { shown.contains($0.id) }
                    if !rows.isEmpty {
                        if grouped { RepositoryHeader(repository: repository) }
                        ForEach(rows) { item in
                            DiskRow(item: item, tier: tier, model: model, measuring: measuring).id(item.id)
                        }
                    }
                }
                if !rest.isEmpty {
                    MoreLink(title: "\(rest.count) more · \(Format.bytes(DiskReport.freeable(rest)))", open: showsAll, leading: 10 + DiskRow.textInset) {
                        if showsAll { model.showsAllIn.remove(tier) } else { model.showsAllIn.insert(tier) }
                    }
                }
            }
        }
    }
}

/// Worktrees Corral hasn't measured or asked git about yet, which find their section once it has.
struct PendingLine: View {
    @Environment(\.palette) private var palette
    let count: Int
    let measuring: Bool

    var body: some View {
        let what = count == 1 ? "1 more worktree" : "\(count) more worktrees"
        Text(measuring ? "Measuring \(what)…" : "\(what) not measured yet")
            .font(Typeface.status)
            .foregroundStyle(palette.text3)
            .padding(.vertical, 5)
            .padding(.leading, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(measuring
                ? "Each one lands in a section once Corral knows its size and what git says about it."
                : "Corral measures them when your Mac isn't in Low Power Mode.")
    }
}

/// "READY TO CLEAN UP  24", what the section frees, and a chevron; click to fold it.
struct DiskSectionHeader: View {
    @Environment(\.palette) private var palette
    @Environment(\.opening) private var opening
    let section: DiskSection
    let open: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        let count = section.items.count
        HStack(spacing: 8) {
            Text(DiskSection.title(section.tier)).smallCaps(palette.text3)
            Text(verbatim: "\(count)").smallCaps(palette.text2)
            Spacer(minLength: 0)
            Text(section.size)
                .font(Typeface.smallNumber)
                .foregroundStyle(palette.text2)
                .contentTransition(.numericText(value: Double(section.freeable)))
            Image(systemName: "chevron.right")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(palette.text3)
                .rotationEffect(.degrees(open ? 90 : 0))
                .frame(width: 12, alignment: .trailing)
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? palette.hover : .clear))
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .onChange(of: opening) { hovering = false }
        .onTapGesture(perform: toggle)
        .help(DiskSection.help(section.tier))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(DiskSection.title(section.tier)), \(count == 1 ? "1 worktree" : "\(count) worktrees"), \(section.size)")
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .accessibilityAction(.default, toggle)
    }
}

/// A repository's name and what its worktrees in the section free, over its rows.
struct RepositoryHeader: View {
    @Environment(\.palette) private var palette
    let repository: DiskSection.Repository

    var body: some View {
        HStack(spacing: 8) {
            Text(repository.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.text2)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(DiskSection.size(repository.items))
                .font(Typeface.smallNumber)
                .foregroundStyle(palette.text3)
        }
        .padding(.leading, 10 + DiskRow.textInset)
        // Under the rows' sizes, which sit inside the same 10 pt.
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 1)
        .help(Format.path(repository.id))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One idle worktree: a checkbox if it's ready to clean up, otherwise a rail in ink hatch (to
/// review) or mango hatch (kept); its title, why it's in its section, and what it frees.
struct DiskRow: View {
    @Environment(\.palette) private var palette
    @Environment(Focus.self) private var focus
    @Environment(\.opening) private var opening
    let item: IdleWorktree
    let tier: Tier
    let model: PanelModel
    /// Measuring is under way, so one without a size yet is next; otherwise it's waiting (Low Power Mode).
    var measuring = true
    @State private var hovering = false

    /// Where the title starts: past the checkbox, or the rail centred in the same column.
    static let textInset: CGFloat = 22
    static let leadWidth: CGFloat = 14

    private var armID: String { "trash:" + item.id }
    private var title: String { item.worktree.title ?? item.worktree.name }

    var body: some View {
        let moving = model.trashing.contains(item.id)
        let canTrash = model.canAct && item.canTrash && !moving
        let checkable = tier == .ready && model.canAct && !moving
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typeface.title)
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .truncationMode(item.worktree.title == nil ? .middle : .tail)
                status(moving: moving).font(Typeface.status).lineLimit(1)
            }
            .padding(.leading, Self.textInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .leading) {
                if !checkable { rail.frame(width: 3).padding(.leading, (Self.leadWidth - 3) / 2) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(item.usage.map { Format.bytes($0.freeable) } ?? "")
            .accessibilityActions {
                if canTrash { Button("Move to Trash…") { model.actions.confirmTrash([item]) } }
            }
            HStack(spacing: 9) {
                if canTrash, tier == .review, hovering || model.armed == armID {
                    TwoClickCapsule(
                        id: armID, model: model, title: "Trash", armedTitle: "Trash?", small: true,
                        help: item.saves > 0
                            ? "Move it to the Trash, saving its \(changes(item.saves)) to git first. Its branch stays."
                            : "Move it to the Trash. Its branch stays.",
                        armedHelp: "Click again to move it to the Trash. Its branch stays; files git ignores, like .env, go with it."
                    ) {
                        model.actions.trash([item])
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)))
                }
                Text(item.usage.map { Format.bytes($0.freeable) } ?? "—")
                    .font(Typeface.number)
                    .foregroundStyle(checkable && !model.isChecked(item) ? palette.text3 : palette.text)
                    .contentTransition(.numericText(value: Double(item.usage?.freeable ?? 0)))
                    .frame(minWidth: 50, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .animation(Motion.swap, value: model.armed == armID)
            .animation(Motion.swap, value: moving)
        }
        .overlay(alignment: .leading) {
            if checkable {
                Toggle(isOn: Binding(get: { model.isChecked(item) }, set: { model.setChecked(item, $0) })) {
                    Text("Clean up \(title)")
                }
                .toggleStyle(CheckboxStyle())
                .help(model.isChecked(item) ? "Clean Up moves it. Uncheck to keep it." : "Clean Up leaves it. Check to move it too.")
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? palette.hover : .clear))
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(Motion.hover) {
                hovering = inside
                if !inside, model.armed == armID { model.disarm() }
            }
            focus.hover("disk:" + item.id, inside)
        }
        .onChange(of: opening) { hovering = false }
        // The whole row toggles its checkbox, a bigger target than the box.
        .onTapGesture { if checkable { model.setChecked(item, !model.isChecked(item)) } }
        .help(tooltip)
        .contextMenu {
            Button("Reveal in Finder") { model.actions.reveal(item.worktree.path) }
            Button("Open in Terminal") { model.actions.openTerminal(item.worktree.path) }
            Button("Copy Path") { model.actions.copy(item.worktree.path) }
            if canTrash {
                Divider()
                Button("Move to Trash…") { model.actions.confirmTrash([item]) }
            }
        }
    }

    @ViewBuilder private var rail: some View {
        let shape = RoundedRectangle(cornerRadius: 1.5, style: .continuous)
        switch tier {
        case .ready: shape.fill(palette.text3)
        case .review: Hatch(color: palette.text2).clipShape(shape)
        case .keep:
            if item.holds.contains(where: { !$0.isSaveable }) {
                Hatch(color: palette.mango).clipShape(shape)
            } else {
                shape.fill(palette.quiet)
            }
        }
    }

    @ViewBuilder private func status(moving: Bool) -> some View {
        if moving {
            Text("Moving…").foregroundStyle(palette.ember)
        } else if tier == .keep {
            if let hold = item.holds.first(where: { !$0.isSaveable }) {
                Text(hold.caption).foregroundStyle(palette.mangoText)
            } else if item.usage == nil {
                Text(measuring ? "Measuring…" : "Not measured yet").foregroundStyle(palette.text3)
            } else {
                Text("Checking with git…").foregroundStyle(palette.text3)
            }
        } else {
            // The reason always shows; what it saves, then when it was edited, drop out first.
            let parts = statusParts
            ViewThatFits(in: .horizontal) {
                ForEach(Array((1...parts.count).reversed()), id: \.self) { count in
                    Text(parts.prefix(count).joined(separator: " · ")).fixedSize()
                }
                Text(parts[0])
            }
            .foregroundStyle(palette.text2)
        }
    }

    /// Why it's in its section first: "merged into main", "3 commits not in main", "edited 2 h ago".
    private var statusParts: [String] {
        let edited = item.usage?.lastEdited.map { "edited " + Format.ago(model.now.timeIntervalSince($0)) }
        let saves = item.saves > 0 ? "saves \(changes(item.saves))" : nil
        let reason: String? = switch item.landing {
        case let .landed(into): tier == .ready ? "merged into \(into)" : nil
        case .empty: "nothing committed here"
        case .noBase: "no main branch to compare with"
        case let .open(commits, base): "\(commits == 1 ? "1 commit" : "\(commits) commits") not in \(base)"
        case nil: "branch not checked yet"
        }
        // Landed but edited in the last day: that's the reason.
        return [reason ?? edited ?? "edited recently", saves, reason == nil ? nil : edited].compactMap { $0 }
    }

    private func changes(_ count: Int) -> String { count == 1 ? "1 change" : "\(count) changes" }

    /// Everything the row leaves out: where it is, its branch and the tool that made it, where
    /// its work stands, what it frees, what Clean Up saves first, and why it stays if it does.
    private var tooltip: String {
        let worktree = item.worktree
        var lines = [Format.path(worktree.path)]
        var about = [worktree.repoName, worktree.branch.map { "branch \($0)" } ?? "detached HEAD"]
        if let manager = worktree.manager { about.append("made by \(manager)") }
        if worktree.title != nil { about.append("folder \(worktree.name)") }
        lines.append(about.joined(separator: " · "))
        switch item.landing {
        case let .landed(into):
            lines.append("The commits made in it are all in \(into): merged, rebased or squashed in.")
        case let .empty(base):
            lines.append("Nothing was ever committed in it: it's still on a commit \(base) has.")
        case .noBase:
            lines.append("Its repository has no main branch Corral can find to compare it with.")
        case let .open(commits, base):
            lines.append("Its branch has \(commits == 1 ? "1 commit" : "\(commits) commits") that \(base) doesn't.")
        case nil:
            if item.canTrash { lines.append("Corral hasn't compared its branch with the default branch yet.") }
        }
        if let usage = item.usage {
            var line = "Moving it to the Trash frees \(Format.bytes(usage.freeable)) once you empty the Trash."
            if usage.sampled == true {
                line += " Its packages are shared with pnpm's or bun's store, so they stay."
            } else if usage.shared >= 100 << 20 {
                line += " The rest of its \(Format.bytes(usage.allocated)) on disk is shared with other copies, like pnpm's store, so it stays."
            }
            lines.append(line)
            if let edited = usage.lastEdited { lines.append("Last edited \(Format.ago(model.now.timeIntervalSince(edited))).") }
        }
        if item.saves > 0, item.canTrash {
            let files = item.git?.changedFiles ?? []
            let shown = files.prefix(8)
            var block = ["\(item.saves == 1 ? "1 uncommitted change" : "\(item.saves) uncommitted changes")\(shown.isEmpty ? "." : ":")"]
            block += shown.map { "  " + $0 }
            let more = max(item.saves, files.count) - shown.count
            if !shown.isEmpty, more > 0 { block.append("  and \(more) more") }
            block.append("Corral saves these to git before moving it; git stash apply brings them back.")
            lines.append(block.joined(separator: "\n"))
        }
        for hold in item.holds where !hold.isSaveable { lines.append(hold.caption + ": " + hold.reason) }
        return lines.joined(separator: "\n")
    }
}

/// A Ready row's checkbox: ember and ticked while Clean Up takes it, an empty box when it doesn't.
struct CheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        CheckboxBody(configuration: configuration)
    }
}

private struct CheckboxBody: View {
    @Environment(\.palette) private var palette
    let configuration: ToggleStyleConfiguration
    @State private var hovering = false

    var body: some View {
        let on = configuration.isOn
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Button {
            withAnimation(Motion.swap) { configuration.isOn.toggle() }
        } label: {
            ZStack {
                shape.fill(on ? palette.ember : (hovering ? palette.hover : .clear))
                shape.strokeBorder(on ? Color.white.opacity(0.18) : (hovering ? palette.text2 : palette.text3), lineWidth: on ? 0.5 : 1.2)
                if on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(palette.onEmber)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .frame(width: DiskRow.leadWidth, height: DiskRow.leadWidth)
            // A little room around the box, so a near miss still lands.
            .padding(4)
            .contentShape(Rectangle())
            .padding(-4)
        }
        .buttonStyle(Pressable())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

struct DiskEmpty: View {
    @Environment(\.palette) private var palette
    let looking: Bool

    var body: some View {
        VStack(spacing: 9) {
            Sparkle().stroke(palette.ember, lineWidth: 1).frame(width: 20, height: 20)
            Text(looking ? "Looking for idle worktrees…" : "No idle worktrees").font(Typeface.title).foregroundStyle(palette.text)
            if !looking {
                Text("Linked worktrees with nothing running in them show up here, with what moving each to the Trash frees.")
                    .font(Typeface.caption)
                    .foregroundStyle(palette.text3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 260)
            }
        }
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
    }
}
