import CorralCore
import SwiftUI

/// The menu bar panel: a header with two tabs and one figure, a row per worktree, and a footer
/// with what to do about them.
public struct PanelView: View {
    let model: PanelModel

    public init(model: PanelModel) {
        self.model = model
    }

    public var body: some View {
        Themed { PanelBody(model: model) }
    }
}

struct PanelBody: View {
    @Environment(\.palette) private var palette
    let model: PanelModel
    @State private var contentHeight: CGFloat = 0
    /// The panel opening this height was measured in, so a fresh open doesn't animate it.
    @State private var measuredOpen = 0
    @State private var folds = FoldTracker()
    /// Rows are cut off at the list's top or bottom edge, which gets a line then.
    @State private var isCutAbove = false
    @State private var isCutBelow = false

    nonisolated static let listSpace = "list"

    var body: some View {
        VStack(spacing: 0) {
            HeaderView(model: model)
            if model.tab == .disk, model.showsTools {
                DiskTools(model: model).transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            list
                .overlay(alignment: .top) { edge.opacity(isCutAbove ? 1 : 0) }
                .overlay(alignment: .bottom) { edge.opacity(isCutBelow ? 1 : 0) }
            FooterView(model: model)
        }
        .environment(\.opening, model.openCount)
        .onChange(of: model.openCount) {
            // The list may open at the height it closed at, and then says nothing: from the next
            // turn on, changes spring rather than snap.
            Task { @MainActor in measuredOpen = model.openCount }
        }
        .frame(width: Metrics.panelWidth)
        .background(palette.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous))
        .overlay {
            // The panel's own edge, since what's behind it can be the same colour.
            RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                .strokeBorder(palette.line, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var edge: some View {
        Rectangle().fill(palette.line).frame(height: 1).allowsHitTesting(false)
    }

    @ViewBuilder private var list: some View {
        if model.scrolls {
            let limit = model.maxListHeight - (model.tab == .disk && model.showsTools ? DiskTools.height : 0)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    pages.environment(\.folds, folds).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        // Grow and shrink with the rows, on their spring, so the footer moves
                        // with them instead of jumping ahead. A row folding away shrinks frame
                        // by frame, so then the height just follows it.
                        if measuredOpen != model.openCount || contentHeight == 0 || folds.active > 0 {
                            measuredOpen = model.openCount
                            contentHeight = height
                        } else {
                            withAnimation(Motion.layout) { contentHeight = height }
                        }
                    }
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .named(Self.listSpace)).minY < -1 } action: { isCutAbove = $0 }
                    .onGeometryChange(for: Bool.self) { $0.size.height > limit + 1 && $0.frame(in: .named(Self.listSpace)).maxY > limit + 1 } action: { isCutBelow = $0 }
                }
                .scrollIndicators(.never)
                .coordinateSpace(.named(Self.listSpace))
                .frame(height: min(max(contentHeight, 40), limit))
                // On another page the list has its new place at once. Sliding there, it would come
                // to rest a point or two away from its top.
                .transaction(value: model.page) { $0.animation = nil }
                .onChange(of: model.scrollRequest) {
                    guard let request = model.scrollRequest else { return }
                    // Once the mark has moved to it.
                    Task { @MainActor in
                        proxy.scrollTo(request.mark, anchor: request.toTop ? .top : .bottom)
                        model.scrollRequest = nil
                    }
                }
                // The review starts at its top, and the list comes back where it was.
                .onChange(of: model.review == nil) { _, closed in
                    guard closed, model.listReturn > 0 else {
                        proxy.scrollTo("top", anchor: .top)
                        return
                    }
                    Task { @MainActor in proxy.scrollTo(ListMark.start, anchor: .top) }
                }
                .onChange(of: model.query) { proxy.scrollTo("top", anchor: .top) }
                // A row opened near the bottom scrolls up into view.
                .onChange(of: model.expanded) { old, new in
                    guard let opened = new.subtracting(old).first else { return }
                    withAnimation(Motion.layout) { proxy.scrollTo(opened) }
                }
                // Each tab starts at its top.
                .onChange(of: model.tab) {
                    model.listReturn = 0
                    proxy.scrollTo("top", anchor: .top)
                }
            }
        } else {
            pages
        }
    }

    /// The tab on show. Both have one place, so the list's height goes straight from one to the
    /// other.
    private var pages: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 0).id("top")
            ZStack(alignment: .top) {
                switch model.tab {
                case .memory: MemoryPage(model: model).transition(Motion.page(from: .leading))
                case .disk: DiskPage(model: model).transition(Motion.page(from: .trailing))
                }
            }
        }
    }
}

