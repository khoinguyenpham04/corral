import SwiftUI

/// The top of the Settings window: Corral's name under its sky. The window's buttons are over it.
public struct SettingsBanner: View {
    private static let height: CGFloat = 112
    /// Where the groups under it start.
    private static let inset: CGFloat = 20

    let width: CGFloat

    public init(width: CGFloat) { self.width = width }

    public var body: some View {
        Themed { Name() }
            .padding(.leading, Self.inset)
            .padding(.bottom, 16)
            .frame(width: width, height: Self.height, alignment: .bottomLeading)
            .background {
                // No stars behind the window's buttons or the name.
                SkyView(
                    sky: Sky(hour: .sunset, words: [CGRect(x: 0, y: 0, width: 80, height: 34), CGRect(x: 0, y: 60, width: 120, height: 40)]),
                    stage: Stage(size: CGSize(width: width, height: Self.height), pixel: 2, sun: CGPoint(x: width - 110, y: 70), scale: 1.1, fades: true)
                )
            }
    }

    private struct Name: View {
        @Environment(\.palette) private var palette

        var body: some View {
            HStack(spacing: 9) {
                Star().fill(palette.ember).frame(width: 13, height: 13)
                Text("Corral").font(Typeface.wordmark(24)).foregroundStyle(palette.text)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
}
