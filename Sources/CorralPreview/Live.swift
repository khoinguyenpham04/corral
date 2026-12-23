// `corral-preview --live [folder]` drives the Disk tab in a real window, off screen, with real
// clicks, typing and scrolling: what plain functions can't show. With a folder, it leaves a
// picture of each step there. Exits 1 if anything isn't as it should be, 2 if a step couldn't be
// checked: with the screen locked, macOS gives tap gestures no clicks.
import AppKit
import CorralCore
import CorralUI
import SwiftUI

@MainActor
func runLive(directory: URL?) -> Int32 {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let suite = "io.github.khoinguyenpham04.corral.live"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let now = Date()
    let model = PanelModel(settings: CorralSettings(defaults: defaults), now: now)
    model.tab = .disk
    model.maxListHeight = 700
    model.disk = PreviewData.disk(count: 400, now: now)
    model.savedCopies = PreviewData.savedCopies(now: now)
    model.volume = VolumeSpace(available: 61 << 30, total: 994 << 30, device: 1)
    model.actions.review = { items in model.open(CleanUpReview(rows: items.map { CleanUpReview.Row(item: $0) })) }
    model.actions.cancelReview = { model.closeReview() }
    var agreed = 0
    model.actions.cleanUp = { agreed += 1 }

    var failed = 0
    func expect(_ condition: Bool, _ what: String) {
        print("\(condition ? "✓" : "✗") \(what)")
        if !condition { failed += 1 }
    }
    let window = panelWindow(model)
    func spin(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.02))) }
    }
    func picture(_ name: String) {
        guard let directory, let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("live-\(name).png"))
    }
    func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let found = view as? T { return found }
        return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }
    /// A click at a point from the window's top left.
    func click(_ x: CGFloat, _ y: CGFloat, count: Int = 1, in window: NSWindow = window) {
        let at = NSPoint(x: x, y: window.frame.height - y)
        for clicks in 1...count {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0
                )!
                NSApp.sendEvent(event)
                spin(0.02)
            }
        }
    }

    func ask(_ element: NSObject, _ attribute: String) -> Any? {
        let selector = NSSelectorFromString(attribute)
        return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
    }
    /// Where VoiceOver finds the first thing called that, from the window's top left.
    func place(of label: String, in element: NSObject, depth: Int = 0) -> CGPoint? {
        if (ask(element, "accessibilityLabel") as? String)?.contains(label) == true, let frame = element.value(forKey: "accessibilityFrame") as? NSRect {
            let frame = window.convertFromScreen(frame)
            return CGPoint(x: frame.midX, y: window.frame.height - frame.midY)
        }
        guard depth < 40 else { return nil }
        return (ask(element, "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap { place(of: label, in: $0, depth: depth + 1) }.first
    }

    model.openCount += 1
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(nil)
    spin(0.8)
    picture("1-open")
    expect(!(window.firstResponder is NSTextView), "nothing has the keyboard when it opens")
    guard let scroll = find(NSScrollView.self, in: window.contentView), let document = scroll.documentView else {
        print("✗ no list")
        return 1
    }
    let full = document.frame.height
    expect(abs(full - (model.list.height + 16)) < 2, "the list is as tall as all its rows (\(Int(full)) pt)")
    expect(abs(scroll.frame.height - 658) < 2, "and shows as much as fits (\(Int(scroll.frame.height)) pt)")

    // What VoiceOver finds.
    var spoken: [String] = []
    func listen(_ element: NSObject, _ depth: Int = 0) {
        let label = ask(element, "accessibilityLabel") as? String ?? ask(element, "accessibilityTitle") as? String ?? ""
        let value = ask(element, "accessibilityValue").map { "\($0)" } ?? ""
        if !label.isEmpty || !value.isEmpty { spoken.append("\(ask(element, "accessibilityRole") ?? "?") | \(label) | \(value)") }
        guard depth < 40 else { return }
        for child in ask(element, "accessibilityChildren") as? [NSObject] ?? [] { listen(child, depth + 1) }
    }
    // SwiftUI describes itself only once something asks the way VoiceOver does.
    NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
    listen(window.contentView!)
    spin(0.5)
    spoken = []
    listen(window.contentView!)
    if let directory { try? spoken.joined(separator: "\n").write(to: directory.appendingPathComponent("live-spoken.txt"), atomically: true, encoding: .utf8) }
    expect(spoken.contains { $0.contains("All in Ready to clean up") && $0.contains("checked") }, "VoiceOver hears a section's checkbox and whether it's on")
    expect(spoken.contains { $0.hasPrefix("AXCheckBox") && $0.contains("| checked, merged into main") }, "and a row's state, work and size")
    expect(spoken.contains { $0.contains("AXTextField | Search worktrees") }, "and the search field")
    expect(spoken.contains { $0.contains("Review 2") }, "and the button")

    // Scrolled around, there's always something where the eye is.
    let top = scroll.convert(scroll.bounds, to: nil).maxY
    let listTop = window.frame.height - top
    func scrollTo(_ y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        spin(0.15)
    }
    scrollTo(9000)
    picture("2-scrolled")
    let firstRow = model.list.visible(from: 9000 - 8, to: 9001 - 8).lowerBound
    var target = firstRow + 3
    var chosen: IdleWorktree?
    while chosen == nil {
        if case let .row(item, .tier(.ready), _) = model.list.entries[target] { chosen = item } else { target += 1 }
    }
    let y = listTop + 8 + model.list.offsets[target] - 9000 + 25
    expect(model.isChecked(chosen!, in: .tier(.ready)), "a row far down starts checked")
    // A bare view first: if that gets no click either, a miss on the row would say nothing.
    var bare = 0
    let control = BenchWindow(contentRect: NSRect(x: -9000, y: -9000, width: 100, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    control.isReleasedWhenClosed = false
    control.contentView = NSHostingView(rootView: Color.clear.contentShape(Rectangle()).onTapGesture { bare += 1 })
    // Taps only come to the key window.
    control.makeKeyAndOrderFront(nil)
    spin(0.3)
    click(50, 50, in: control)
    spin(0.3)
    control.close()
    window.makeKeyAndOrderFront(nil)
    spin(0.3)
    let tapsWork = bare == 1
    if tapsWork {
        click(28 + 120, y)
        spin(0.5)
        expect(!model.isChecked(chosen!, in: .tier(.ready)), "a click on the row where it's drawn unchecks that one")
    } else {
        print("– not checked: a click on a row. A bare view gets no clicks either; is the screen locked?")
    }
    picture("3-unchecked")

    // Off to the review, by the button, with a double-click.
    let footer = listTop + 658 + 27
    click(28 + 300, footer, count: 2)
    spin(0.3)
    expect(model.review != nil, "Review opens the page")
    picture("4-review")
    if let review = model.review {
        expect(review.rows.count == model.checked.count, "with everything that's checked (\(review.rows.count))")
        for row in review.rows { model.finish(row.id, .ready(SavePlan())) }
        model.review!.openedAt = Date()
        click(28 + 320, footer, count: 2)
        expect(agreed == 0, "a double-click on the way in agrees to nothing")
        spin(0.7)
        picture("5-review-ready")
        if tapsWork, let row = review.rows.first {
            let at = place(of: row.item.worktree.label, in: window.contentView!)
            if let at { click(at.x, at.y) }
            spin(0.5)
            expect(at != nil && model.review?.rows.filter { !$0.included }.map(\.id) == [row.id], "a click on a row there leaves that one out, and only that one")
            picture("5-review-left-out")
        }
        click(28 + 320, footer)
        expect(agreed == 1, "a click after that does")
        expect(scroll.contentView.bounds.minY < 2 || find(NSScrollView.self, in: window.contentView)!.contentView.bounds.minY < 2, "the page starts at its top")
    }
    model.closeReview()
    spin(0.6)
    let back = find(NSScrollView.self, in: window.contentView)!.contentView.bounds.minY
    expect(abs(back - 9000) < 60, "Cancel comes back to the same place in the list (\(Int(back)) pt)")
    picture("6-back")

    // Searching, with the keyboard.
    _ = model.press(.find)
    spin(0.3)
    let editor = window.firstResponder as? NSTextView
    expect(editor != nil, "⌘F puts the keyboard in the search field")
    for letter in "billing" { editor?.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    spin(0.6)
    expect(model.query == "billing", "typing searches")
    picture("7-search")
    _ = model.press(.enter, typing: true)
    spin(0.3)
    expect(!(window.firstResponder is NSTextView) && model.stop == .list, "Return leaves the field for the list")
    for _ in 0..<30 { _ = model.press(.down) }
    spin(0.5)
    picture("8-arrows")
    if let cursor = model.cursor, let index = model.list.entries.firstIndex(where: { $0.id == cursor }) {
        let visible = find(NSScrollView.self, in: window.contentView)!.contentView.bounds
        let at = model.list.offsets[index] + 8
        expect(at >= visible.minY - 1 && at + 50 <= visible.maxY + 1, "the row the arrows are on is in view")
    }
    for _ in 0..<30 {
        _ = model.press(.up)
        spin(0.02)
    }
    spin(0.3)
    expect(find(NSScrollView.self, in: window.contentView)!.contentView.bounds.minY < 10, "and follows them back up")
    _ = model.press(.escape)
    spin(0.5)
    expect(model.query.isEmpty, "Escape clears the search")

    // One worktree left, and none.
    model.disk = DiskReport(worktrees: [])
    model.folded = []
    spin(0.6)
    picture("9-empty")
    window.orderOut(nil)
    return failed > 0 ? 1 : tapsWork ? 0 : 2
}
