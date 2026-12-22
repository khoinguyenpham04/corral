import CorralCore
import SwiftUI

/// The page between "Review" and the Trash: what would go, what's saved from each and what
/// isn't, with every worktree on it. It turns into the clean-up's progress once it's agreed to.
struct ReviewPage: View {
    @Environment(\.palette) private var palette
    let review: CleanUpReview
    let model: PanelModel

    var body: some View {
        let entries = review.entries
        VStack(alignment: .leading, spacing: 0) {
            ReviewSummary(review: review, cleaning: model.cleaning, stopping: model.stopsCleaning)
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 6)
            Windowed(entries: entries, offsets: entries.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.height) }, model: model) { entry in
                switch entry {
                case let .repository(_, name): RepositoryLine(name: name).padding(.top, 6)
                case let .row(row, open): ReviewRow(row: row, open: open, moving: review.moving == row.id, model: model)
                case let .file(_, file): FileRow(file: file)
                case let .more(_, count): FileMore(count: count)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
    }
}

/// What's about to happen, in as few lines as it takes.
struct ReviewSummary: View {
    @Environment(\.palette) private var palette
    let review: CleanUpReview
    let cleaning: DiskReport.Progress?
    let stopping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let cleaning {
                Text("Cleaning up \(DiskText.count(cleaning.total, "worktree", "worktrees"))")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                line("Files are saved first, then each folder moves to the Trash.", palette.text2)
            } else {
                Text(DiskText.summary(review))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .contentTransition(.numericText())
                line(DiskText.saves(review), palette.text2)
                if let leftOut = DiskText.leftOut(review) { line(leftOut, palette.mangoText) }
                if let staying = DiskText.staying(review) { line(staying, palette.mangoText) }
                line(DiskText.stays(review), palette.text3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func line(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(Typeface.status)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One worktree under review: a checkbox, where its work stands and what's saved from it, and
/// a chevron that lists the files. One that stays says why in the same place.
struct ReviewRow: View {
    @Environment(\.palette) private var palette
    @Environment(\.opening) private var opening
    let row: CleanUpReview.Row
    let open: Bool
    let moving: Bool
    let model: PanelModel
    @State private var hovering = false

    var body: some View {
        let cleaning = model.cleaning != nil
        let checkable = row.stays == nil && !cleaning
        let hasFiles = !cleaning && row.plan.map { !DiskText.files($0).isEmpty } ?? false
        let focused = model.stop == .list && model.cursor == row.id
        let status = parts
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                WorktreeTitle(worktree: row.item.worktree).opacity(checkable && !row.included ? 0.6 : 1)
                if let why = row.stays {
                    Text(why)
                        .font(Typeface.status)
                        .foregroundStyle(palette.mangoText)
                        .lineLimit(CleanUpReview.lines(why))
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                } else {
                    StatusText(parts: status, keepsLast: true).opacity(checkable && !row.included ? 0.7 : 1)
                }
            }
            .padding(.leading, DiskRow.textInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .leading) {
                if !checkable { rail.frame(width: 3, height: 32).padding(.leading, (DiskRow.leadWidth - 3) / 2) }
            }
            Text(row.item.usage.map { Format.bytes($0.freeable) } ?? "—")
                .font(Typeface.number)
                .foregroundStyle(row.included && row.stays == nil ? palette.text : palette.text3)
            if !cleaning {
                Button {
                    model.toggleFiles(row.id)
                } label: {
                    Chevron(open: open)
                        .frame(width: 18, height: 34, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(Pressable())
                .help(open ? "Hide its files" : "Show the files Corral saves")
                .opacity(hasFiles ? 1 : 0)
                .disabled(!hasFiles)
            }
        }
        .overlay(alignment: .leading) {
            if checkable { CheckMark(state: row.included ? .on : .off, lit: hovering) }
        }
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .frame(height: CleanUpReview.Entry.row(row, isOpen: open).height)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering && checkable ? palette.hover : .clear))
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .onChange(of: opening) { hovering = false }
        .onTapGesture { if checkable { withAnimation(Motion.swap) { model.setIncluded(row, !row.included) } } }
        .lazyHelp(hovering) { DiskText.tooltip(row.item, canAct: true, now: model.now) }
        .contextMenu {
            Button("Show in Finder") { model.actions.reveal(row.item.worktree.path) }
            Button("Open in Terminal") { model.actions.openTerminal(row.item.worktree.path) }
            Button("Copy Path") { model.actions.copy(row.item.worktree.path) }
        }
        .keyRing(focused, radius: 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.item.worktree.label)
        .accessibilityValue(([checkable ? (row.included ? "checked" : "unchecked") : nil, row.stays.map { "stays: " + $0 }]
            .compactMap { $0 } + (row.stays == nil ? status.map(\.0) : []) + [row.item.usage.map { Format.bytes($0.freeable) } ?? ""]).joined(separator: ", "))
        .accessibilityAddTraits(checkable ? [.isButton, .isToggle] : [])
        .accessibilityAction { model.setIncluded(row, !row.included) }
        .accessibilityActions {
            if hasFiles { Button(open ? "Hide its files" : "Show the files Corral saves") { model.toggleFiles(row.id) } }
        }
        .id(row.id)
        .transition(.opacity)
    }

    private var parts: [(String, StatusText.Tone)] {
        if moving { return [("moving to the Trash…", .ember)] }
        let landing = (DiskText.landing(row.item), StatusText.Tone.plain)
        switch row.check {
        case .checking: return [landing, ("checking…", .quiet)]
        case let .ready(plan):
            guard !plan.leftOut.isEmpty else { return [landing, (DiskText.keeps(plan), .plain)] }
            return [landing, (DiskText.keeps(plan, sized: false), .plain), ("\(plan.leftOut.count.formatted()) not saved", .mango)]
        case .stays: return []
        }
    }

    @ViewBuilder private var rail: some View {
        let shape = RoundedRectangle(cornerRadius: 1.5, style: .continuous)
        if row.stays != nil {
            Hatch(color: palette.mango).clipShape(shape)
        } else {
            shape.fill(moving ? palette.ember : palette.quiet)
        }
    }
}

/// A file in an open row: where it is, what kind it is, and its size.
struct FileRow: View {
    @Environment(\.palette) private var palette
    let file: DiskText.FileLine

    var body: some View {
        HStack(spacing: 8) {
            // The name first: a long folder is what can give way.
            (Text(file.name).foregroundStyle(palette.text2) + Text("  " + file.folder).foregroundStyle(palette.text3))
                .font(Typeface.caption)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Text(file.note)
                .fixedSize()
                .font(.system(size: 10.5))
                .foregroundStyle(file.isSaved ? palette.text3 : palette.mangoText)
            Text(file.size ?? "")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(palette.text3)
                .frame(minWidth: 46, alignment: .trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 21)
        .frame(height: 20)
        .background(alignment: .leading) { Fence(color: palette.text3.opacity(0.7)) }
        .padding(.leading, 17)
        .padding(.trailing, 34)
        .help(file.path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file.path)
        .accessibilityValue([file.note, file.size].compactMap { $0 }.joined(separator: ", "))
    }
}

struct FileMore: View {
    @Environment(\.palette) private var palette
    let count: Int

    var body: some View {
        Text("and \(DiskText.count(count, "more file", "more files"))")
            .font(.system(size: 10.5))
            .foregroundStyle(palette.text3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 38)
            .frame(height: 20)
    }
}
