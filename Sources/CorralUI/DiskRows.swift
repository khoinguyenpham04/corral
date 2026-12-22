import CorralCore
import SwiftUI

/// The Disk tab: linked worktrees with nothing running in them, in sections you choose from,
/// and the ones cleaned up lately. While a clean-up is being reviewed, that takes its place.
struct DiskPage: View {
    let model: PanelModel

    var body: some View {
        if let review = model.review {
            ReviewPage(review: review, model: model).transition(Motion.page(from: .trailing))
        } else {
            VStack(spacing: 0) {
                Banners(model: model)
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
            if list.total == 0 {
                if model.query.isEmpty { DiskEmpty(looking: model.disk == nil).padding(.top, 8) }
            }
            if !list.entries.isEmpty {
                Windowed(entries: list.entries, offsets: list.offsets, model: model, start: model.listReturn) { model.listTop = $0 } row: { entry in
                    line(entry)
                }
                .padding(8)
            } else if !model.query.isEmpty {
                NothingFound(model: model)
            }
        }
        .onHover { model.pointsAtList = $0 }
        .onChange(of: opening) { model.pointsAtList = false }
    }

    @ViewBuilder private func line(_ entry: DiskList.Entry) -> some View {
        switch entry {
        case let .section(section): DiskSectionHeader(section: section, model: model)
        case let .repository(repository): RepositoryHeader(repository: repository, model: model)
        case let .row(item, section, repo): DiskRow(item: item, section: section, repo: repo, model: model)
        case let .copy(copy): SavedRow(copy: copy, model: model)
        }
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

/// "READY TO CLEAN UP  24", a checkbox for all of them, what the section frees, and a chevron;
/// click to fold it.
struct DiskSectionHeader: View {
    @Environment(\.palette) private var palette
    @Environment(\.opening) private var opening
    let section: DiskList.Section
    let model: PanelModel
    @State private var hovering = false

    var body: some View {
        let id = section.id
        let checkable = model.isCheckable(id)
        let state = checkable ? model.checkState(section.items, in: id) : .off
        let title = id == .pending && model.disk?.progress != nil ? "Measuring" : DiskText.title(id)
        let size = id == .recent ? DiskText.size(section.copies.reduce(0) { $0 + $1.plan.bytes }) : DiskText.freeable(section.items)
        let count = countText(state)
        let toggle = { withAnimation(Motion.layout) { model.toggleSection(id) } }
        let focused = model.stop == .list && model.cursor == DiskList.id(id)
        HStack(spacing: 8) {
            Text(title).smallCaps(palette.text3)
            Text(count).smallCaps(palette.text2)
            Spacer(minLength: 0)
            Text(size)
                .font(Typeface.smallNumber)
                .foregroundStyle(palette.text2)
            Chevron(open: section.isOpen).frame(width: 12, alignment: .trailing)
        }
        .padding(.leading, model.canAct ? DiskRow.textInset : 0)
        .frame(height: 28)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? palette.hover : .clear))
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .onChange(of: opening) { hovering = false }
        .onTapGesture(perform: toggle)
        .lazyHelp(hovering) { DiskText.help(id, canAct: model.canAct) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(DiskText.count(section.count, "worktree", "worktrees")), \(size)")
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityValue(section.isOpen ? "Expanded" : "Collapsed")
        .accessibilityHint(DiskText.help(id, canAct: model.canAct))
        .accessibilityAction(.default, toggle)
        .overlay(alignment: .leading) {
            if checkable {
                Checkbox(state: state, label: "All in \(title)", help: state == .on ? "Uncheck all \(section.count)" : "Check all \(section.count)") {
                    model.toggleAll(section.items, in: id)
                }
                .padding(.leading, 10)
            }
        }
        .keyRing(focused, radius: 10)
        .padding(.top, 8)
        .padding(.bottom, 2)
        .id(DiskList.id(id))
    }

    /// "24", or "3 of 24" when only some are checked.
    private func countText(_ state: CheckState) -> String {
        guard state != .off else { return section.count.formatted() }
        // One on its way to the Trash isn't in the next clean-up.
        let on = section.items.count { model.isChecked($0, in: section.id) && !model.trashing.contains($0.id) }
        return on == section.count ? on.formatted() : "\(on.formatted()) of \(section.count.formatted())"
    }
}

/// A repository's name, a checkbox for its worktrees in the section and what they free, over
/// its rows.
struct RepositoryHeader: View {
    let repository: DiskList.Repository
    let model: PanelModel
    @State private var hovering = false

    var body: some View {
        let checkable = model.isCheckable(repository.section)
        let focused = model.stop == .list && model.cursor == DiskList.Entry.repository(repository).id
        RepositoryLine(name: repository.name, size: DiskText.freeable(repository.items))
            .overlay(alignment: .leading) {
                if checkable {
                    let state = model.checkState(repository.items, in: repository.section)
                    Checkbox(
                        state: state, label: "All in \(repository.name)",
                        help: "\(state == .on ? "Uncheck" : "Check") all \(repository.items.count) in \(repository.name)"
                    ) {
                        model.toggleAll(repository.items, in: repository.section)
                    }
                    .padding(.leading, 10)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { if checkable { model.toggleAll(repository.items, in: repository.section) } }
            .lazyHelp(hovering) { Format.path(repository.path) }
            .keyRing(focused, radius: 8)
            .padding(.top, 6)
            .id(DiskList.Entry.repository(repository).id)
    }
}

struct RepositoryLine: View {
    @Environment(\.palette) private var palette
    let name: String
    var size: String?

    var body: some View {
        HStack(spacing: 8) {
            Text(name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.text2)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if let size {
                Text(size).font(Typeface.smallNumber).foregroundStyle(palette.text3)
            }
        }
        .padding(.leading, 10 + DiskRow.textInset)
        // Under the rows' sizes, which sit inside the same 10 pt.
        .padding(.trailing, 10)
        .frame(height: 24)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One idle worktree: a checkbox if Corral can clean it up, otherwise a rail (mango hatch when
/// something holds it); its title, where its work stands, and what it frees.
struct DiskRow: View {
    @Environment(\.palette) private var palette
    @Environment(Focus.self) private var focus
    @Environment(\.opening) private var opening
    let item: IdleWorktree
    let section: DiskList.SectionID
    let repo: String?
    let model: PanelModel
    @State private var hovering = false

    /// Where the title starts: past the checkbox, or the rail centred in the same column.
    static let textInset: CGFloat = 22
    static let leadWidth: CGFloat = 14

    var body: some View {
        let moving = model.trashing.contains(item.id)
        let checkable = model.isCheckable(section) && !moving
        let checked = checkable && model.isChecked(item, in: section)
        let button = model.button(for: item)
        let focused = model.stop == .list && model.cursor == item.id
        let armed = model.armed == PanelModel.armID(item)
        let status = moving ? ["moving to the Trash…"]
            : DiskText.status(item, in: section, repo: repo, measuring: model.disk?.progress != nil, now: model.minute)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                WorktreeTitle(worktree: item.worktree)
                StatusText(parts: status.enumerated().map { ($1, tone(moving: moving, first: $0 == 0)) })
            }
            .padding(.leading, Self.textInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .leading) {
                if !checkable { rail(moving: moving).frame(width: 3, height: 32).padding(.leading, (Self.leadWidth - 3) / 2) }
            }
            HStack(spacing: 9) {
                if let button, hovering || armed || focused {
                    RowActionButton(button: button, isStale: item.isStale, armed: armed, focused: focused && model.onButton) { model.pressButton(of: item) }
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)))
                }
                Text(item.usage.map { Format.bytes($0.freeable) } ?? "—")
                    .font(Typeface.number)
                    .foregroundStyle(checkable && !checked ? palette.text2 : palette.text)
                    .frame(minWidth: 50, alignment: .trailing)
            }
            .animation(Motion.swap, value: armed)
        }
        .overlay(alignment: .leading) {
            if checkable { CheckMark(state: checked ? .on : .off, lit: hovering) }
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? palette.hover : .clear))
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(Motion.hover) {
                hovering = inside
                if !inside, armed { model.disarm() }
            }
            focus.hover("disk:" + item.id, inside)
        }
        .onChange(of: opening) { hovering = false }
        // The whole row is its checkbox, a bigger target than the box.
        .onTapGesture { if checkable { withAnimation(Motion.swap) { model.setChecked([item], !checked) } } }
        .lazyHelp(hovering) { DiskText.tooltip(item, canAct: model.canAct, now: model.now) }
        .contextMenu {
            Button("Show in Finder") { model.actions.reveal(item.worktree.path) }
            Button("Open in Terminal") { model.actions.openTerminal(item.worktree.path) }
            Button("Copy Path") { model.actions.copy(item.worktree.path) }
            if button != nil {
                Divider()
                Button("Move to Trash…") { model.actions.review([item]) }
            }
        }
        .keyRing(focused && !model.onButton, radius: 12)
        .accessibilityElement(children: .ignore)
        .spoken(
            item.worktree.label, ([checkable ? (checked ? "checked" : "unchecked") : nil] + status + [item.usage.map { Format.bytes($0.freeable) }])
                .compactMap { $0 }.joined(separator: ", "), isToggle: checkable
        )
        .accessibilityAction { if checkable { model.setChecked([item], !checked) } }
        .accessibilityActions {
            if button != nil { Button("Move to Trash…") { model.actions.review([item]) } }
            Button("Show in Finder") { model.actions.reveal(item.worktree.path) }
            Button("Open in Terminal") { model.actions.openTerminal(item.worktree.path) }
            Button("Copy path") { model.actions.copy(item.worktree.path) }
        }
        .id(item.id)
    }

