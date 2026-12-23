import AppKit
import SwiftUI

/// The range behind the panel's header, in pixels. The hour there says what the panel is about:
/// the sun sets over Memory and turns red when memory is short, it's night over Disk, and the sun
/// comes up while worktrees move to the Trash.
struct Sky: Equatable, Sendable {
    enum Hour: Equatable, Sendable {
        case sunset
        /// The sun is nearly down: nothing is running in a worktree.
        case dusk
        /// Memory is short.
        case red
        case night
        /// How far the sun has come up, from 0 to 1.
        case dawn(Float)

        fileprivate var up: Float? { if case let .dawn(up) = self { up } else { nil } }
    }

    var hour: Hour
    /// Where there are words. The light sinks around them, so they stay easy to read.
    var words: [CGRect] = []
}

/// What a sky is drawn on: the panel's header, or a whole picture.
struct Stage: Equatable, Sendable {
    let size: CGSize
    /// How big a pixel is, in points.
    let pixel: CGFloat
    /// Where the sun is, when it's not where the hour puts it in the header.
    var sun: CGPoint?
    /// How much bigger everything is than in the header.
    var scale: CGFloat = 1
    /// Its light gives way to words, and to what's under it.
    var fades = false

    static let header = Stage(size: CGSize(width: Metrics.panelWidth, height: 118), pixel: 2, fades: true)
}