/// Worktrees, biggest first, then everything else on one line each.
struct MemoryPage: View {
    let model: PanelModel

    var body: some View {
        let all = model.snapshot.checkouts
        let (primary, smaller) = model.layout
        let showsAll = model.uncapped.contains(PanelModel.worktrees)
        VStack(spacing: 0) {
            Notices(model: model)
            VStack(spacing: 0) {
                if model.snapshot.takenAt == .distantPast {
                    SkeletonRows()
                } else {
                    if all.isEmpty { EmptyLine(text: "Nothing is running in a worktree") }
                    // One list, so a row keeps its place and state when it moves between the two,
                    // as a smaller one does when it's opened.
                    ForEach(showsAll ? primary + smaller : primary) { WorktreeRow(checkout: $0, model: model).id($0.id) }
                    if !smaller.isEmpty {
                        ShowMore(count: smaller.count, open: showsAll) { withAnimation(Motion.layout) { model.toggleCap(PanelModel.worktrees) } }
                    }
                    OtherRows(model: model).padding(.top, 14)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

// MARK: Header

/// The wordmark, the tabs and Corral's own menu, over the one number each tab is about.
struct HeaderView: View {
    @Environment(\.palette) private var palette
    let model: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Star().fill(palette.ember).frame(width: 13, height: 13).accessibilityHidden(true)
                    Text("Corral").font(Typeface.wordmark()).foregroundStyle(palette.text)
                }
                Spacer(minLength: 0)
                TabStrip(model: model)
                MoreMenu(model: model)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                figure
                Spacer(minLength: 0)
                if let aside {
                    Text(aside.text).font(Typeface.body.monospacedDigit()).foregroundStyle(aside.isWarning ? palette.mango : palette.text2).lineLimit(1).help(aside.help)
                }
            }
        }
        .padding(.horizontal, Metrics.inset)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .background(alignment: .topLeading) { SkyView(sky: Sky(hour: model.hour, words: words), isPicture: !model.scrolls, isShown: model.isShown) }
    }

    /// Where the words beside the figure are, for the sky to leave them room.
    var words: [CGRect] {
        // To the next few points, so a digit more or less doesn't move the light.
        let steady = { (width: CGFloat) in (width / 8).rounded(.up) * 8 }
        let (bytes, text, of) = fact
        let parts = text.split(separator: " ").map(String.init)
        let figure = Typeface.width(parts[0], .monospacedDigitSystemFont(ofSize: 40, weight: .light)), unit = Typeface.width("\(parts[1]) \(of)", .systemFont(ofSize: 15))
        var words = [CGRect(x: Metrics.inset, y: 74, width: bytes == nil ? 112 : steady(figure + unit), height: 20)]
        if let aside {
            let width = steady(Typeface.width(aside.text, .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)))
            words.append(CGRect(x: Metrics.panelWidth - Metrics.inset - width, y: 78, width: width, height: 16))
        }
        return words
    }

