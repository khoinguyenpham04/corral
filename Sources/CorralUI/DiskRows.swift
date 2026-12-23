import CorralCore
import SwiftUI

/// The Disk tab: linked worktrees with nothing running in them, in sections you choose from,
/// and the ones deleted lately. While some are being reviewed, that takes the list's place.
struct DiskPage: View {
    let model: PanelModel

    var body: some View {
        if let review = model.review {
            ReviewPage(review: review, model: model).transition(Motion.page(from: .trailing))
        } else {
            VStack(spacing: 0) {
                Notices(model: model)
                DiskListView(model: model)
            }
            .transition(Motion.page(from: .leading))
        }
    }
}

struct DiskListView: View {
    let model: PanelModel
    @Environment(\.opening) private var opening

    var body: some View {
        let list = model.list
        VStack(spacing: 0) {
            if model.disk == nil {
                SkeletonRows(hasHeading: true).padding(.top, 6)
            } else if !model.query.isEmpty, list.entries.isEmpty {
                EmptyLine(text: "Nothing matches “\(model.query)”")
            } else {
                if list.total == 0 { EmptyLine(text: "No idle worktrees") }
                Windowed(entries: list.entries, offsets: list.offsets, model: model, start: model.listReturn) { model.listTop = $0 } row: { entry in
                    line(entry)
                }
            }
        }
        .padding(.bottom, 6)
        .onHover { model.pointsAtList = $0 }
        .onChange(of: opening) { model.pointsAtList = false }
    }

    @ViewBuilder private func line(_ entry: DiskList.Entry) -> some View {
        let focused = model.stop == .list && model.cursor == entry.id
        Group {
            switch entry {
            case let .section(section): SectionLine(section: section, model: model)
            case let .row(item, section, repo, dated): DiskRow(item: item, section: section, repo: repo, dated: dated, height: entry.height, model: model)
            case let .help(item): DiskHelp(item: item, choice: focused ? model.choice : nil, height: entry.height, model: model)
            case let .copy(copy): SavedRow(copy: copy, model: model)
            case let .more(section, count, open):
                ShowMore(count: count, open: open) { withAnimation(Motion.layout) { model.toggleCap(section.name) } }
            }
        }
        // Under an open row the ring is on one of its buttons.
        .overlay { if focused, !entry.isHelp { KeyRing(radius: 10).padding(.top, entry.gap).padding(.horizontal, Metrics.gutter) } }
        .id(entry.id)
    }
}

/// A list whose lines all have known heights, so only the ones near the visible part exist:
/// a thousand rows open as fast as ten. The rest is empty space of the right height.
struct Windowed<Entry: Identifiable, Row: View>: View where Entry.ID == String {
    /// How far the list scrolls before it looks again at which lines it needs, and how much
    /// it keeps ready past each edge.
    static var step: CGFloat { 300 }
    static var margin: CGFloat { 250 }

    let entries: [Entry]
    let offsets: [CGFloat]
    let model: PanelModel
    /// Where the list starts out scrolled to.
    let start: CGFloat
    let scrolled: (CGFloat) -> Void
    let row: (Entry) -> Row
    /// Which step the top of the visible part is in.
    @State private var top: Int
    /// Exactly where it is, for deciding whether a line needs scrolling to.
    @State private var position = Position()

    @MainActor private final class Position {
        var offset: CGFloat = 0
    }

    init(
        entries: [Entry], offsets: [CGFloat], model: PanelModel, start: CGFloat = 0, scrolled: @escaping (CGFloat) -> Void = { _ in },
        @ViewBuilder row: @escaping (Entry) -> Row
    ) {
        self.entries = entries
        self.offsets = offsets
        self.model = model
        self.start = start
        self.scrolled = scrolled
        self.row = row
        _top = State(initialValue: Int(max(0, start) / Self.step))
    }

