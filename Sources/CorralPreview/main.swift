// Renders the panel to PNGs (build/previews) so the design can be reviewed without running the app.
import AppKit
import CorralCore
import CorralUI
import SwiftUI

let directory = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/previews")
try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let now = Date()
let domain = "io.github.khoinguyenpham04.corral.preview"
let defaults = UserDefaults(suiteName: domain) ?? .standard
defaults.removePersistentDomain(forName: domain)

@MainActor
func render(_ name: String, scheme: ColorScheme, configure: (PanelModel) -> Void) {
    let model = PanelModel(snapshot: PreviewData.snapshot(now: now), hibernated: [], settings: CorralSettings(defaults: defaults), now: now)
    model.scrolls = false
    model.disk = PreviewData.disk(now: now)
    model.volume = VolumeSpace(available: 61 << 30, total: 994 << 30, device: 1)
    configure(model)
    let backdrop = scheme == .dark ? Color(white: 0.09) : Color(white: 0.86)
    let view = PanelView(model: model)
        .panelShadow(.black.opacity(scheme == .dark ? 0.6 : 0.22), radius: 28, y: 14)
        .padding(36)
        .background(backdrop)
        .environment(\.colorScheme, scheme)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.cgImage else {
        print("failed: \(name)")
        return
    }
    let bitmap = NSBitmapImageRep(cgImage: image)
    let url = directory.appendingPathComponent("\(name).png")
    try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    print("\(url.path)  \(image.width)×\(image.height)")
}

/// The review page of these worktrees, checked as far as `checked` says.
@MainActor
func review(_ model: PanelModel, _ items: [IdleWorktree], checked: Int? = nil) {
    model.tab = .disk
    model.open(CleanUpReview(rows: items.map { CleanUpReview.Row(item: $0) }, openedAt: now.addingTimeInterval(-60)))
    for row in model.review!.rows.prefix(checked ?? items.count) { model.finish(row.id, PreviewData.check(row.item)) }
}

/// The README's hero image: the panel under the menu bar.
@MainActor
func renderHero() {
    let model = PanelModel(snapshot: PreviewData.hero(now: now), hibernated: [], settings: CorralSettings(defaults: defaults), now: now)
    model.scrolls = false
    model.expanded = [model.snapshot.checkouts.first { $0.name == "storefront" }!.id]
    let renderer = ImageRenderer(content: HeroScene(model: model))
    renderer.scale = 2
    guard let image = renderer.cgImage else {
        print("failed: hero")
        return
    }
    let url = directory.appendingPathComponent("hero.png")
    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    print("\(url.path)  \(image.width)×\(image.height)")
}

/// The app icon at 256 px, for the README.
func renderSmallIcon() {
    let source = directory.appendingPathComponent("app-icon.png")
    guard let icon = NSImage(contentsOf: source),
          let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8, samplesPerPixel: 4,
                                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    icon.draw(in: NSRect(x: 0, y: 0, width: 256, height: 256))
    NSGraphicsContext.restoreGraphicsState()
    let url = directory.appendingPathComponent("icon-256.png")
    try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    print("\(url.path)  256×256")
}

