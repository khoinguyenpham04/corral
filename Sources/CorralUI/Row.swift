import CorralCore
import SwiftUI

/// A row on the panel's lines. All of it is clickable, and it fills under the pointer when a
/// click does something.
struct Row<Content: View>: View {
    @Environment(\.palette) private var palette
    @Environment(\.opening) private var opening
    var height = Metrics.row
    var action: (() -> Void)?
    /// The pointer left.
    var exit: () -> Void = {}
    @ViewBuilder let content: (_ hovering: Bool) -> Content
    @State private var hovering = false

    var body: some View {
        content(hovering)
            .padding(.horizontal, Metrics.inset - Metrics.gutter)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.hover).opacity(hovering && action != nil ? 1 : 0))
            .contentShape(Rectangle())
            .onHover { inside in
                withAnimation(Motion.hover) { hovering = inside }
                if !inside { exit() }
            }
            .onChange(of: opening) { hovering = false }
            .onTapGesture { action?() }
            .padding(.horizontal, Metrics.gutter)
    }
}

/// A row's text in two lines: a name and its value, then what says more about each. When there
/// isn't room, the left gives way to the right.
struct RowLines<Title: View, Value: View, Detail: View, Note: View>: View {
    @ViewBuilder let title: () -> Title
    @ViewBuilder let value: () -> Value
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let note: () -> Note

    var body: some View {
        VStack(spacing: 2) {
            line(title(), value()).frame(height: Metrics.titleLine)
            line(detail(), note()).font(Typeface.detail).frame(height: Metrics.detailLine)
        }
        .lineLimit(1)
    }

    private func line(_ left: some View, _ right: some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            left.frame(maxWidth: .infinity, alignment: .leading)
            right.fixedSize()
        }
    }
}

/// A group's name on the left line, and at most one thing to do on the right one.
struct Heading: View {
    @Environment(\.palette) private var palette
    let title: String
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(Typeface.heading).foregroundStyle(palette.text).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let actionTitle { TextButton(actionTitle, action: action).accessibilityLabel("\(actionTitle), \(title)") }
        }
        .padding(.horizontal, Metrics.inset)
        .frame(height: Metrics.heading)
    }
}

/// A group that opens in place: a chevron, its name and what it adds up to.
struct FoldRow: View {
    @Environment(\.palette) private var palette
    let title: String
    var bytes: UInt64?
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        Row(height: Metrics.singleRow, action: toggle) { _ in
            HStack(spacing: 0) {
                Chevron(open: open).frame(width: Metrics.textInset, alignment: .leading)
                Text(title).font(Typeface.title).foregroundStyle(palette.text)
                Spacer(minLength: 8)
                if let bytes { Bytes(bytes) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits([.isButton, .isHeader])
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .accessibilityAction(.default, toggle)
    }
}

/// "Show 12 more", under a list that's cut short, and "Show fewer" once it isn't.
struct ShowMore: View {
    @Environment(\.palette) private var palette
    let count: Int
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        Row(height: Metrics.singleRow, action: toggle) { _ in
            Text(open ? "Show fewer" : "Show \(count.formatted()) more")
                .font(Typeface.detail)
                .foregroundStyle(palette.text2)
                .padding(.leading, Metrics.textInset)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, toggle)
    }
}

/// How much memory something uses, or what files take, which rolls to its next value.
struct Bytes: View {
    @Environment(\.palette) private var palette
    let bytes: UInt64
    let text: String
    let quiet: Bool

    init(_ memory: UInt64, quiet: Bool = false) {
        bytes = memory
        text = Format.bytes(memory)
        self.quiet = quiet
    }

    init(onDisk size: UInt64) {
        bytes = size
        text = Format.size(size)
        quiet = false
    }

    var body: some View {
        Text(text)
            .font(Typeface.value)
            .foregroundStyle(quiet ? palette.text2 : palette.text)
            .lineLimit(1)
            .contentTransition(.numericText(value: Double(bytes)))
    }
}

/// One thing inside an open row: its icon, its name, how it's doing, a slot for a button that
/// comes and goes, and what ends it. Nothing in it moves when the button does.
struct ItemRow<Icon: View, Status: View, Act: View, Trailing: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    /// Its button is asking for a second click, over where the status was.
    var asks = false
    var exit: () -> Void = {}
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let status: () -> Status
    @ViewBuilder let act: (_ hovering: Bool) -> Act
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        Row(height: Metrics.item, exit: exit) { hovering in
            HStack(spacing: 0) {
                icon().padding(.leading, Metrics.textInset)
                Text(title).font(Typeface.body).foregroundStyle(palette.text).lineLimit(1).padding(.leading, 8)
                Spacer(minLength: 8)
                status().font(Typeface.detail).foregroundStyle(palette.text2).lineLimit(1).fixedSize().opacity(asks ? 0 : 1)
                Color.clear
                    .frame(width: Metrics.smallControl, height: Metrics.smallControl)
                    .overlay(alignment: .trailing) { act(hovering) }
                    .padding(.leading, 6)
                trailing().frame(width: Metrics.value, alignment: .trailing)
            }
        }
    }
}

/// A grey bar where words or a number will be.
struct SkeletonBar: View {
    @Environment(\.palette) private var palette
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: min(4, height / 3)).fill(palette.control).frame(width: width, height: height)
    }
}

/// Grey bars where the rows will be, under a heading's if they'll have one, while Corral looks
/// for the first time.
struct SkeletonRows: View {
    var hasHeading = false
    /// How wide each row's name is.
    private static let names: [CGFloat] = [132, 96, 168, 112, 148, 84]

    var body: some View {
        VStack(spacing: 0) {
            if hasHeading {
                SkeletonBar(width: 56, height: 9)
                    .frame(maxWidth: .infinity, minHeight: Metrics.heading, alignment: .leading)
                    .padding(.horizontal, Metrics.inset)
            }
            ForEach(Self.names, id: \.self) { width in
                Row { _ in
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBar(width: width, height: 9)
                            SkeletonBar(width: 56, height: 7)
                        }
                        Spacer(minLength: 8)
                        SkeletonBar(width: 42, height: 9).frame(height: 24, alignment: .top)
                    }
                    .padding(.leading, Metrics.textInset)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

/// One line where a list would be.
struct EmptyLine: View {
    @Environment(\.palette) private var palette
    let text: String

    var body: some View {
        Text(text)
            .font(Typeface.body)
            .foregroundStyle(palette.text2)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.inset)
            .padding(.vertical, 20)
    }
}