    var body: some View {
        let from = CGFloat(top) * Self.step
        let shown = model.scrolls
            ? DiskList.visible(offsets, from: from - Self.margin, to: from + Self.step + model.maxListHeight + Self.margin)
            : 0..<entries.count
        VStack(spacing: 0) {
            Color.clear.frame(height: offsets[shown.lowerBound])
            ForEach(entries[shown]) { entry in
                row(entry)
            }
            Color.clear.frame(height: offsets[entries.count] - offsets[shown.upperBound])
        }
        // The line the keyboard is on stays in view.
        .onChange(of: model.cursor) {
            guard model.stop == .list, let cursor = model.cursor, let index = entries.firstIndex(where: { $0.id == cursor }) else { return }
            let height = min(model.maxListHeight - (model.showsTools ? DiskTools.height : 0), offsets[entries.count])
            if offsets[index] < position.offset {
                model.scrollRequest = ScrollRequest(mark: .line(cursor), toTop: true)
            } else if offsets[index + 1] > position.offset + height {
                model.scrollRequest = ScrollRequest(mark: .line(cursor), toTop: false)
            }
        }
        // Marks to scroll to, since the line itself may not exist yet.
        .overlay(alignment: .topLeading) { mark(ListMark.start, at: start, height: 1) }
        .overlay(alignment: .topLeading) {
            if model.stop == .list, let index = entries.firstIndex(where: { $0.id == model.cursor }) {
                mark(ListMark.line(entries[index].id), at: offsets[index], height: offsets[index + 1] - offsets[index])
            }
        }
        .onGeometryChange(for: CGFloat.self) { -$0.frame(in: .named(PanelBody.listSpace)).minY } action: { offset in
            position.offset = offset
            scrolled(offset)
            let step = Int(max(0, offset) / Self.step)
            if step != top { top = step }
        }
    }

    private func mark(_ id: ListMark, at y: CGFloat, height: CGFloat) -> some View {
        Color.clear.frame(width: 1, height: height).id(id).padding(.top, y).allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct ScrollRequest: Equatable {
    let mark: ListMark
    /// It's above what shows, so it comes in at the top; otherwise at the bottom.
    let toTop: Bool
}

enum ListMark: Hashable {
    /// Where the list was when the review took its place.
    case start
    /// The line the keyboard is on. Named, so it's a new mark each time and never an old place.
    case line(String)
}

/// A section's name. The ones to choose from can be checked all at once, and the others open.
private struct SectionLine: View {
    let section: DiskList.Section
    let model: PanelModel
    @State private var hovering = false

    var body: some View {
        let isChecking = model.disk?.progress != nil
        let title = DiskText.title(section.id, isChecking: isChecking)
        Group {
            if section.id.folds {
                FoldRow(title: title, open: section.isOpen) { withAnimation(Motion.layout) { model.toggleSection(section.id) } }
            } else {
                Heading(title: title, actionTitle: model.isCheckable(section.id) ? (model.allChecked(section) ? "Deselect all" : "Select all") : nil) {
                    withAnimation(Motion.swap) { model.toggleAll(section) }
                }
            }
        }
        .onHover { hovering = $0 }
        .lazyHelp(hovering) { DiskText.help(section.id, isChecking: isChecking) }
        .padding(.top, section.gap)
    }
}

/// One idle worktree: a checkbox if Corral can move it, its name over its repository, and what
/// moving it frees over why it isn't finished. With one repository there's no need to name it,
/// and the reason goes under the name. A click anywhere on the row checks it, or opens one that
/// can't be moved.
private struct DiskRow: View {
    @Environment(\.palette) private var palette
    let item: IdleWorktree
    let section: DiskList.SectionID
    let repo: String?
    let dated: Bool
    let height: CGFloat
    let model: PanelModel
    @State private var hovering = false

    var body: some View {
        let moving = model.trashing.contains(item.id)
        let checkable = model.isCheckable(section) && !moving
        let checked = checkable && model.isChecked(item, in: section)
        let note = moving ? "Moving…" : note
        let opens = section == .tier(.blocked)
        let open = opens && model.opened.contains(item.id)
        let toggle = { opens ? model.toggleHelp(item) : withAnimation(Motion.swap) { model.setChecked([item], !checked) } }
        Row(height: height, action: checkable || opens ? toggle : nil) { _ in
            HStack(spacing: 0) {
                ZStack {
                    if checkable { CheckMark(on: checked) } else if opens { Chevron(open: open) }
                }
                .frame(width: Metrics.textInset, alignment: .leading)
                if height == Metrics.singleRow {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        title
                        Spacer(minLength: 0)
                        size
                    }
                } else {
                    RowLines { title } value: { size } detail: {
                        Text(repo ?? note ?? "").truncationMode(.middle).foregroundStyle(palette.text2)
                    } note: {
                        Text(repo == nil ? "" : note ?? "").foregroundStyle(palette.text2)
                    }
                }
            }
        }
        .onHover { hovering = $0 }
        .lazyHelp(hovering) { DiskText.tooltip(item, now: model.now) }
        .contextMenu {
            Button("Show in Finder") { model.actions.reveal(item.worktree.path) }
            Button("Open in Terminal") { model.actions.openTerminal(item.worktree.path) }
            Button("Copy Path") { model.actions.copy(item.worktree.path) }
            if checkable {
                Divider()
                ForEach(model.sleepers(in: item)) { record in
                    Button("Wake “\(record.title)”") { model.actions.wake([record]) }
                }
                Button("Move to Trash…") { model.actions.review([item]) }
            }
        }
        .accessibilityElement(children: .ignore)
        .spoken(
            item.worktree.label, [
                checkable ? (checked ? "checked" : "unchecked") : opens ? (open ? "expanded" : "collapsed") : nil, repo, note, dated ? item.reason(now: model.minute) : nil,
                item.usage.map { Format.size($0.freeable) },
            ].compactMap { $0 }.joined(separator: ", "), isToggle: checkable || opens
        )
        .accessibilityAction { if checkable || opens { toggle() } }
        .accessibilityActions {
            if checkable { Button("Move to Trash…") { model.actions.review([item]) } }
            Button("Show in Finder") { model.actions.reveal(item.worktree.path) }
            Button("Open in Terminal") { model.actions.openTerminal(item.worktree.path) }
            Button("Copy path") { model.actions.copy(item.worktree.path) }
        }
    }

    private var title: some View { WorktreeTitle(item.worktree.label, isFolder: item.worktree.title == nil) }

    /// What moving it frees, or a grey bar until that's known.
    @ViewBuilder private var size: some View {
        if let usage = item.usage { Bytes(onDisk: usage.freeable) } else { SkeletonBar(width: 42, height: 9) }
    }

    /// Why it isn't finished, or when it was last edited when that's what the list goes by.
    private var note: String? {
        if dated, section != .tier(.blocked), let touched = item.lastTouched { return "Edited " + Format.ago(model.minute.timeIntervalSince(touched)) }
        return item.reason(now: model.minute)
    }
}

/// What a worktree is called: its session's title, or its folder, cut in the middle, where a
/// folder's name says least.
struct WorktreeTitle: View {
    @Environment(\.palette) private var palette
    let label: String
    let isFolder: Bool