/// The disk image's background as background.png and background@2x.png, which dmgbuild joins
/// into one HiDPI TIFF with Apple's tiffutil. Opaque, since Finder draws it as the window.
@MainActor
func renderInstallerBackground() {
    for (scale, suffix) in [(1.0, ""), (2.0, "@2x")] {
        let renderer = ImageRenderer(content: InstallerBackground())
        renderer.scale = scale
        renderer.isOpaque = true
        guard let image = renderer.cgImage else { continue }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = InstallerBackground.size
        let url = directory.appendingPathComponent("installer-background\(suffix).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("\(url.path)  \(image.width)×\(image.height)")
    }

    // A mock of the finished window, with the app icon and a folder where Finder draws them.
    let icon = NSImage(contentsOf: directory.appendingPathComponent("app-icon.png"))
    let folder = NSWorkspace.shared.icon(forFile: "/Applications")
    let mock = ZStack(alignment: .topLeading) {
        InstallerBackground()
        ForEach(Array([(icon, "Corral", InstallerBackground.iconCenters.app), (folder, "Applications", InstallerBackground.iconCenters.applications)].enumerated()), id: \.offset) { _, item in
            VStack(spacing: 4) {
                if let image = item.0 { Image(nsImage: image).resizable().frame(width: 112, height: 112) }
                Text(item.1).font(.system(size: 13)).foregroundStyle(.white)
            }
            .position(x: item.2.x, y: item.2.y + 10)
        }
    }
    .frame(width: InstallerBackground.size.width, height: InstallerBackground.visibleHeight, alignment: .top)
    .clipped()
    let renderer = ImageRenderer(content: mock)
    renderer.scale = 2
    if let image = renderer.cgImage {
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("installer-mock.png"))
    }
}

/// Every state of the Disk tab, each in dark and light.
@MainActor
func renderDisk() {
    func both(_ name: String, configure: (PanelModel) -> Void) {
        for scheme in [ColorScheme.dark, .light] {
            defaults.removePersistentDomain(forName: domain)
            render("disk-\(name)-\(scheme == .dark ? "dark" : "light")", scheme: scheme) { model in
                model.tab = .disk
                model.savedCopies = PreviewData.savedCopies(now: now)
                configure(model)
            }
        }
        defaults.removePersistentDomain(forName: domain)
    }
    func named(_ model: PanelModel, _ names: String...) -> [IdleWorktree] {
        names.compactMap { name in model.disk!.worktrees.first { $0.worktree.name == name } }
    }

    both("list") { _ in }
    both("chosen") { model in
        model.setChecked(named(model, "saved-cart", "calendar-polish"), false)
        model.setChecked(named(model, "product-search", "size-guide", "rss-feed"), true)
        model.trashing = [named(model, "customer-reviews")[0].id]
    }
    both("none-chosen") { model in model.setChecked(model.checked, false) }
    both("everything-open") { model in model.folded = [] }
    both("keyboard") { model in
        _ = model.press(.down)
        _ = model.press(.down)
        _ = model.press(.down)
    }
    both("one-repository") { model in
        model.savedCopies = []
        model.disk!.worktrees.removeAll { $0.worktree.repoName != "dashboard" }
    }
    both("sixty") { model in model.disk = PreviewData.disk(count: 60, repositories: 40, now: now) }
    both("by-last-edit") { model in model.sort(by: .touched) }
    both("search") { model in model.query = "dashboard" }
    both("search-nothing") { model in model.query = "quarterly report" }
    both("review-checking") { model in review(model, model.checked + named(model, "size-guide"), checked: 2) }
    both("review-ready") { model in
        model.setChecked(named(model, "customer-reviews"), false)
        review(model, model.checked)
    }
    both("review-files") { model in
        review(model, named(model, "saved-cart", "size-guide", "product-search", "stock-sync", "rss-feed"))
        model.review!.expanded = Set(named(model, "saved-cart", "size-guide").map(\.id))
        model.setIncluded(model.review!.rows[3], false)
    }
    both("review-stays") { model in
        review(model, model.checked)
        model.finish(named(model, "calendar-polish")[0].id, .stays(Hold.unsavedCommits(2).reason))
        model.finish(named(model, "signup-test")[0].id, .stays(Hold.tooBigToSave(212 << 20).reason))
    }
    both("review-one") { model in review(model, named(model, "rss-feed")) }
    both("review-40") { model in
        model.disk = PreviewData.disk(count: 60, repositories: 5, now: now)
        review(model, Array(model.disk!.worktrees.filter(\.canTrash).prefix(40)))
    }
    both("moving") { model in
        review(model, model.checked + named(model, "size-guide"))
        model.startCleaning()
        model.finishMoving(model.review!.rows[0].id, kept: nil)
        model.startMoving(model.review!.rows[0].id)
    }
    both("toast-stayed") { model in
        let moved = Set(named(model, "saved-cart", "cart-drawer", "signup-test").map(\.id))
        model.disk!.worktrees.removeAll { moved.contains($0.id) }
        let said = DiskText.result(moved: 3, kept: [("customer-reviews", Hold.inUse("zsh").reason)], asked: 4)
        model.toast = Toast(message: said.message, detail: said.detail, action: .putBack([]))
    }
    both("toast-moved") { model in
        model.toast = Toast(message: DiskText.result(moved: 1, kept: [], asked: 1).message, action: .putBack([]))
    }
    both("deleted") { model in
        model.folded = [.tier(.blocked)]
        model.disk!.worktrees.removeAll { $0.tier(now: now) == .unfinished }
        model.restoring = [model.savedCopies[1].id]
        model.arm("copy:" + model.savedCopies[3].id.uuidString)
    }
    both("empty") { model in
        model.disk = DiskReport(worktrees: [])
        model.folded = []
    }
    both("stuck") { model in
        model.folded = [.recent]
        model.opened = Set(model.list.blocked.map(\.id))
        model.disk!.worktrees.removeAll { $0.canTrash && $0.worktree.name != "cache-headers" }
    }
    both("empty-looking") { model in
        model.disk = nil
        model.savedCopies = []
    }
    both("checking") { model in
        var report = model.disk!
        for index in 5..<report.worktrees.count { report.worktrees[index].usage = nil }
        report.progress = DiskReport.Progress(done: 5, total: report.worktrees.count)
        model.disk = report
    }
    both("read-only") { model in model.settings.readOnly = true }
}