/// A sky. In the panel its clouds drift and its stars twinkle, and one hour gives way to the next
/// pixel by pixel. In a picture it stands still.
struct SkyView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.opening) private var opening
    let sky: Sky
    var stage = Stage.header
    var isPicture = true
    /// The panel is on screen.
    var isShown = false

    var body: some View {
        Group {
            if contrast == .increased {
                // With Increase Contrast on, words get a plain background.
                Color.clear
            } else if isPicture {
                if let image = SkyScene(sky: sky, stage: stage, isDark: scheme == .dark).image(time: 0) {
                    Image(decorative: image, scale: 1).interpolation(.none).resizable()
                }
            } else {
                MovingSky(
                    sky: sky, stage: stage, isDark: scheme == .dark, opening: opening,
                    moves: isShown && !Motion.reduced && !ProcessInfo.processInfo.isLowPowerModeEnabled
                )
            }
        }
        .frame(width: stage.size.width, height: stage.size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: Moving

/// The sky in a layer of its own. SwiftUI would draw the whole panel again with every frame, which
/// keeps a processor core busy; this takes about a hundredth of one.
private struct MovingSky: NSViewRepresentable {
    let sky: Sky
    let stage: Stage
    let isDark: Bool
    let opening: Int
    let moves: Bool

    func makeNSView(context: Context) -> SkyLayer { SkyLayer() }

    func updateNSView(_ view: SkyLayer, context: Context) {
        view.show(SkyScene.Subject(sky: sky, stage: stage, isDark: isDark), opening: opening, moves: moves)
    }
}

private final class SkyLayer: NSView {
    private var subject: SkyScene.Subject?
    /// What's drawn: the same, but for a sun that's still climbing.
    private var scene: SkyScene?
    /// The hour that's on its way out.
    private var last: SkyScene?
    /// Where the sun started to climb.
    private var low: Float = 0
    private var changed = Date.distantPast, climbed = Date.distantPast, opened = Date.distantPast
    private var opening: Int?
    private var moves = false
    private var timer: Timer?

    /// How long one hour takes to give way to the next, and how long the light takes to come up
    /// when the panel opens, or the sun when a worktree is gone.
    private static let fade = 0.45, rise = 0.7
    /// Clouds and stars move this many times a second.
    private static let rate = 12.0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.magnificationFilter = .nearest
        layer?.contentsGravity = .resize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { timer?.invalidate() }
    }

    func show(_ subject: SkyScene.Subject, opening: Int, moves: Bool) {
        let now = Date()
        if let hour = self.subject?.sky.hour, hour != subject.sky.hour {
            if let height = scene?.subject.sky.hour.up, subject.sky.hour.up != nil {
                // The sun goes on from where it is.
                (low, climbed) = (height, now)
            } else {
                // Another hour takes this one's place.
                (last, changed) = (scene, now)
                low = subject.sky.hour.up ?? 0
            }
        } else if self.subject == nil {
            low = subject.sky.hour.up ?? 0
        }
        if self.opening != opening {
            self.opening = opening
            opened = now
            last = nil
        }
        self.subject = subject
        self.moves = moves
        draw()
    }

    private func draw() {
        timer?.invalidate()
        guard var subject, let layer else { return }
        let now = Date()
        let part = { [moves] (start: Date, seconds: Double) in moves ? Self.ease(now.timeIntervalSince(start) / seconds) : 1 }
        let light = part(opened, Self.rise), climb = part(climbed, Self.rise), progress = last == nil ? 1 : part(changed, Self.fade)
        if progress >= 1 { last = nil }
        if let high = subject.sky.hour.up { subject.sky.hour = .dawn(low + (high - low) * climb) }
        if scene?.subject != subject { scene = SkyScene(subject) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = scene?.image(time: moves ? now.timeIntervalSinceReferenceDate : 0, light: light, over: last, progress: progress)
        CATransaction.commit()

        guard moves else { return }
        let isQuick = min(light, climb, progress) < 1
        let timer = Timer(timeInterval: isQuick ? 1 / 60 : 1 / Self.rate, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.draw() }
        }
        timer.tolerance = isQuick ? 0 : 0.02
        // Also while a menu is open or the list scrolls.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private static func ease(_ t: Double) -> Float {
        let left = 1 - Float(min(1, max(0, t)))
        return 1 - left * left * left
    }
}

// MARK: Light

/// One hour on one stage: how much light every pixel gets. The light picks one of the hour's nine
/// colours, and where it falls between two, pixels take turns, in the pattern old screens and
/// printers used.
struct SkyScene {
    /// Everything a sky's looks depend on, but the time.
    struct Subject: Equatable {
        var sky: Sky
        let stage: Stage
        let isDark: Bool
    }

    let subject: Subject
    private let columns: Int
    private let rows: Int
    private let colors: [UInt32]
    /// The light in each pixel, how much a cloud adds to it or takes away, and where in the
    /// clouds it is.
    private var light: [Float]
    private var cloud: [Float]
    private var angle: [Float]
    private var stars: [(index: Int, level: Float, rate: Float)] = []
    private let starlight: SIMD3<Float>

    init(sky: Sky, stage: Stage, isDark: Bool) { self.init(Subject(sky: sky, stage: stage, isDark: isDark)) }

    init(_ subject: Subject) {
        self.subject = subject
        let (sky, stage) = (subject.sky, subject.stage)
        let look = Look.at(sky.hour), palette = subject.isDark ? look.colors.dark : look.colors.light
        colors = palette.map(Self.bytes)
        let star = subject.isDark ? palette[8] : palette[6]
        starlight = SIMD3(Float(star >> 16 & 0xFF), Float(star >> 8 & 0xFF), Float(star & 0xFF))
        columns = Int((stage.size.width / stage.pixel).rounded(.up))
        rows = Int((stage.size.height / stage.pixel).rounded(.up))
        light = Array(repeating: 0, count: columns * rows)
        cloud = light
        angle = light

        let isHeader = stage == .header
        let (width, height) = (Float(stage.size.width), Float(stage.size.height))
        let pixel = Float(stage.pixel), scale = Float(stage.scale)
        let sun = stage.sun.map { SIMD2(Float($0.x), Float($0.y)) } ?? SIMD2(look.x, look.y)
        var isOpen = Array(repeating: false, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let index = row * columns + column
                let x = (Float(column) + 0.5) * pixel, y = (Float(row) + 0.5) * pixel
                let dx = (x - sun.x) / scale, dy = (y - sun.y) / scale
                let (base, clouds) = Self.light(dx, dy, look)
                let room = stage.fades ? Self.room(x, y, height: height, around: sky.words) : 1
                light[index] = base * room
                cloud[index] = clouds * room
                angle[index] = Self.fan(x / width, y / (height * 1.27)) * 28.3
                isOpen[index] = dy < Self.crest(0, dx, look)
            }
        }
        if isHeader {
            addStars(look.stars)
            // It starts past the words on the left.
            if let fence = look.fence { addFence(from: max(sun.x + fence.lowerBound, Float(sky.words.first?.maxX ?? 0) + 4), to: sun.x + fence.upperBound, sun: sun, look) }
        } else {
            scatterStars(where: isOpen)
            // At night too: in a picture there are no words for it to run into.
            if look.fence != nil || look.isMoon { addFence(from: 0, to: width, sun: sun, look) }
        }
    }

    /// How much light a point gets, and how much of that the clouds move. Distances are from the
    /// sun, in the header's points.
    private static func light(_ dx: Float, _ dy: Float, _ look: Look) -> (base: Float, clouds: Float) {
        for hill in (0..<3).reversed() {
            let depth = dy - crest(hill, dx, look)
            guard depth > 0 else { continue }
            // The sun catches the crest, and less and less the further down.
            let near = expf(-powf(dx / Float(104 - hill * 14), 2))
            let slope: Float = switch hill {
            case 0: 0.14 + 0.24 * near + (0.08 + 0.40 * near) * expf(-depth / 2) - 0.004 * depth
            case 1: 0.05 + 0.13 * near + (0.05 + 0.30 * near) * expf(-depth / 1.6)
            default: 0
            }
            return (max(0, slope) * look.power * (0.45 + 0.55 * step(-280, -110, dx)), 0)
        }
        let out = hypotf(dx, dy)
        if look.isMoon {
            let bite = hypotf(dx - look.radius * 0.50, dy + look.radius * 0.28)
            if out < look.radius, bite > look.radius * 0.88 { return (0.999, 0) }
        } else if out < look.radius {
            return (1 - 0.16 * step(look.radius * 0.1, look.radius, out), 0)
        }
        let away = hypotf(dx / 1.6, dy)
        let glow = look.power * (0.66 * expf(-away / (30 * look.spread)) + 0.40 * expf(-away / (88 * look.spread)))
        return (glow, 0.2 * glow * step(0.02, 0.25, glow) * (1 - step(0.62, 0.8, glow)))
    }

    /// How far under the sun's middle each hill's crest is, from the furthest hill to the nearest.
    private static func crest(_ hill: Int, _ dx: Float, _ look: Look) -> Float {
        let crest: Float = switch hill {
        case 0: 7.5 + 4 * cosf(dx / 27) + 0.9 * sinf(dx / 7)
        case 1: 20 + 4 * cosf(dx / 38 + 2.2)
        default: 30 + 3 * cosf(dx / 51 + 0.9)
        }
        return look.horizon + crest
    }

    /// Where a point sits across the lines Corral's header used to have, which its icon still has:
    /// gathered on the left, opening to the right along one wave. The clouds follow them.
    private static func fan(_ u: Float, _ v: Float) -> Float {
        0.5 + (v + sinf((u * 1.6 - 0.08) * .pi) * 0.15 - 0.30) / ((0.10 + 0.95 * powf(max(0, u), 1.3)) * 1.2)
    }

    /// How much of the light is left in the header: little on the left, where the name and the
    /// figure are, and around words, and none where the rows start.
    private static func room(_ x: Float, _ y: Float, height: Float, around words: [CGRect]) -> Float {
        words.reduce((0.28 + 0.72 * step(90, 240, x)) * (1 - step(height - 14, height, y))) { room, words in
            let across = max(abs(x - Float(words.midX)) - Float(words.width) / 2, 0), down = max(abs(y - Float(words.midY)) - Float(words.height) / 2, 0)
            return room * (0.3 + 0.7 * step(0, 16, hypotf(across, down)))
        }
    }

    /// From 0 to 1 as `x` goes from one place to the other, gently at both ends.
    private static func step(_ from: Float, _ to: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    // MARK: Stars and the fence

    /// The header's stars, where there's room between the words. The first ones shine at every hour.
    private static let places: [(x: Int, y: Int, isBig: Bool, level: Float)] = [
        (148, 16, true, 0.9), (180, 36, false, 0.8), (126, 46, false, 0.5), (194, 8, false, 0.6), (212, 54, false, 0.5),
        (240, 58, true, 0.8), (336, 54, true, 0.8), (358, 66, false, 0.6), (312, 50, false, 0.6), (246, 7, false, 0.6),
        (300, 7, false, 0.5), (344, 8, true, 0.7), (376, 46, false, 0.5),
    ]

    private mutating func addStars(_ count: Int) {
        for (index, star) in Self.places.prefix(count).enumerated() {
            let pixel = Int(subject.stage.pixel)
            addStar(at: star.y / pixel * columns + star.x / pixel, level: star.level, isBig: star.isBig, rate: 0.7 + 0.37 * Float(index % 5))
        }
    }

    /// All over a picture's dark sky, in places that look like chance and stay the same.
    private mutating func scatterStars(where isOpen: [Bool]) {
        let (pixel, words) = (subject.stage.pixel, subject.sky.words)
        for row in 1..<rows - 1 {
            for column in 1..<columns - 1 {
                let index = row * columns + column
                var chance = UInt64(index) &* 0x9E37_79B9_7F4A_7C15
                chance = (chance ^ chance >> 31) &* 0xBF58_476D_1CE4_E5B9
                chance ^= chance >> 29
                guard chance % 230 == 0, isOpen[index], light[index] < 0.1 else { continue }
                let place = CGPoint(x: (CGFloat(column) + 0.5) * pixel, y: (CGFloat(row) + 0.5) * pixel)
                guard !words.contains(where: { $0.contains(place) }) else { continue }
                let level = 0.35 + 0.6 * Float((chance >> 20) % 100) / 100
                addStar(at: index, level: level, isBig: level > 0.85, rate: 1)
            }
        }
    }

    /// A big one has four points, like the star in Corral's mark.
    private mutating func addStar(at index: Int, level: Float, isBig: Bool, rate: Float) {
        stars.append((index, level, rate))
        guard isBig else { return }
        for beside in [1, -1, columns, -columns] { stars.append((index + beside, level * 0.4, rate)) }
    }

    /// Corral's fence along the middle hill, dark against the light: posts and two rails.
    private mutating func addFence(from start: Float, to end: Float, sun: SIMD2<Float>, _ look: Look) {
        let pixel = Float(subject.stage.pixel), scale = Float(subject.stage.scale)
        let pixels = { (points: Float) in Int((points * scale / pixel).rounded()) }
        let every = pixels(16), tall = pixels(11), thick = max(1, pixels(2)), rails = [pixels(3.4), pixels(7.4)]
        let first = Int(start / pixel), last = min(columns - 1, Int(end / pixel))
        guard first <= last else { return }
        for column in first...last {
            let ground = Int((sun.y + scale * Self.crest(1, ((Float(column) + 0.5) * pixel - sun.x) / scale, look)) / pixel)
            let isPost = (column - first) % every < thick
            for up in 0...tall where isPost || rails.contains(where: { ($0..<$0 + thick).contains(up) }) {
                guard (0..<rows).contains(ground - up) else { continue }
                light[(ground - up) * columns + column] = 0
                cloud[(ground - up) * columns + column] = 0
            }
        }
    }

    // MARK: Pictures

    /// The sky at a time, this bright, and over the hour before as far as that's still there.
    func image(time: Double, light brightness: Float = 1, over last: SkyScene? = nil, progress: Float = 1) -> CGImage? {
        var pixels = [UInt32](repeating: 0, count: columns * rows)
        paint(into: &pixels, time: time, brightness: brightness, places: 0..<progress)
        if let last, progress < 1 { last.paint(into: &pixels, time: time, brightness: brightness, places: progress..<1) }
        return Self.picture(pixels, columns: columns, rows: rows)
    }

    /// Paints the pixels whose place in the pattern is one of these.
    private func paint(into pixels: inout [UInt32], time: Double, brightness: Float, places: Range<Float>) {
        let drift = Float((time * 0.16).truncatingRemainder(dividingBy: 2 * .pi)), clock = Float(time.truncatingRemainder(dividingBy: 3600))
        for row in 0..<rows {
            for column in 0..<columns {
                let place = Self.place(row, column), index = row * columns + column
                guard places.contains(place) else { continue }
                let moved = cloud[index] == 0 ? 0 : cloud[index] * sinf(angle[index] + drift)
                pixels[index] = Self.color((light[index] + moved) * brightness, of: colors, at: place)
            }
        }
        for star in stars where places.contains(Self.place(star.index / columns, star.index % columns)) {
            let alpha = star.level * brightness * (0.75 + 0.25 * sinf(clock * star.rate + Float(star.index / columns)))
            let color = starlight * alpha
            pixels[star.index] = UInt32(color.x) | UInt32(color.y) << 8 | UInt32(color.z) << 16 | UInt32(alpha * 255) << 24
        }
    }

    /// The colour for this much light. Between two, the pixel's place decides.
    private static func color(_ light: Float, of colors: [UInt32], at place: Float) -> UInt32 {
        let top = Float(colors.count - 1), level = min(top, max(0, light) * top), whole = level.rounded(.down)
        return colors[Int(whole) + (level - whole > place ? 1 : 0)]
    }

    /// When a pixel turns from one colour to the next, among the 64 around it.
    private static func place(_ row: Int, _ column: Int) -> Float { pattern[(row & 7) << 3 | (column & 7)] }

    private static let pattern: [Float] = [
        0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26, 12, 44, 4, 36, 14, 46, 6, 38, 60, 28, 52, 20, 62, 30, 54, 22,
        3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57, 25, 15, 47, 7, 39, 13, 45, 5, 37, 63, 31, 55, 23, 61, 29, 53, 21,
    ].map { (Float($0) + 0.5) / 64 }

    /// A colour as one pixel's bytes. 0 is the panel's own, so it's see-through.
    private static func bytes(_ hex: UInt32) -> UInt32 {
        hex == 0 ? 0 : (hex >> 16 & 0xFF) | (hex & 0xFF00) | (hex & 0xFF) << 16 | 0xFF00_0000
    }

    private static func picture(_ pixels: [UInt32], columns: Int, rows: Int) -> CGImage? {
        let data = pixels.withUnsafeBytes { Data($0) } as CFData
        guard let provider = CGDataProvider(data: data), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    /// Dusk, and at the right end the last of the sun, past a button's words.
    static func evening(_ size: CGSize, end: CGFloat) -> CGImage? {
        let columns = Int((size.width / 2).rounded(.up)), rows = Int((size.height / 2).rounded(.up))
        guard columns > 0, rows > 0 else { return nil }
        let colors = [0x5A1B45, 0x8F2638, 0xBC341A, 0xD63E0F, 0xFF5214, 0xFF8A24].map(bytes)
        let pixels = (0..<rows * columns).map { index in
            let x = Float(index % columns) + 0.5
            // The first four colours are dark enough for white words.
            let light = 0.06 + 0.54 * powf(x / Float(columns), 0.55) + 0.4 * step(Float(end), 0, 2 * (Float(columns) - x))
            return color(light, of: colors, at: place(index / columns, index % columns))
        }
        return picture(pixels, columns: columns, rows: rows)
    }
}

/// The main button's fill, in the sky's colours.
struct EveningFill: View {
    /// How far the button's words stay from its ends.
    static let end: CGFloat = 13

    var body: some View {
        GeometryReader { geometry in
            if let image = SkyScene.evening(geometry.size, end: Self.end) { Image(decorative: image, scale: 1).interpolation(.none).resizable() }
        }
    }
}

// MARK: Hours

/// What an hour looks like: where its light is, how far that reaches, and what else there is.
private struct Look {
    /// The middle of the sun or the moon in the header, and how big it is.
    var x: Float = 300
    var y: Float = 78
    var radius: Float = 21
    var isMoon = false
    var spread: Float = 1
    var power: Float = 1
    /// How much further under the sun the hills are than at sunset.
    var horizon: Float = 0
    var stars = 5
    /// Where the fence runs in the header, from the sun's middle.
    var fence: ClosedRange<Float>?
    let colors: Colors

    /// Nine colours, from no light to the most, on a dark panel and on a light one.
    struct Colors {
        let dark: [UInt32]
        let light: [UInt32]
    }

    static func at(_ hour: Sky.Hour) -> Look {
        switch hour {
        case .sunset: Look(fence: -92...90, colors: sunset)
        case .dusk: Look(y: 104, power: 0.8, horizon: -20, fence: -92...90, colors: sunset)
        // The rest have words on both sides. Their hills are higher, so the words stand on dark
        // ground, and the light is above them.
        case .red: Look(x: 270, y: 62, radius: 17, spread: 1.1, horizon: 3, stars: 2, colors: red)
        case .night: Look(x: 284, y: 58, radius: 12, isMoon: true, spread: 0.72, power: 0.78, horizon: 9, stars: 13, colors: night)
        // The sun rises, and the hills stay where they are.
        case let .dawn(up): Look(x: 276, y: 86 - 28 * up, radius: 16, spread: 1.15, power: 0.7 + 0.25 * up, horizon: 28 * up - 21, stars: 3, colors: dawn)
        }
    }

    private static let sunset = Colors(
        dark: [0, 0x1D1628, 0x33193B, 0x611D36, 0xA62F1B, 0xFF5214, 0xFF8A24, 0xFFB834, 0xFFE9BE],
        light: [0, 0xFFF4EC, 0xFFE4D3, 0xFFCBAA, 0xFFA678, 0xFF7A3D, 0xFF5214, 0xFF8A24, 0xFFC24D]
    )
    private static let red = Colors(
        dark: [0, 0x241318, 0x43131E, 0x721522, 0xAF1F22, 0xEF3B2C, 0xFF6967, 0xFF9A7A, 0xFFDCC0],
        light: [0, 0xFFF1EF, 0xFFDEDA, 0xFFC0BA, 0xFF968E, 0xF4605A, 0xE5413E, 0xFF7A55, 0xFFB98A]
    )
    private static let night = Colors(
        dark: [0, 0x131A2B, 0x15254A, 0x1B3B82, 0x3560C8, 0x5F8DFF, 0x97B9FF, 0xCBDDFF, 0xF6F8FF],
        light: [0, 0xF0F4FF, 0xDCE6FF, 0xBDD0FF, 0x93B1FF, 0x6690FF, 0x3F6BE8, 0x2A4FBF, 0xFFFFFF]
    )
    private static let dawn = Colors(
        dark: [0, 0x171A30, 0x262558, 0x4B3584, 0x8E4A9E, 0xE0637F, 0xFF8A5C, 0xFFBE73, 0xFFEFCB],
        light: [0, 0xFFF3F1, 0xFFE1E2, 0xFFC6CC, 0xFFA3A8, 0xFF7E7E, 0xFF8A5C, 0xFFAE5E, 0xFFD98A]
    )
}

// MARK: Reading over it

extension PanelModel {
    /// How well the header can be read: the least contrast between a letter beside the figure and
    /// the sky behind it, in a minute of the sky moving. 4.5 is what people with low vision need.
    public func headerContrast(isDark: Bool) -> Double {
        let header = HeaderView(model: self), palette = isDark ? Palette.dark : .light
        let scene = SkyScene(sky: Sky(hour: hour, words: header.words), stage: .header, isDark: isDark)
        let words = Array(zip(header.words, [palette.text2, header.aside?.isWarning == true ? palette.mango : palette.text2]))
        return stride(from: 0, to: 60, by: 3).map { SkyScene.contrast(of: words, over: scene.image(time: $0), on: palette.panel) }.min() ?? 0
    }

    /// The same for the main button and its words.
    public static var buttonContrast: Double {
        let size = CGSize(width: 170, height: Metrics.control)
        let words = CGRect(origin: .zero, size: size).insetBy(dx: EveningFill.end, dy: 6)
        return SkyScene.contrast(of: [(words, Palette.dark.onFill)], over: SkyScene.evening(size, end: EveningFill.end), on: Palette.dark.panel)
    }
}

private extension SkyScene {
    /// The least contrast of these words, taking what's behind them three pixels at a time, which
    /// is about a letter.
    static func contrast(of words: [(CGRect, Color)], over image: CGImage?, on panel: Color) -> Double {
        guard let image, let data = image.dataProvider?.data as Data? else { return 0 }
        let columns = image.width, paper = panel.resolve(in: EnvironmentValues())
        func luminance(_ color: Color.Resolved) -> Double { Double(0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue) }
        let light = (0..<columns * image.height).map { index in
            let alpha = Float(data[index * 4 + 3]) / 255
            let over = { (channel: Int, under: Float) in Float(data[index * 4 + channel]) / 255 + under * (1 - alpha) }
            return luminance(Color.Resolved(red: over(0, paper.red), green: over(1, paper.green), blue: over(2, paper.blue)))
        }
        var least = 21.0
        for (rect, color) in words {
            let text = luminance(color.resolve(in: EnvironmentValues()))
            for row in Int(rect.minY / 2)..<Int(rect.maxY / 2) - 2 {
                for column in Int(rect.minX / 2)..<Int(rect.maxX / 2) - 2 {
                    var sum = 0.0
                    for down in 0..<3 { for across in 0..<3 { sum += light[(row + down) * columns + column + across] } }
                    least = min(least, (max(text, sum / 9) + 0.05) / (min(text, sum / 9) + 0.05))
                }
            }
        }
        return least
    }
}
