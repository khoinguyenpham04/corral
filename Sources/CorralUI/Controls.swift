import AppKit
import CorralCore
import SwiftUI

// MARK: Buttons

/// Corral's buttons, all capsules without borders: ember for the one thing a view is for, coral
/// for what can't be undone once it's asking a second time, and a quiet fill for the rest.
struct CapsuleStyle: ButtonStyle {
    enum Kind: Equatable {
        case primary, danger
        /// Its words in another colour than the text's, like coral for Stop.
        case quiet(Color?)

        static let quiet = Kind.quiet(nil)
    }

    var kind: Kind = .quiet
    var small = false
    /// As wide as the room it's given, instead of its words.
    var fills = false

    func makeBody(configuration: Configuration) -> some View {
        CapsuleBody(configuration: configuration, kind: kind, small: small, fills: fills)
    }
}

private struct CapsuleBody: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.opening) private var opening
    let configuration: ButtonStyleConfiguration
    let kind: CapsuleStyle.Kind
    let small: Bool
    let fills: Bool
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(small ? Typeface.detail.weight(.medium) : Typeface.button)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(foreground)
            .padding(.horizontal, small ? 10 : EveningFill.end)
            .frame(maxWidth: fills ? .infinity : nil)
            .frame(height: small ? Metrics.smallControl : Metrics.control)
            .background {
                fill
                // The same again under the pointer, so light and dark both answer.
                Capsule().fill(kind == .primary || kind == .danger ? Color.white.opacity(0.12) : palette.hover).opacity(hovering ? 1 : 0)
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .onHover { inside in withAnimation(Motion.hover) { hovering = inside && isEnabled } }
            .onChange(of: opening) { hovering = false }
    }

    // One that can't be pressed right now is grey, whatever it is otherwise: what it says, like how
    // far a check has got, still has to be read.
    private var foreground: Color {
        guard isEnabled else { return palette.text3 }
        return switch kind {
        case .primary, .danger: palette.onFill
        case let .quiet(tint): tint ?? palette.text
        }
    }

    @ViewBuilder private var fill: some View {
        switch kind {
        case .primary where isEnabled: EveningFill().clipShape(Capsule())
        case .danger where isEnabled: Capsule().fill(palette.coralFill)
        default: Capsule().fill(palette.control)
        }
    }
}

/// Buttons side by side, all of one width: the widest one's, or in the footer a share of the whole
/// line. One on its own in the footer keeps its size, on the right.
struct ButtonRow: Layout {
    var isFooter = false
    private let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let needed = CGFloat(sizes.count) * ((sizes.map(\.width).max() ?? 0) + spacing) - spacing
        return CGSize(width: isFooter ? max(needed, proposal.width ?? 0) : max(needed, 0), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if isFooter, subviews.count == 1 {
            subviews[0].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
            return
        }
        let width = (bounds.width + spacing) / CGFloat(max(1, subviews.count)) - spacing
        for (index, button) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (width + spacing)
            button.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: nil))
        }
    }
}

/// Words that change while a button works, in the room of the longest, so it keeps its size.
struct SteadyLabel: View {
    let text: String
    let longest: String

    var body: some View {
        ZStack {
            Text(longest).hidden()
            Text(text)
        }
    }
}

/// A button's words, and the size they're about.
struct CapsuleLabel: View {
    var symbol: String?
    let title: String
    var amount: String?

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10)) }
            Text(title)
            if let amount { Text(amount).fontWeight(.regular) }
        }
    }
}

/// Stopping takes two clicks: the first turns the button coral and asks, the second acts. It
/// keeps its size, so nothing beside it moves. Only one asks at a time, and it stops asking after
/// a few seconds, when the pointer leaves its row, or when the panel closes.
struct TwoClickCapsule: View {
    @Environment(\.palette) private var palette
    let id: String
    let model: PanelModel
    let title: String
    var amount: String?
    var small = false
    var fills = false
    let help: String
    let armedHelp: String
    let action: () -> Void

    var body: some View {
        let armed = model.armed == id
        Button {
            if armed {
                model.disarm()
                action()
            } else {
                model.arm(id)
            }
        } label: {
            ZStack {
                CapsuleLabel(title: title, amount: amount).opacity(armed ? 0 : 1)
                CapsuleLabel(title: title + "?", amount: amount).opacity(armed ? 1 : 0)
            }
        }
        .buttonStyle(CapsuleStyle(kind: armed ? .danger : .quiet(palette.coral), small: small, fills: fills))
        .help(armed ? armedHelp : help)
        .accessibilityLabel(armed ? title + "?" : title)
        .animation(Motion.swap, value: armed)
    }
}