    private func tone(moving: Bool, first: Bool) -> StatusText.Tone {
        if moving { return .ember }
        switch section {
        case .tier(.keep): return first && item.holds.contains { !$0.isSaveable } ? .mango : .plain
        case .pending: return .quiet
        default: return .plain
        }
    }

    @ViewBuilder private func rail(moving: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 1.5, style: .continuous)
        if moving {
            shape.fill(palette.ember)
        } else {
            switch section {
            case .tier(.ready): shape.fill(palette.text.opacity(0.85))
            case .tier(.review): Hatch(color: palette.text2).clipShape(shape)
            case .tier(.keep): Hatch(color: palette.mango).clipShape(shape)
            default: shape.fill(palette.quiet)
            }
        }
    }
}

/// What a worktree is called: its session's title, or its folder, cut in the middle, where a
/// folder's name says least.
struct WorktreeTitle: View {
    @Environment(\.palette) private var palette
    let label: String
    let isFolder: Bool

    init(worktree: LinkedWorktree) {
        label = worktree.label
        isFolder = worktree.title == nil
    }

    init(copy: SavedCopy) {
        label = copy.label
        isFolder = copy.title == nil
    }

    var body: some View {
        Text(label)
            .font(Typeface.title)
            .foregroundStyle(palette.text)
            .lineLimit(1)
            .truncationMode(isFolder ? .middle : .tail)
            .frame(height: 16)
    }
}

