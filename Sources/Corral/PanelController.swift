import AppKit
import CorralUI
import SwiftUI

/// A borderless, non-activating panel under the menu bar item. It's as tall as the screen and
/// transparent below the panel, so the SwiftUI content can grow and animate without the window
/// resizing; clicks on the transparent part fall through to whatever is underneath.
final class FloatingPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PanelController {
    private let panel = FloatingPanel()
    private let model: PanelModel
    private var monitors: [Any] = []
    private var closing = ClosingPress()
    private(set) var isVisible = false
    var onVisibilityChange: (Bool) -> Void = { _ in }
    var onShortcut: (String) -> Void = { _ in }

    init(model: PanelModel) {
        self.model = model
        let host = NSHostingView(rootView: PanelHost(model: model, dismiss: {}))
        host.sizingOptions = []
        panel.contentView = host
        host.rootView = PanelHost(model: model) { [weak self] in self?.hide() }
    }

    /// Whether the click on the icon that just ended closed the panel as it began.
    func closedByThisClick() -> Bool { closing.began(NSEvent.mouseLocation, time: ProcessInfo.processInfo.systemUptime) }

    /// Shows the panel under `button`, or at the top right of the screen with the mouse when the
    /// menu bar had no room for the button.
    func show(below button: NSStatusBarButton?) {
        let anchor = button.flatMap { button -> NSRect? in
            guard let window = button.window else { return nil }
            return window.convertToScreen(button.convert(button.bounds, to: nil))
        }
        let mouse = NSEvent.mouseLocation
        let screen = button?.window?.screen
            ?? NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let pad = PanelHost.shadowPadding
        let width = Metrics.panelWidth + pad * 2
        let height = visible.height + pad - 6
        var x = (anchor?.midX ?? visible.maxX - Metrics.panelWidth / 2 - 10) - width / 2
        x = min(max(x, visible.minX - pad + 6), visible.maxX - width + pad - 6)
        let top = visible.maxY + pad - 6
        panel.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: false)

        model.maxListHeight = max(240, visible.height - 300)
        // Tell the store first, so the latest sample is in place before the panel draws.
        isVisible = true
        onVisibilityChange(true)
        model.openCount += 1
        model.isShown = true
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.makeKey()
        // Nothing has the keyboard until a key or a click puts it somewhere.
        panel.makeFirstResponder(nil)
        installMonitors()
    }

    /// Fades out quickly, the way menus close. Opening it again mid-fade cancels the fade.
    func hide() {
        guard isVisible else { return }
        isVisible = false
        removeMonitors()
        onVisibilityChange(false)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.panel.orderOut(nil)
                self.model.isShown = false
            }
        }
    }

    private func installMonitors() {
        removeMonitors()
        // Clicks in other apps (and on the transparent part of this window) close the panel.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closing.note(at: NSEvent.mouseLocation, time: ProcessInfo.processInfo.systemUptime)
                self?.hide()
            }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isVisible else { return false }
                return self.handle(event)
            }
            return handled ? nil : event
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.model.pointerUsed() }
            return event
        }) {
            monitors.append(monitor)
        }
    }

    /// Keys go to the Disk tab first, which knows whether the search field has the keyboard,
    /// then to the panel's own shortcuts.
    private func handle(_ event: NSEvent) -> Bool {
        // A menu or an alert of Corral's has its own keys.
        guard event.window === panel else { return false }
        let editor = panel.firstResponder as? NSTextView
        let command = event.modifierFlags.contains(.command)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // In the middle of composing Japanese or Chinese, every key is the input method's.
        if let editor, editor.hasMarkedText() { return false }

        // A key held down moves the cursor and edits the search, and does nothing else: its
        // repeats would answer the question the first press asked.
        if event.isARepeat, !command, let pressed = Self.key(event), ![.up, .down, .left, .right, .tab, .backTab].contains(pressed) {
            return editor == nil || ![.space, .delete].contains(pressed)
        }
        if !command, let pressed = Self.key(event) {
            if model.press(pressed, typing: editor != nil) { return true }
            guard pressed == .escape else { return false }
            hide()
            return true
        }
        guard command else { return false }
        if key == "f" { return model.press(.find) }
        // There's no Edit menu to give the search field these.
        if let editor, let action = Self.editing[key] { return NSApp.sendAction(action, to: editor, from: nil) }
        if [",", "r", "q", "h", "z", "1", "2"].contains(key) {
            if !event.isARepeat { onShortcut(key) }
            return true
        }
        return false
    }

    private static let editing: [String: Selector] = [
        "a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)), "v": #selector(NSText.paste(_:)), "x": #selector(NSText.cut(_:)),
    ]

    private static func key(_ event: NSEvent) -> PanelKey? {
        switch event.keyCode {
        case 53: .escape
        case 126: .up
        case 125: .down
        case 123: .left
        case 124: .right
        case 49: .space
        case 36, 76: .enter
        case 48: event.modifierFlags.contains(.shift) ? .backTab : .tab
        case 51, 117: .delete
        default: nil
        }
    }

    private func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
    }
}