    /// "15.2 GB in worktrees", "10.4 GB in idle worktrees", "3.8 GB selected". It rolls from one
    /// to the next.
    private var figure: some View {
        let (bytes, text, of) = fact
        let parts = text.split(separator: " ").map(String.init)
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(parts[0])
                .font(Typeface.figure)
                .tracking(-1)
                .foregroundStyle(palette.text)
                .contentTransition(model.tab == .memory || model.rollsFigure ? .numericText(value: Double(bytes ?? 0)) : .identity)
                .padding(.leading, -Typeface.figureBearing(parts[0]))
                .opacity(bytes == nil ? 0 : 1)
                .overlay(alignment: .leading) {
                    if bytes == nil { SkeletonBar(width: 112, height: 24) }
                }
            if bytes != nil {
                (Text(parts[1]).foregroundStyle(palette.text) + Text(" " + of).foregroundStyle(palette.text2)).font(Typeface.unit).lineLimit(1)
            }
        }
        .help(about)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(bytes == nil ? "Loading" : text + " " + of)
    }

    /// The figure and what it's of. No bytes until Corral knows.
    private var fact: (bytes: UInt64?, text: String, of: String) {
        if model.tab == .memory {
            let snapshot = model.snapshot
            if snapshot.takenAt == .distantPast { return (nil, "0 GB", "") }
            // With nothing in a worktree, how full the Mac's memory is.
            if snapshot.checkouts.isEmpty { return (snapshot.system.used, Format.bytes(snapshot.system.used), "of \(Format.capacity(snapshot.system.physical)) used") }
            return (snapshot.checkoutMemory, Format.bytes(snapshot.checkoutMemory), "in worktrees")
        }
        if let review = model.review, !review.wanted.isEmpty {
            return (review.bytes, Format.size(review.bytes), model.cleaning == nil ? "selected" : "left to move")
        }
        if isDiskEmpty, let volume = model.volume { return (volume.available, Format.disk(volume.available), "free") }
        let freeable = model.list.freeable
        return (model.disk == nil || (freeable == 0 && model.disk?.progress != nil) ? nil : freeable, Format.size(freeable), "in idle worktrees")
    }

    /// There's nothing to move to the Trash, so how much room the disk has is what's left to say.
    private var isDiskEmpty: Bool {
        guard let disk = model.disk, model.review == nil else { return false }
        return disk.progress == nil && model.list.finished.isEmpty && model.list.unfinished.isEmpty
    }

    private var about: String {
        if model.tab == .memory {
            let system = model.snapshot.system
            return "Of \(Format.capacity(system.physical))" + (system.swapUsed > 1 << 28 ? "\nmacOS has moved \(Format.bytes(system.swapUsed)) of memory to disk" : "")
        }
        if isDiskEmpty { return "" }
        return "The space you’d get back. Files they share with other folders, like pnpm’s store, don’t count."
    }

    /// What to know beside it: that memory is short, that a review leaves files behind, or how much
    /// room the disk has left.
    var aside: (text: String, isWarning: Bool, help: String)? {
        if model.tab == .memory { return model.snapshot.system.pressure.label.map { ($0, true, "") } }
        if let review = model.review, model.cleaning == nil, review.height > model.maxListHeight, let unsaved = DiskText.unsaved(review) {
            // The rows say it too, but in a long list they may be out of sight.
            return (unsaved, true, "Large files that git ignores. They stay in the Trash until you empty it.")
        }
        guard let volume = model.volume, !isDiskEmpty else { return nil }
        return ("\(Format.disk(volume.available)) free", volume.isLow, "Of \(Format.disk(volume.total))")
    }
}

/// Settings, updates and quitting: what's about Corral rather than the list.
private struct MoreMenu: View {
    @Environment(\.palette) private var palette
    let model: PanelModel

    var body: some View {
        IconButton(symbol: "ellipsis", help: "More", filled: true, size: Metrics.control) { model.opensMenu = .more }
            .background(Circle().fill(palette.shade))
            .keyRing(model.stop == .more)
            .popUpMenu(.more, model: model) {
                [
                    PopUpItem("Settings…", key: ",") { model.actions.openSettings() },
                    PopUpItem("Check for Updates") { model.actions.checkForUpdates() },
                    PopUpItem("Send Feedback…") { model.actions.sendFeedback() },
                    PopUpItem("Refresh", key: "r") { model.actions.refresh() },
                    .divider,
                    PopUpItem("Quit Corral", key: "q") { model.actions.quit() },
                ]
            }
    }
}

/// Memory or Disk. The light behind the one you're on slides across when you switch.
struct TabStrip: View {
    @Environment(\.palette) private var palette
    let model: PanelModel
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 0) {
            Tab(title: "Memory", selected: model.tab == .memory, help: "⌘1") { model.select(.memory) }
                .matchedGeometryEffect(id: PanelTab.memory, in: selection)
            Tab(title: "Disk", selected: model.tab == .disk, help: "⌘2") { model.select(.disk) }
                .matchedGeometryEffect(id: PanelTab.disk, in: selection)
        }
        .padding(2)
        .background { Capsule().fill(palette.selected).matchedGeometryEffect(id: model.tab, in: selection, isSource: false) }
        .background(Capsule().fill(palette.control))
        .background(Capsule().fill(palette.shade))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }

    private struct Tab: View {
        @Environment(\.palette) private var palette
        let title: String
        let selected: Bool
        let help: String
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected || hovering ? palette.text : palette.text2)
                    .padding(.horizontal, 12)
                    .frame(height: Metrics.control - 4)
                    .contentShape(Capsule())
            }
            .buttonStyle(Pressable())
            .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
            .help(help)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
        }
    }
}