/// A row's line in parts, the most important first. When it doesn't fit, the last parts drop
/// out whole, and only the first ever gives way to an ellipsis.
struct StatusText: View {
    enum Tone {
        case plain, quiet, mango, ember
    }

    @Environment(\.palette) private var palette
    let parts: [(String, Tone)]
    /// Drops parts from the front instead: the last is the one to keep.
    var keepsLast = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array((0..<max(parts.count, 1)).reversed()), id: \.self) { extra in
                line(keepsLast ? parts.suffix(extra + 1) : parts.prefix(extra + 1))
            }
            line(keepsLast ? parts.suffix(1) : parts.prefix(1))
        }
        .font(Typeface.status)
        .lineLimit(1)
        .frame(height: 14, alignment: .leading)
    }

    private func line(_ shown: ArraySlice<(String, Tone)>) -> Text {
        shown.enumerated().reduce(Text(verbatim: "")) { text, part in
            text + Text(verbatim: part.offset == 0 ? "" : " · ").foregroundStyle(palette.text2)
                + Text(verbatim: part.element.0).foregroundStyle(color(part.element.1))
        }
    }

    private func color(_ tone: Tone) -> Color {
        switch tone {
        case .plain: palette.text2
        case .quiet: palette.text3
        case .mango: palette.mangoText
        case .ember: palette.ember
        }
    }
}

