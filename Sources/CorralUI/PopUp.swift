import AppKit
import SwiftUI

/// One line of a pop-up menu.
@MainActor
struct PopUpItem {
    let title: String
    var checked = false
    var key = ""
    let action: (@MainActor () -> Void)?

    init(_ title: String, checked: Bool = false, key: String = "", action: @escaping @MainActor () -> Void) {
        self.title = title
        self.checked = checked
        self.key = key
        self.action = action
    }

    private init() {
        title = ""
        action = nil
    }

    static let divider = PopUpItem()
}

extension View {
    /// A menu that opens under this view when `model.opensMenu` says so, from a click or a key.
    /// SwiftUI's own menus only open for the pointer.
    func popUpMenu(_ stop: DiskStop, model: PanelModel, items: @escaping @MainActor () -> [PopUpItem]) -> some View {
        background {
            if model.scrolls { PopUpAnchor(isOpen: model.opensMenu == stop, items: items) { model.opensMenu = nil } }
        }
    }

    /// Help that's put together only while the pointer is over the view, since a long list has
    /// far more of it than anyone reads.
    @ViewBuilder func lazyHelp(_ hovering: Bool, _ text: () -> String) -> some View {
        help(hovering ? text() : "")
    }

    /// Where the keyboard is, around a button.
    func keyRing(_ shows: Bool) -> some View {
        overlay { if shows { KeyRing(radius: Metrics.control / 2) } }
    }
}

struct KeyRing: View {
    @Environment(\.palette) private var palette
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(palette.text.opacity(0.75), lineWidth: 1.5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct PopUpAnchor: NSViewRepresentable {
    let isOpen: Bool
    let items: @MainActor () -> [PopUpItem]
    let opened: @MainActor () -> Void

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard isOpen else { return }
        // After this update: the menu runs its own event loop until it closes.
        Task { @MainActor in
            opened()
            guard view.window != nil else { return }
            let menu = NSMenu()
            for item in items() {
                guard let action = item.action else {
                    menu.addItem(.separator())
                    continue
                }
                let entry = ActionItem(item.title, key: item.key, action)
                entry.state = item.checked ? .on : .off
                menu.addItem(entry)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4), in: view)
        }
    }
}

private final class ActionItem: NSMenuItem {
    private let perform: @MainActor () -> Void

    init(_ title: String, key: String, _ perform: @escaping @MainActor () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc @MainActor private func run() { perform() }
}
