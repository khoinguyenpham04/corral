import AppKit
import CorralCore
import SwiftUI

/// Under the row of a worktree that can't be moved, once it's open: why it stays, and what to do
/// about it. What Corral can do itself comes first.
struct DiskHelp: View {
    enum Way: Hashable {
        case fix(WorktreeFix)
        case terminal
        /// Something there to see.
        case finder(String)

        var title: String {
            switch self {
            case .fix(.branch): "Create branch"
            case .fix(.unlock): "Unlock"
            case .fix(.check): "Check again"
            case .terminal: "Open in Terminal"
            case .finder: "Show in Finder"
            }
        }
    }

    @Environment(\.palette) private var palette
    let item: IdleWorktree
    /// The button the keyboard is on.
    let choice: Int?
    let height: CGFloat
    let model: PanelModel

    var body: some View {
        let ways = Self.ways(item, canAct: model.canAct)
        VStack(alignment: .leading, spacing: Self.gap) {
            Text(Self.text(item)).font(Typeface.detail).foregroundStyle(palette.text2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                ForEach(Array(ways.enumerated()), id: \.element) { index, way in
                    Button(way.title) { model.take(way, for: item) }
                        .buttonStyle(CapsuleStyle(small: true))
                        .disabled(index == 0 && model.fixing.contains(item.id))
                        .keyRing(choice.map { min($0, ways.count - 1) } == index)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .padding(.leading, Metrics.inset + Metrics.textInset)
        .padding(.trailing, Metrics.inset)
        .transition(Motion.reveal)
    }

    /// What keeps it: the first thing, which is what its row says too.
    nonisolated private static func text(_ item: IdleWorktree) -> String { item.holds.first(where: \.keepsIt)?.reason ?? "" }

    static func ways(_ item: IdleWorktree, canAct: Bool) -> [Way] {
        let hold = item.holds.first(where: \.keepsIt)
        var place = item.worktree.path
        if case let .nested(path) = hold { place = path }
        return (canAct ? hold?.fix.map { [.fix($0)] } ?? [] : []) + [.terminal, .finder(place)]
    }

    nonisolated private static let gap: CGFloat = 8

    /// Known before it's drawn, like every line's in the list.
    nonisolated static func height(_ item: IdleWorktree) -> CGFloat {
        let width = Metrics.panelWidth - 2 * Metrics.inset - Metrics.textInset
        let drawn = (text(item) as NSString).boundingRect(
            with: NSSize(width: width, height: 1000), options: .usesLineFragmentOrigin, attributes: [.font: NSFont.systemFont(ofSize: 11.5)]
        )
        return drawn.height.rounded(.up) + gap + Metrics.smallControl + 12
    }
}