/// "Trash", then a coral "Trash?"; or "Review…" for a worktree with something to go over.
struct RowActionButton: View {
    let button: RowButton
    let isStale: Bool
    let armed: Bool
    let focused: Bool
    let press: () -> Void

    var body: some View {
        Button(button == .review ? "Review…" : armed ? "Trash?" : "Trash", action: press)
            .buttonStyle(CapsuleStyle(kind: armed ? .fill : button == .review ? .quiet : .line, small: true))
            .fixedSize()
            .help(button == .review
                ? (isStale ? "It may have changed. See what's in it now" : "It has uncommitted files. See what Corral saves") + ", then move it to the Trash."
                : armed ? "Click again to move it to the Trash. Undo brings it back." : "Move it to the Trash, in two clicks")
            .keyRing(focused, radius: 12)
    }
}

/// A worktree Corral cleaned up: when, what's saved from it, and a button that brings it back.
struct SavedRow: View {
    @Environment(\.palette) private var palette
    @Environment(\.opening) private var opening
    let copy: SavedCopy
    let model: PanelModel
    @State private var hovering = false

    var body: some View {
        let returning = model.restoring.contains(copy.id)
        let armed = model.armed == PanelModel.armID(copy)
        let focused = model.stop == .list && model.cursor == DiskList.Entry.copy(copy).id
        let status = returning ? ["bringing it back…"] : DiskText.status(copy, now: model.minute)
        let verb = copy.isInTrash ? "Put back" : "Restore"
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                WorktreeTitle(copy: copy)
                StatusText(parts: status.map { ($0, returning ? .ember : .plain) })
            }
            .padding(.leading, model.canAct ? DiskRow.textInset : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            if armed {
                Button("Delete copy?") { model.pressDelete(copy) }
                    .buttonStyle(CapsuleStyle(kind: .fill, small: true))
                    .fixedSize()
                    .help("Click again to delete the saved copy. It can't be brought back after that.")
            } else if model.canAct, !returning {
                PillButton(title: verb, tint: palette.ember) { model.actions.restore(copy) }
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? palette.hover : .clear))
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .onChange(of: opening) { hovering = false }
        .lazyHelp(hovering) { DiskText.tooltip(copy, now: model.now) }
        .contextMenu {
            Button("Show Saved Files in Finder") { model.actions.revealSaved(copy) }
            Button("Copy Path") { model.actions.copy(copy.path) }
            if model.canAct {
                Divider()
                Button(copy.isInTrash ? "Delete Saved Copy (Empty the Trash First)" : "Delete Saved Copy…") { model.pressDelete(copy) }
                    .disabled(copy.isInTrash)
            }
        }
        .animation(Motion.swap, value: armed)
        .keyRing(focused, radius: 12)
        .accessibilityElement(children: .ignore)
        .spoken(copy.label, status.joined(separator: ", "))
        .accessibilityActions {
            if model.canAct, !returning { Button(verb) { model.actions.restore(copy) } }
            Button("Show saved files in Finder") { model.actions.revealSaved(copy) }
            Button("Copy path") { model.actions.copy(copy.path) }
            if model.canAct, !copy.isInTrash { Button(armed ? "Delete the saved copy for good" : "Delete saved copy…") { model.pressDelete(copy) } }
        }
        .id(DiskList.Entry.copy(copy).id)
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

// MARK: Checkboxes

/// The box itself: ember and ticked when it's on, ember with a dash when some of what it
/// stands for is, an empty box when none is.
struct CheckMark: View {
    @Environment(\.palette) private var palette
    let state: CheckState
    var lit = false

    var body: some View {
        let on = state != .off
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            shape.fill(on ? palette.ember : .clear)
            shape.strokeBorder(on ? Color.white.opacity(0.18) : (lit ? palette.text2 : palette.text3), lineWidth: on ? 0.5 : 1.2)
            if on {
                Image(systemName: state == .mixed ? "minus" : "checkmark")
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(palette.onEmber)
            }
        }
        .frame(width: DiskRow.leadWidth, height: DiskRow.leadWidth)
        .contentShape(Rectangle())
    }
}

