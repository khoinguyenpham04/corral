import CorralCore
import SwiftUI

/// The page between "Review" and the Trash: every worktree that would go, with what Corral saves
/// from it and what it doesn't. Once it's agreed to, rows leave as their worktrees do.
struct ReviewPage: View {
    let review: CleanUpReview
    let model: PanelModel

    var body: some View {
        let entries = review.entries
        Windowed(entries: entries, offsets: entries.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.height) }, model: model) { entry in
            switch entry {
            case let .row(row, open): ReviewRow(row: row, open: open, moving: review.moving == row.id, height: entry.height, model: model)
            case let .file(_, file): FileRow(file: file)
            case let .more(_, count): FileMore(count: count)
            case .space: Color.clear.frame(height: entry.height)
            }
        }
        .padding(.vertical, 6)
    }
}

/// One worktree under review: a checkbox, its name over its repository, and its size over its
/// files, behind "Saves 3 files", or the commits that stay on its branch. One that can't go says
/// why instead.
private struct ReviewRow: View {
    @Environment(\.palette) private var palette
    let row: CleanUpReview.Row
    let open: Bool
    let moving: Bool
    let height: CGFloat
    let model: PanelModel
    @State private var hovering = false

    var body: some View {
        let cleaning = model.cleaning != nil
        let checkable = row.stays == nil && !cleaning
        let toggle = { withAnimation(Motion.swap) { model.setIncluded(row, !row.included) } }
        let files = cleaning ? nil : row.plan.flatMap(DiskText.files(of:))
        let checking = row.check == .checking
        let repo = row.item.worktree.repoName
        let note = moving ? "Moving…" : DiskText.commits(of: row.item) ?? (model.sleepers(in: row.item).isEmpty ? nil : Hold.hibernated.caption)
        Row(height: height, action: checkable ? toggle : nil) { _ in
            HStack(spacing: 0) {
                ZStack {
                    if checkable { CheckMark(on: row.included) }
                }
                .frame(width: Metrics.textInset, alignment: .leading)
                if let why = row.stays {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            title
                            Spacer(minLength: 0)
                            size
                        }
                        .frame(height: Metrics.titleLine)
                        Text(why).font(Typeface.detail).foregroundStyle(palette.mango).lineLimit(CleanUpReview.lines(why))
                    }
                } else {
                    RowLines { title } value: { size } detail: {
                        Text(repo).truncationMode(.middle).foregroundStyle(palette.text2)
                    } note: {
                        if let files {
                            FilesButton(text: files.text, isUnsaved: files.isUnsaved, open: open) { model.toggleFiles(row.id) }
                        } else if checking {
                            SkeletonBar(width: 56, height: 7)
                        } else {
                            Text(note ?? "").foregroundStyle(palette.text2)
                        }
                    }
                }
            }
        }
        .onHover { hovering = $0 }
        .lazyHelp(hovering) { DiskText.tooltip(row.item, now: model.now) }
        .contextMenu {
            Button("Show in Finder") { model.actions.reveal(row.item.worktree.path) }
            Button("Open in Terminal") { model.actions.openTerminal(row.item.worktree.path) }
            Button("Copy Path") { model.actions.copy(row.item.worktree.path) }
        }
        .overlay { if model.stop == .list, model.cursor == row.id { KeyRing(radius: 10).padding(.horizontal, Metrics.gutter) } }
        .accessibilityElement(children: .ignore)
        .spoken(
            row.item.worktree.label, [
                checkable ? (row.included ? "checked" : "unchecked") : nil, repo, row.stays ?? (checking ? "Checking" : files?.text ?? note),
                row.item.usage.map { Format.size($0.freeable) },
            ].compactMap { $0 }.joined(separator: ", "), isToggle: checkable
        )
        .accessibilityAction { if checkable { model.setIncluded(row, !row.included) } }
        .accessibilityActions {
            if files != nil { Button(open ? "Hide its files" : "Show its files") { model.toggleFiles(row.id) } }
        }
        .id(row.id)
        .transition(.opacity)
    }

    private var title: some View { WorktreeTitle(row.item.worktree.label, isFolder: row.item.worktree.title == nil) }

    @ViewBuilder private var size: some View {
        if let usage = row.item.usage { Bytes(onDisk: usage.freeable) }
    }
}

/// "Saves 3 files", which lists them. The words end on the panel's right line, so the chevron
/// goes before them.
private struct FilesButton: View {
    @Environment(\.palette) private var palette
    let text: String
    let isUnsaved: Bool
    let open: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .center, spacing: 5) {
                Chevron(open: open, edge: .trailing)
                Text(text).foregroundStyle(isUnsaved ? palette.mango : hovering ? palette.text : palette.text2)
            }
            // Room around the words, so a near miss doesn't uncheck the row.
            .padding(6)
            .contentShape(Rectangle())
            .padding(-6)
        }
        .buttonStyle(Pressable())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .help(
            isUnsaved ? "Corral doesn’t save large files that git ignores. They stay in the Trash until you empty it."
                : "Corral copies them first, so they can be restored even after you empty the Trash"
        )
    }
}

/// A file in an open row, and its size.
private struct FileRow: View {
    @Environment(\.palette) private var palette
    let file: DiskText.FileLine

    var body: some View {
        let note = file.isDeleted ? "Deleted" : file.isSaved ? nil : "Not saved"
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // The name first: a long folder is what can give way.
            (Text(file.name).foregroundStyle(palette.text) + Text("  " + file.folder).foregroundStyle(palette.text2))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if let note { Text(note).foregroundStyle(file.isSaved ? palette.text2 : palette.mango).fixedSize() }
            // As wide as sizes get, so "Not saved" lines up from file to file.
            if let size = file.size { Text(size).monospacedDigit().foregroundStyle(palette.text2).fixedSize().frame(minWidth: 46, alignment: .trailing) }
        }
        .font(Typeface.detail)
        .padding(.leading, Metrics.inset + Metrics.textInset)
        .padding(.trailing, Metrics.inset)
        .frame(height: 22)
        .help(file.path)
        .accessibilityElement(children: .ignore)
        .spoken(file.path, [note, file.size].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct FileMore: View {
    @Environment(\.palette) private var palette
    let count: Int

    var body: some View {
        Text("and \(count.formatted()) more")
            .font(Typeface.detail)
            .foregroundStyle(palette.text2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Metrics.inset + Metrics.textInset)
            .frame(height: 22)
    }
}