let arguments = CommandLine.arguments
if arguments.contains("--check") { MainActor.assumeIsolated { exit(runChecks()) } }
if arguments.contains("--live") { MainActor.assumeIsolated { exit(runLive(directory: arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0) })) } }
if arguments.contains("--bench") { MainActor.assumeIsolated { runBench() } ; exit(0) }

MainActor.assumeIsolated {
    renderHero()
    renderInstallerBackground()
    renderSmallIcon()
    let storefront = { (model: PanelModel) in model.snapshot.checkouts.first { $0.name == "storefront" }!.id }
    render("panel-dark", scheme: .dark) { _ in }
    render("panel-open", scheme: .dark) { model in
        model.expanded = [storefront(model)]
    }
    render("panel-update", scheme: .dark) { model in
        model.update = UpdateCheck.Release(version: "0.5.0")
    }
    render("panel-login", scheme: .dark) { model in model.offersLogin = true }
    render("panel-hidden-icon", scheme: .light) { model in model.hidesIcon = true }
    render("panel-looking", scheme: .dark) { model in model.snapshot = .empty }
    render("panel-empty", scheme: .dark) { model in model.snapshot.checkouts = [] }
    render("panel-others", scheme: .dark) { model in
        model.expanded = ["shared", "hibernated"]
        model.hibernated = PreviewData.hibernated(now: now)
        model.toast = Toast(message: "Put 3 agents to sleep and freed 1.7 GB", action: .wake([]))
    }
    render("panel-stop-asks", scheme: .dark) { model in
        let leaked = model.leakedServers
        model.arm("leaked:" + leaked.map(\.id).sorted().joined(separator: ","))
    }
    render("panel-stop-everything", scheme: .light) { model in
        let checkout = model.snapshot.checkouts.first { $0.name == "checkout-flow" }!
        model.expanded = [checkout.id]
        model.arm("all:wt:\(checkout.id):" + checkout.groups.map(\.id).sorted().joined(separator: ","))
    }
    render("panel-activity", scheme: .dark) { model in
        model.activity = PreviewData.activity(now: now)
        model.expanded = ["activity", "elsewhere"]
    }
    // A 16 GB Mac whose apps add up to more than it has.
    render("panel-low-memory", scheme: .dark) { model in
        let gb = 1024.0 * 1024 * 1024
        let app = { (name: String, id: String?, size: Double) in AppUsage(name: name, bundleID: id, memory: UInt64(size * gb), processCount: 4) }
        model.snapshot.checkouts = Array(model.snapshot.checkouts.prefix(1))
        model.snapshot.shared = []
        model.snapshot.elsewhere = [
            app("Google Chrome", "com.google.Chrome", 8.4), app("Claude", "com.anthropic.claudefordesktop", 3.5), app("Safari", "com.apple.Safari", 1.6),
            app("macOS", nil, 1.3), app("Mail", "com.apple.mail", 1.0), app("Finder", "com.apple.finder", 0.4),
        ]
        model.snapshot.system = SystemMemory(physical: UInt64(16 * gb), used: UInt64(14.8 * gb), swapUsed: UInt64(6 * gb), swapTotal: UInt64(8 * gb), pressure: .warning)
        model.expanded = ["elsewhere"]
    }
    render("panel-light", scheme: .light) { model in
        model.expanded = [model.snapshot.checkouts.first { $0.name == "checkout-flow" }!.id, storefront(model)]
        model.uncapped = ["worktrees"]
        model.hibernated = PreviewData.hibernated(now: now)
    }
    renderDisk()
    // The Disk tab with this Mac's worktrees: `corral disk --json > report.json`, then
    // CORRAL_DISK_REPORT=report.json scripts/build.sh --previews.
    if let path = ProcessInfo.processInfo.environment["CORRAL_DISK_REPORT"] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = FileManager.default.contents(atPath: path), let report = try? decoder.decode(DiskReport.self, from: data) {
            for scheme in [ColorScheme.dark, .light] {
                render(scheme == .dark ? "panel-disk-live" : "panel-disk-live-light", scheme: scheme) { model in
                    model.tab = .disk
                    model.disk = report
                    model.volume = VolumeSpace.home()
                    if scheme == .light { model.folded = [] }
                }
            }
        } else {
            print("failed: couldn't read a disk report from \(path)")
        }
    }
    render("panel-disk-nudge", scheme: .dark) { model in
        model.volume = VolumeSpace(available: 18 << 30, total: 494 << 30, device: 1)
    }
    // Several ports and busy agents in one worktree, and one that needs you.
    render("panel-crowded", scheme: .dark) { model in
        var snapshot = model.snapshot
        let index = snapshot.checkouts.firstIndex { $0.name == "storefront" }!
        let base = snapshot.checkouts[index].groups.first { $0.bucket == .stacks }!
        for (offset, port) in [51730, 6006].enumerated() {
            var server = base
            server.id += "-\(offset)"
            server.title = "storybook :\(port)"
            server.ports = [port]
            snapshot.checkouts[index].groups.append(server)
        }
        var build = base
        build.id += "-build"
        build.bucket = .build
        build.title = "tsc --watch"
        build.ports = []
        snapshot.checkouts[index].groups.append(build)
        for group in snapshot.checkouts[index].groups.indices where snapshot.checkouts[index].groups[group].agent != nil {
            snapshot.checkouts[index].groups[group].agent?.state = .working
        }
        let other = snapshot.checkouts.firstIndex { $0.name == "team-invites" }!
        for group in snapshot.checkouts[other].groups.indices { snapshot.checkouts[other].groups[group].agent?.state = .waiting }
        model.snapshot = snapshot
        model.expanded = [snapshot.checkouts[index].id, snapshot.checkouts[other].id]
    }
    render("panel-pressure", scheme: .dark) { model in
        model.snapshot.system.pressure = .warning
    }
    // Read-only sticks in the defaults, so these come last.
    render("panel-read-only", scheme: .dark) { model in
        model.settings.readOnly = true
        model.expanded = [storefront(model)]
    }
}