/// A header's checkbox, which stands for everything under it.
struct Checkbox: View {
    let state: CheckState
    let label: String
    let help: String
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(Motion.swap) { toggle() }
        } label: {
            CheckMark(state: state, lit: hovering)
                // A little room around the box, so a near miss still lands.
                .padding(5)
                .contentShape(Rectangle())
                .padding(-5)
        }
        .buttonStyle(Pressable())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .help(help)
        .accessibilityLabel(label)
        .accessibilityValue(state == .on ? "checked" : state == .off ? "unchecked" : "partly checked")
        .accessibilityAddTraits(.isToggle)
    }
}

struct Chevron: View {
    @Environment(\.palette) private var palette
    let open: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(palette.text3)
            .rotationEffect(.degrees(open ? 90 : 0))
    }
}

// MARK: Search and sort

/// Find a worktree among many, and the order they come in.
struct DiskTools: View {
    static let height: CGFloat = 42

    @Environment(\.palette) private var palette
    @Bindable var model: PanelModel
    @FocusState private var typing: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.text3).accessibilityHidden(true)
                field.font(.system(size: 12)).foregroundStyle(palette.text).background(alignment: .leading) {
                    // Drawn here: a text field gives its own prompt the text's colour.
                    if model.query.isEmpty {
                        Text("Search \(model.list.total.formatted()) worktrees").font(.system(size: 12)).foregroundStyle(palette.text3).accessibilityHidden(true)
                    }
                }
                if !model.query.isEmpty {
                    IconButton(symbol: "xmark", help: "Clear the search") { withAnimation(Motion.layout) { model.query = "" } }
                        .padding(.trailing, -4)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.track))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.ember.opacity(typing ? 0.7 : 0), lineWidth: 1))
            sort
        }
        // The field's edge over the checkboxes', the arrows over the sizes'.
        .padding(.horizontal, 18)
        .padding(.bottom, 4)
        .frame(height: Self.height, alignment: .bottom)
        .onChange(of: model.stop == .search) { _, search in if typing != search { typing = search } }
        .onChange(of: typing) {
            if typing { model.focusSearch() } else if model.stop == .search { model.leaveSearch() }
        }
    }

    @ViewBuilder private var field: some View {
        if model.scrolls {
            TextField("Search worktrees", text: $model.query, prompt: Text(""))
                .textFieldStyle(.plain)
                .focused($typing)
                .accessibilityLabel("Search worktrees")
                .help("Matches titles, folders, repositories and branches · ⌘F")
        } else {
            Text(model.query)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var sort: some View {
        Button {
            model.opensMenu = .sort
        } label: {
            HStack(spacing: 5) {
                Text(model.settings.diskSort.label).font(Typeface.status)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(hovering ? palette.text : palette.text2)
            .fixedSize()
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressable())
        .onHover { hovering = $0 }
        .help(model.settings.diskSort.help)
        .accessibilityLabel("Sort by")
        .accessibilityValue(model.settings.diskSort.label)
        .keyRing(model.stop == .sort, radius: 6)
        .popUpMenu(.sort, model: model) {
            DiskSort.allCases.map { sort in
                PopUpItem(sort.label, checked: sort == model.settings.diskSort) { withAnimation(Motion.layout) { model.sort(by: sort) } }
            }
        }
    }
}

struct NothingFound: View {
    @Environment(\.palette) private var palette
    let model: PanelModel

    var body: some View {
        VStack(spacing: 9) {
            Text("No worktrees match “\(model.query)”")
                .font(Typeface.title)
                .foregroundStyle(palette.text)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.middle)
            PillButton(title: "Clear search") { withAnimation(Motion.layout) { model.query = "" } }
        }
        .padding(.vertical, 26)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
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
                Text("Git worktrees with nothing running in them show up here, with the space each one takes.")
                    .font(Typeface.caption)
                    .foregroundStyle(palette.text3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 260)
            }
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
    }
}
