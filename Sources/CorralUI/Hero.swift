import CorralCore
import SwiftUI

/// The README's hero image: the panel open under Corral's menu bar icon, with the sun setting on
/// the desktop. CorralPreview renders it, and docs/hero.png is a copy.
public struct HeroScene: View {
    /// As wide as GitHub shows it, so its pixels stay sharp.
    public static let size = CGSize(width: 830, height: 720)

    let model: PanelModel

    public init(model: PanelModel) {
        self.model = model
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            Palette.dark.panel
            // No stars behind the menu bar.
            SkyView(
                sky: Sky(hour: .sunset, words: [CGRect(x: 0, y: 0, width: Self.size.width, height: MenuBarStrip.height + 4)]),
                stage: Stage(size: Self.size, pixel: 4, sun: CGPoint(x: 704, y: 548), scale: 3.4)
            )
            MenuBarStrip()
            PanelView(model: model)
                .fixedSize()
                .panelShadow(.black.opacity(0.45), radius: 30, y: 16)
                .padding(.top, MenuBarStrip.height + 7)
                .padding(.leading, (Self.size.width - Metrics.panelWidth) / 2)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .clipped()
        .environment(\.colorScheme, .dark)
    }
}

/// A macOS menu bar with Corral's icon, highlighted as when the panel is open, in its middle.
private struct MenuBarStrip: View {
    static let height: CGFloat = 30

    var body: some View {
        ZStack {
            HStack(spacing: 20) {
                Image(systemName: "apple.logo").font(.system(size: 15, weight: .medium))
                Text("Finder").font(.system(size: 13.5, weight: .bold))
                ForEach(["File", "Edit", "View", "Go"], id: \.self) { Text($0) }
                Spacer()
            }
            CorralGlyph()
                .frame(width: 18, height: 18)
                .frame(width: 30, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(0.22)))
            HStack(spacing: 18) {
                Spacer()
                ForEach(["speaker.wave.2", "wifi", "battery.75percent", "magnifyingglass", "switch.2"], id: \.self) { Image(systemName: $0) }
                Text("Fri Oct 16  9:41")
            }
        }
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.94))
        .padding(.horizontal, 14)
        .frame(width: HeroScene.size.width, height: Self.height)
        .background(.black.opacity(0.18))
    }
}

/// The menu bar icon: a ring of fence posts around a star.
struct CorralGlyph: View {
    var color: Color = .white

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let inset = side * 2.2 / 18
            let circumference = Double.pi * (side - inset * 2)
            let dash = circumference / 10 * 0.58
            ZStack {
                Circle()
                    .inset(by: inset)
                    .stroke(color, style: StrokeStyle(lineWidth: side * 1.5 / 18, lineCap: .round, dash: [dash, circumference / 10 - dash]))
                Star().fill(color).padding(side * 5.4 / 18)
            }
        }
    }
}

/// The four-point star in Corral's mark.
struct Star: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let (w, h) = (rect.width / 2, rect.height / 2)
        let waist: CGFloat = 0.16
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: c.y - h))
        path.addQuadCurve(to: CGPoint(x: c.x + w, y: c.y), control: CGPoint(x: c.x + w * waist, y: c.y - h * waist))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + h), control: CGPoint(x: c.x + w * waist, y: c.y + h * waist))
        path.addQuadCurve(to: CGPoint(x: c.x - w, y: c.y), control: CGPoint(x: c.x - w * waist, y: c.y + h * waist))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - h), control: CGPoint(x: c.x - w * waist, y: c.y - h * waist))
        path.closeSubpath()
        return path
    }
}

/// The disk image's window: drag Corral, on the left, onto Applications, on the right. Finder
/// draws the icons and their labels over this at `iconCenters`, in a 660 × 420 window.
public struct InstallerBackground: View {
    /// The picture. Its top 660 × 420 is what a Finder window shows on macOS 26; the last 20
    /// points carry on the background for windows with a shorter title bar.
    public static let size = CGSize(width: 660, height: 440)
    public static let visibleHeight: CGFloat = 420
    public static let iconCenters = (app: CGPoint(x: 180, y: 212), applications: CGPoint(x: 480, y: 212))

    public init() {}

    public var body: some View {
        let palette = Palette.dark
        ZStack {
            palette.panel
            // No stars between the words at the top.
            SkyView(
                sky: Sky(hour: .sunset, words: [CGRect(x: 180, y: 36, width: 300, height: 52)]),
                stage: Stage(size: Self.size, pixel: 2, sun: CGPoint(x: 330, y: 312), scale: 1.9)
            )

            Text("Drag Corral to Applications")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(palette.text)
                .position(x: Self.size.width / 2, y: 62)

            // From one icon to the other.
            Arrow()
                .stroke(palette.text, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 120, height: 14)
                .position(x: Self.size.width / 2, y: Self.iconCenters.app.y - 4)

            Text("If macOS blocks Corral, click Open Anyway in System Settings, under Privacy & Security")
                .font(.system(size: 12))
                .foregroundStyle(palette.text2)
                .position(x: Self.size.width / 2, y: Self.visibleHeight - 30)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .environment(\.colorScheme, .dark)
    }
}

private struct Arrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let y = rect.midY
        path.move(to: CGPoint(x: rect.minX, y: y))
        path.addLine(to: CGPoint(x: rect.maxX, y: y))
        path.move(to: CGPoint(x: rect.maxX - 7, y: y - 6))
        path.addLine(to: CGPoint(x: rect.maxX, y: y))
        path.addLine(to: CGPoint(x: rect.maxX - 7, y: y + 6))
        return path
    }
}
