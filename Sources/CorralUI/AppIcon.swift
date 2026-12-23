import AppKit
import CorralCore
import SwiftUI

/// The icon of the app something belongs to, as macOS draws it, so people see Claude's or
/// Docker's logo instead of reading its name. When that app isn't installed, a symbol for the
/// kind of thing it is.
struct AppIcon: View {
    @Environment(\.palette) private var palette
    fileprivate let path: String?
    private let symbol: String
    private var bucket: Bucket?

    init(_ group: ProcessGroup) {
        let (apps, symbol) = Self.look(of: group)
        self.init(apps: apps, symbol: symbol)
        bucket = group.bucket
    }

    init(_ harness: Harness) { self.init(apps: Self.apps(of: harness), symbol: "terminal") }

    init(_ app: AppUsage) {
        path = app.bundlePath ?? app.bundleID.flatMap(Icons.path)
        symbol = app.name == "macOS" ? "apple.logo" : "terminal"
    }

    private init(apps: [String], symbol: String) {
        path = apps.lazy.compactMap(Icons.path).first
        self.symbol = symbol
    }

    var body: some View {
        Group {
            if let image = path.flatMap(Icons.image) {
                // An app's icon has a margin of its own. Drawn this much bigger, its edge is the
                // frame's.
                Image(nsImage: image).resizable().frame(width: Icons.side, height: Icons.side)
            } else {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .medium)).foregroundStyle(tint)
            }
        }
        .frame(width: Metrics.icon, height: Metrics.icon)
        .accessibilityHidden(true)
    }

    /// Servers, builds and leaks each have a colour.
    private var tint: Color {
        switch bucket {
        case .stacks: palette.mango
        case .build: palette.build
        case .leaked: palette.coral
        default: palette.text2
        }
    }

    private static func look(of group: ProcessGroup) -> (apps: [String], symbol: String) {
        if let agent = group.agent { return (apps(of: agent.harness), "terminal") }
        switch group.bucket {
        case .build: return ([], "hammer")
        case .stacks, .leaked: return ([], "globe")
        case .shared: return service(group.title)
        default: return ([], "terminal")
        }
    }

    private static func service(_ title: String) -> (apps: [String], symbol: String) {
        if let runtime = ContainerRuntime(title: title) {
            let app: String? = switch runtime {
            case .docker: "com.docker.docker"
            case .orbstack: "dev.kdrag0n.MacVirt"
            case .podman: "io.podman_desktop.PodmanDesktop"
            case .rancher: "io.rancherdesktop.app"
            case .colima, .lima: nil
            }
            return ([app].compactMap { $0 }, "shippingbox")
        }
        if title.hasPrefix("Linux VM") || title == "QEMU" || title.hasPrefix("docker") { return ([], "shippingbox") }
        if title == "Ollama" { return (["com.electron.ollama"], "cpu") }
        let databases = ["Postgres", "MySQL", "MongoDB", "Redis", "Memcached", "ClickHouse", "etcd", "Elasticsearch", "OpenSearch", "Meilisearch", "Typesense"]
        return ([], databases.contains(title) ? "cylinder" : "server.rack")
    }

    /// The desktop apps of whoever makes the agent, best first.
    private static func apps(of harness: Harness) -> [String] {
        switch harness {
        case .claude: ["com.anthropic.claudefordesktop"]
        case .codex: ["com.openai.codex", "com.openai.chat"]
        case .opencode: ["ai.opencode.desktop"]
        case .cursor: ["com.todesktop.230313mzl4w4u92"]
        case .devin: ["com.exafunction.windsurf"]
        case .goose: ["com.block.goose"]
        case .kiro: ["dev.kiro.desktop"]
        case .pi, .ohMyPi, .gemini, .amp, .copilot, .aider, .crush, .qwen: []
        }
    }
}

/// Where apps are and what their icons look like, each looked up once.
@MainActor
public enum Icons {
    /// How big an icon is drawn, for its picture to be `Metrics.icon` across.
    nonisolated static let side: CGFloat = 20
    private static var paths: [String: String?] = [:]
    private static var images: [String: NSImage] = [:]
    private static var prepared: Set<String> = []

    /// Draws the icons of what's running before anyone opens its row, away from the main thread:
    /// the first time an app's icon is asked for, macOS can take 50 ms or more to find it.
    static func prepare(for snapshot: Snapshot) {
        let icons = (snapshot.checkouts.flatMap(\.groups) + snapshot.shared).map { AppIcon($0) } + snapshot.elsewhere.prefix(20).map { AppIcon($0) }
        let new = Set(icons.compactMap(\.path)).subtracting(prepared)
        guard !new.isEmpty else { return }
        prepared.formUnion(new)
        Task.detached(priority: .utility) {
            for path in new {
                guard let image = draw(path) else { continue }
                await MainActor.run { images[path] = image }
            }
        }
    }

    static func path(_ bundleID: String) -> String? {
        if let known = paths[bundleID] { return known }
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
        paths.updateValue(path, forKey: bundleID)
        return path
    }

    /// An app's icon as big as menus draw theirs, or nil when it isn't installed.
    public static func menu(_ bundleID: String) -> NSImage? {
        let image = path(bundleID).flatMap(image)?.copy() as? NSImage
        image?.size = NSSize(width: 16, height: 16)
        return image
    }

    static func image(_ path: String) -> NSImage? {
        if let known = images[path] { return known }
        let image = draw(path)
        images[path] = image
        return image
    }

    /// Small, once: the original has every size up to 1024 pixels.
    private nonisolated static func draw(_ path: String) -> NSImage? {
        let pixels = Int(side) * 2
        guard FileManager.default.fileExists(atPath: path), let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        bitmap.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        NSWorkspace.shared.icon(forFile: path).draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        return image
    }
}