/// An icon that does something, in a circle that fills under the pointer, or always when it's
/// there to be noticed.
struct IconButton: View {
    @Environment(\.palette) private var palette
    @Environment(\.opening) private var opening
    let symbol: String
    let help: String
    var filled = false
    /// Its colour, when that says something.
    var tint: Color?
    var size = Metrics.smallControl
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size < Metrics.control ? 10 : 11.5, weight: .semibold))
                .foregroundStyle(tint ?? (hovering ? palette.text : palette.text2))
                .frame(width: size, height: size)
                .background {
                    Circle().fill(filled || hovering ? palette.control : .clear)
                    // One that's always filled fills once more under the pointer, like a capsule.
                    Circle().fill(palette.hover).opacity(filled && hovering ? 1 : 0)
                }
                .contentShape(Circle())
        }
        .buttonStyle(Pressable())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .onChange(of: opening) { hovering = false }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// How many agents in a worktree are idle enough to sleep. Click to put them to sleep.
struct MoonButton: View {
    @Environment(\.palette) private var palette
    let count: Int
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "moon.fill").font(.system(size: 9)).foregroundStyle(palette.moon)
                Text(count.formatted()).monospacedDigit()
            }
        }
        .buttonStyle(CapsuleStyle(small: true))
        .help(help)
        .accessibilityLabel("Put \(DiskText.count(count, "idle agent", "idle agents")) to sleep")
    }
}

/// Words that do something, where a capsule would weigh too much.
struct TextButton: View {
    @Environment(\.palette) private var palette
    @Environment(\.opening) private var opening
    let title: String
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typeface.detail)
                .foregroundStyle(hovering ? palette.text : palette.text2)
                .lineLimit(1)
                .fixedSize()
                // Room around the words, so a near miss still lands.
                .padding(6)
                .contentShape(Rectangle())
                .padding(-6)
        }
        .buttonStyle(Pressable())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .onChange(of: opening) { hovering = false }
    }
}

/// Words that open the browser, underlined so they read as a link before the pointer is there.
struct WebLink: View {
    @Environment(\.palette) private var palette
    @Environment(\.opening) private var opening
    let title: String
    var font = Typeface.detail
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            Text(verbatim: title)
                .font(font)
                .underline(true, pattern: hovering ? .solid : .dot, color: hovering ? palette.text : palette.text3)
                .foregroundStyle(hovering ? palette.text : palette.text2)
                .lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressable())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .onChange(of: opening) { hovering = false }
        .linkCursor()
    }
}

/// A port, which opens what listens on it.
struct PortLink: View {
    let port: Int
    let open: () -> Void

    var body: some View {
        WebLink(title: ":\(port)", font: Typeface.port, open: open)
            .help("Open localhost:" + String(port))
            .accessibilityLabel("Open localhost port " + String(port))
    }
}

/// A press dims what's pressed, the same for every button without a fill of its own.
struct Pressable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: What starts a row

/// A row's checkbox: ember and ticked, or an empty box.
struct CheckMark: View {
    @Environment(\.palette) private var palette
    let on: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            shape.fill(palette.ember).opacity(on ? 1 : 0)
            shape.strokeBorder(palette.text3, lineWidth: 1.2).opacity(on ? 0 : 1)
            Image(systemName: "checkmark")
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(palette.onFill)
                .opacity(on ? 1 : 0)
        }
        .frame(width: Metrics.lead, height: Metrics.lead)
    }
}

/// Points right, and down once what it stands before is open. Pointing right it's half as wide,
/// so it moves over to keep to one edge both ways.
struct Chevron: View {
    @Environment(\.palette) private var palette
    let open: Bool
    var edge = HorizontalEdge.leading

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(palette.text3)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: 8, height: 8)
            .offset(x: open ? 0 : edge == .leading ? -2 : 2)
    }
}

// MARK: Pointer

extension View {
    /// The pointing hand, over a port or anything else that opens a link.
    func linkCursor() -> some View { modifier(LinkCursor()) }
}

private struct LinkCursor: ViewModifier {
    @Environment(\.opening) private var opening
    @State private var pushed = false

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(.link)
        } else {
            content
                .onChange(of: opening) {
                    if pushed {
                        NSCursor.pop()
                        pushed = false
                    }
                }
                .onHover { inside in
                    if inside, !pushed {
                        NSCursor.pointingHand.push()
                        pushed = true
                    } else if !inside, pushed {
                        NSCursor.pop()
                        pushed = false
                    }
                }
                .onDisappear {
                    if pushed {
                        NSCursor.pop()
                        pushed = false
                    }
                }
        }
    }
}
