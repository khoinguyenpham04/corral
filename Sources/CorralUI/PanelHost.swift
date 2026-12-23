import SwiftUI

/// The panel as it sits in its window: a soft shadow around it, a quick settle when it opens,
/// and a click anywhere outside it dismisses.
public struct PanelHost: View {
    public static let shadowPadding: CGFloat = 28

    let model: PanelModel
    let dismiss: () -> Void
    @State private var appeared = false

    public init(model: PanelModel, dismiss: @escaping () -> Void) {
        self.model = model
        self.dismiss = dismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            PanelView(model: model)
                .panelShadow(.black.opacity(0.42), radius: 26, y: 14)
                // It grows as one piece. Without this, SwiftUI draws all that's in it again.
                .geometryGroup()
                .scaleEffect(appeared ? 1 : 0.975, anchor: .top)
                .opacity(appeared ? 1 : 0)
                .padding(PanelHost.shadowPadding)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture { dismiss() }
        }
        .onChange(of: model.openCount, initial: true) {
            appeared = false
            withAnimation(.spring(response: 0.26, dampingFraction: 0.9)) { appeared = true }
        }
    }
}

extension View {
    /// The panel's shadow, thrown by its outline: thrown by what's in it, it would be drawn again
    /// every time the sky moves.
    public func panelShadow(_ color: Color, radius: CGFloat, y: CGFloat) -> some View {
        background { RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous).inset(by: 1).fill(.black).shadow(color: color, radius: radius, y: y) }
    }
}

/// The press outside the panel that closed it. Macs draw the menu bar in a process of its own, so
/// pressing Corral's icon is one too, and letting go is the click that would open the panel again.
/// It's told by its place, which holds on every screen the icon is on.
public struct ClosingPress: Sendable {
    private var press: (place: CGPoint, time: TimeInterval)?

    public init() {}

    public mutating func note(at place: CGPoint, time: TimeInterval) { press = (place, time) }

    /// Whether a click on the icon that ends here and now began by closing the panel. Yes at most
    /// once for each press.
    public mutating func began(_ place: CGPoint, time: TimeInterval) -> Bool {
        defer { press = nil }
        guard let press else { return false }
        return hypot(press.place.x - place.x, press.place.y - place.y) < 12 && time - press.time < 5
    }
}
