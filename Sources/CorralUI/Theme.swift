import AppKit
import CorralCore
import SwiftUI

/// Ink neutrals, and colours that each mean one thing: ember is what you can do, coral is what
/// can't be undone or was left running, mango is what needs you, and moon is what can sleep. In
/// an open worktree, mango is also for servers and `build` for builds.
public struct Palette: Sendable {
    public let panel: Color
    /// Behind a row under the pointer, and behind a notice.
    public let hover: Color
    /// Behind a control: a button, the search field, the tabs.
    public let control: Color
    /// Under a control that's over the sky, so its words stay easy to read.
    public let shade: Color
    /// The tab that's on.
    public let selected: Color
    public let line: Color
    public let text: Color
    public let text2: Color
    /// Chevrons, prompts and what can't be used right now.
    public let text3: Color
    public let ember: Color
    public let coral: Color
    /// Coral as a button's fill, under white text.
    public let coralFill: Color
    public let mango: Color
    /// Agents that can sleep, and the button that puts them to.
    public let moon: Color
    public let build: Color
    public let onFill: Color

    public static let dark = Palette(
        panel: Color(hex: 0x141414),
        hover: Color.white.opacity(0.05),
        control: Color.white.opacity(0.09),
        shade: Color(hex: 0x141414, opacity: 0.6),
        selected: Color(hex: 0x3A3A3A),
        line: Color.white.opacity(0.10),
        text: Color(hex: 0xF4F4F4),
        text2: Color(hex: 0xA3A3A3),
        text3: Color(hex: 0x808080),
        ember: Color(hex: 0xFF5214),
        coral: Color(hex: 0xFF6967),
        coralFill: Color(hex: 0xEF4F4C),
        mango: Color(hex: 0xFFB834),
        moon: Color(hex: 0x97B9FF),
        build: Color(hex: 0xBD7AFF),
        onFill: .white
    )

    public static let light = Palette(
        panel: Color(hex: 0xFFFFFF),
        hover: Color.black.opacity(0.04),
        control: Color.black.opacity(0.06),
        shade: Color(hex: 0xFFFFFF, opacity: 0.6),
        selected: Color(hex: 0xFFFFFF),
        line: Color.black.opacity(0.10),
        text: Color(hex: 0x141414),
        text2: Color(hex: 0x5C5C5C),
        text3: Color(hex: 0x757575),
        ember: Color(hex: 0xF5490C),
        coral: Color(hex: 0xD0312D),
        coralFill: Color(hex: 0xE5413E),
        mango: Color(hex: 0x8F5500),
        moon: Color(hex: 0x3F6BE8),
        build: Color(hex: 0x8B45D6),
        onFill: .white
    )
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette.dark
}

extension EnvironmentValues {
    public var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// Picks the palette for the current appearance.
public struct Themed<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content.environment(\.palette, scheme == .dark ? .dark : .light)
    }
}

/// The type system: SF Pro for everything people read, New York italic for the wordmark, and
/// SF Mono only for what a machine reads, like a port.
public enum Typeface {
    public static func wordmark(_ size: CGFloat = 21) -> Font { .system(size: size, weight: .regular, design: .serif).italic() }
    public static let figure = Font.system(size: 40, weight: .light).monospacedDigit()
    /// The unit after the figure, and what the figure is of.
    static let unit = Font.system(size: 15)
    static let heading = Font.system(size: 13, weight: .semibold)
    public static let title = Font.system(size: 13, weight: .medium)
    static let body = Font.system(size: 12.5)
    /// A row's second line.
    static let detail = Font.system(size: 11.5)
    static let value = Font.system(size: 12.5).monospacedDigit()
    static let port = Font.system(size: 11, design: .monospaced)
    static let button = Font.system(size: 12, weight: .semibold).monospacedDigit()

    /// How far into its box a character's ink starts. Type as big as the figure moves left by it, so
    /// its ink is on the line that small type starts on.
    static func bearing(_ character: Character, _ font: NSFont) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(character), attributes: [.font: font]))
        return CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).minX
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat { NSAttributedString(string: text, attributes: [.font: font]).size().width }

    static func figureBearing(_ figure: String) -> CGFloat {
        figure.first.map { bearing($0, .monospacedDigitSystemFont(ofSize: 40, weight: .light)) } ?? 0
    }
}

/// The panel's lines, measured from its edge. Everything starts on `inset` or `inset + textInset`
/// and ends on `inset` from the other side.
public enum Metrics {
    public static let panelWidth: CGFloat = 384
    public static let corner: CGFloat = 18
    /// The left line, for headings, checkboxes and buttons, and the right line, for sizes and
    /// buttons: 18 from either edge.
    static let inset: CGFloat = 18
    /// How far a row's fill stays from the panel's edge.
    static let gutter: CGFloat = 8
    /// A row's checkbox or chevron.
    static let lead: CGFloat = 14
    /// From the left line to where names start, past the checkbox or chevron: 40 from the edge.
    static let textInset: CGFloat = 22
    /// An app's icon inside an open row.
    static let icon: CGFloat = 16
    /// The column sizes end in. What's beside it, a button or a slot for one, ends before it.
    static let value: CGFloat = 64
    /// A row's two lines, and the height they give it.
    static let titleLine: CGFloat = 16
    static let detailLine: CGFloat = 14
    static let row: CGFloat = 44
    static let singleRow: CGFloat = 32
    /// A group's name over its rows.
    static let heading: CGFloat = 28
    /// Something inside an open row.
    static let item: CGFloat = 28
    /// Buttons, tabs and the search field, and the same inside a row.
    static let control: CGFloat = 28
    static let smallControl: CGFloat = 22
}

/// How the panel moves, in one place. Whatever moves space around moves on one spring, so
/// things that move together land together; content fades in after its space starts to open
/// and fades out before its space closes. With Reduce Motion on, everything is a short fade.
@MainActor
public enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Rows opening and closing, tabs, rows coming and going, and the panel's height.
    public static var layout: Animation {
        reduced ? .easeOut(duration: 0.16) : .spring(response: 0.28, dampingFraction: 0.9)
    }
    /// A control changing what it says, like Stop arming or a toast taking the footer.
    public static var swap: Animation {
        reduced ? .easeOut(duration: 0.12) : .spring(response: 0.22, dampingFraction: 0.92)
    }
    /// What's under the pointer.
    static let hover = Animation.easeOut(duration: 0.12)
    /// Numbers following a new sample. The same spring as `layout`, so rows that come or go land
    /// together with the list's height around them.
    public static var data: Animation { layout }

    /// What opens under a row: it fades in and settles a few points as the space opens up.
    /// Closing is `Fold`'s: the content fades fast, then the space folds away on `layout`.
    static var reveal: AnyTransition {
        .asymmetric(
            insertion: (reduced ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .offset(y: -4)))
                .animation(.easeOut(duration: 0.18).delay(0.04)),
            removal: AnyTransition.opacity.animation(.easeOut(duration: 0.08))
        )
    }
    /// A page takes another's place: it fades in from its side, and the old one goes at once.
    /// Each starts at its own top, so fading one out would show it jump there first.
    static func page(from edge: HorizontalEdge) -> AnyTransition {
        .asymmetric(
            insertion: (reduced ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .offset(x: edge == .leading ? -14 : 14)))
                .animation(.easeOut(duration: 0.2)),
            removal: .identity
        )
    }
    /// A toast rises into the footer, and the footer's buttons fade back when it goes.
    static var rise: AnyTransition {
        .asymmetric(
            insertion: reduced ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .offset(y: 8)),
            removal: reduced ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .offset(y: -4))
        )
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}