    init(_ label: String, isFolder: Bool) {
        self.label = label
        self.isFolder = isFolder
    }

    var body: some View {
        Text(label).font(Typeface.title).foregroundStyle(palette.text).lineLimit(1).truncationMode(isFolder ? .middle : .tail)
    }
}

/// A worktree that was deleted, and the button that brings it back.
private struct SavedRow: View {
    @Environment(\.palette) private var palette
    let copy: SavedCopy
    let model: PanelModel
    @State private var hovering = false

    var body: some View {
        let returning = model.restoring.contains(copy.id)
        let asks = model.armed == PanelModel.armID(copy)
        Row { _ in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    WorktreeTitle(copy.label, isFolder: copy.title == nil).frame(height: Metrics.titleLine)
                    Text(copy.repoName).font(Typeface.detail).foregroundStyle(palette.text2).lineLimit(1).frame(height: Metrics.detailLine)
                }
                .padding(.leading, Metrics.textInset)
                Spacer(minLength: 0)
                if model.canAct {
                    // Both in one place, so the row keeps its width whichever it is.
                    ZStack(alignment: .trailing) {
                        Button("Delete permanently?") { model.pressDelete(copy) }
                            .buttonStyle(CapsuleStyle(kind: .danger, small: true))
                            .help("Click again to delete the files Corral saved. The worktree can’t be restored after that.")
                            .opacity(asks ? 1 : 0)
                            .allowsHitTesting(asks)
                        Button { model.actions.restore(copy) } label: { SteadyLabel(text: returning ? "Restoring…" : "Restore", longest: "Restoring…") }
                            .buttonStyle(CapsuleStyle(small: true))
                            .disabled(returning)
                            .opacity(asks ? 0 : 1)
                            .allowsHitTesting(!asks)
                    }
                    .frame(width: asks ? nil : 90, alignment: .trailing)
                }
            }
        }
        .onHover { hovering = $0 }
        .lazyHelp(hovering) { DiskText.tooltip(copy, now: model.now) }
        .contextMenu {
            Button("Show Saved Files in Finder") { model.actions.revealSaved(copy) }
            Button("Copy Path") { model.actions.copy(copy.path) }
            if model.canAct {
                Divider()
                Button(copy.isInTrash ? "Delete Permanently (Empty the Trash First)" : "Delete Permanently…") { model.pressDelete(copy) }
                    .disabled(copy.isInTrash)
            }
        }
        .animation(Motion.swap, value: asks)
        .accessibilityElement(children: .ignore)
        .spoken(copy.label, [copy.repoName, returning ? "restoring" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityActions {
            if model.canAct, !returning { Button("Restore") { model.actions.restore(copy) } }
            Button("Show saved files in Finder") { model.actions.revealSaved(copy) }
            Button("Copy path") { model.actions.copy(copy.path) }
            if model.canAct, !copy.isInTrash { Button(asks ? "Delete it now" : "Delete permanently…") { model.pressDelete(copy) } }
        }
    }
}

extension View {
    /// What VoiceOver says for a row. It reads a value only from something that can be changed,
    /// so for the rest everything goes in the name.
    func spoken(_ label: String, _ value: String, isToggle: Bool = false) -> some View {
        accessibilityLabel(isToggle || value.isEmpty ? label : label + ", " + value)
            .accessibilityValue(isToggle ? value : "")
            .accessibilityAddTraits(isToggle ? [.isButton, .isToggle] : .isStaticText)
    }
}

// MARK: Search and sort

/// Find a worktree among many, and the order they come in.
struct DiskTools: View {
    static let height: CGFloat = 40

    @Environment(\.palette) private var palette
    @Bindable var model: PanelModel
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                field.font(Typeface.body).foregroundStyle(palette.text).background(alignment: .leading) {
                    // Drawn here: a text field gives its own prompt the text's colour.
                    if model.query.isEmpty { Text("Search").font(Typeface.body).foregroundStyle(palette.text3).accessibilityHidden(true) }
                }
                if !model.query.isEmpty {
                    IconButton(symbol: "xmark", help: "Clear search") { withAnimation(Motion.layout) { model.query = "" } }
                }
            }
            .padding(.leading, 13)
            .padding(.trailing, 3)
            .frame(height: Metrics.control)
            .background(Capsule().fill(palette.control))
            .overlay { if typing { KeyRing(radius: Metrics.control / 2) } }
            sort
        }
        .padding(.horizontal, Metrics.inset)
        .frame(height: Self.height)
        .onChange(of: model.stop == .search) { _, search in if typing != search { typing = search } }
        .onChange(of: typing) {
            if typing { model.focusSearch() } else if model.stop == .search { model.leaveSearch() }
        }
    }

    @ViewBuilder private var field: some View {
        if model.scrolls {
            TextField("Search", text: $model.query, prompt: Text(""))
                .textFieldStyle(.plain)
                .focused($typing)
                .accessibilityLabel("Search")
                .help("Names, repositories and branches")
        } else {
            Text(model.query).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var sort: some View {
        Button { model.opensMenu = .sort } label: {
            HStack(spacing: 5) {
                // As wide as the longest order, so the search field beside it keeps its size.
                ZStack(alignment: .leading) {
                    ForEach(DiskSort.allCases, id: \.self) { Text($0.label).hidden() }
                    Text(model.settings.diskSort.label)
                }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(palette.text2)
            }
            .font(Typeface.body)
        }
        .buttonStyle(CapsuleStyle())
        .accessibilityLabel("Sort")
        .accessibilityValue(model.settings.diskSort.label)
        .keyRing(model.stop == .sort)
        .popUpMenu(.sort, model: model) {
            DiskSort.allCases.map { sort in
                PopUpItem(sort.label, checked: sort == model.settings.diskSort) { withAnimation(Motion.layout) { model.sort(by: sort) } }
            }
        }
    }
}
