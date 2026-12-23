// `corral-preview --bench` times the Disk tab in a real window, off screen: opening it, and what
// each 2 s sample costs while it's open. `--bench 100` times only that many worktrees, in under a
// minute. Build with --release for numbers that mean something.
import AppKit
import CorralCore
import CorralUI
import Foundation
import QuartzCore
import SwiftUI

private func cpuTime() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

private func ms(_ seconds: Double) -> String { String(format: "%.1f ms", seconds * 1000) }

@MainActor
private func spin(_ seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.05))) }
}

@MainActor
func panelWindow(_ model: PanelModel) -> NSWindow {
    let host = NSHostingView(rootView: PanelHost(model: model, dismiss: {}))
    host.sizingOptions = []
    let window = BenchWindow(contentRect: NSRect(x: -9000, y: -9000, width: Metrics.panelWidth + 56, height: 1100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    return window
}

/// The same report in memory of its own, as every sample builds a new one.
private func rebuilt(_ report: DiskReport) -> DiskReport { DiskReport(worktrees: report.worktrees.map { $0 }) }

private func process(_ index: Int) -> ProcessRecord {
    ProcessRecord(
        pid: Int32(50_000 + index), ppid: 1, pgid: Int32(50_000 + index), uid: 501, startedAt: Date(), tty: nil, path: "/usr/bin/node", args: ["node"],
        cwd: "/Users/someone/Developer/somewhere/project-\(index)", footprint: 0, cpuTime: 0
    )
}

/// The kind of window the panel is in, which taps need, far off any screen.
final class BenchWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@MainActor
func runBench() {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let suite = "io.github.khoinguyenpham04.corral.bench"
    let defaults = UserDefaults(suiteName: suite)!
    // `--bench grow` only keeps sizes changing, and `--bench grow go` rows leaving, to attach a profiler to.
    let growing = CommandLine.arguments.contains("grow")
    let asked = CommandLine.arguments.compactMap { Int($0) }
    for count in growing ? [100] : asked.isEmpty ? [15, 100, 1000] : asked {
        defaults.removePersistentDomain(forName: suite)
        let start = Date()
        let model = PanelModel(settings: CorralSettings(defaults: defaults), now: start)
        model.tab = .disk
        model.maxListHeight = 800
        model.savedCopies = PreviewData.savedCopies(now: start)
        let report = PreviewData.disk(count: count, now: start)
        let snapshot = PreviewData.snapshot(now: start)
        let window = panelWindow(model)
        model.isShown = true

        func show() -> Double {
            let began = CACurrentMediaTime()
            model.now = Date()
            model.snapshot = snapshot
            model.disk = report
            model.openCount += 1
            window.orderFrontRegardless()
            window.contentView!.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            // What the first layout set off: the list's height, once it's known.
            RunLoop.main.run(mode: .default, before: Date())
            window.contentView!.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            return CACurrentMediaTime() - began
        }
        let first = show()
        if growing {
            var report = report
            for index in 0..<20 {
                if CommandLine.arguments.contains("go") { report.worktrees.remove(at: 1) } else { report.worktrees[index].usage?.freeable += 50 << 20 }
                model.measured(report)
                spin(1)
            }
            return
        }
        spin(2.5)
        var again: [Double] = []
        for _ in 0..<5 {
            window.orderOut(nil)
            spin(0.2)
            again.append(show())
            spin(2)
        }

        // Nothing but the run loop, then a sample every 2 s, as AppStore publishes them.
        let samples = asked.isEmpty ? 8 : 4
        var before = cpuTime()
        spin(Double(samples) * 2)
        let idle = cpuTime() - before
        before = cpuTime()
        for _ in 0..<samples {
            withAnimation(Motion.data) {
                model.now = Date()
                model.snapshot = snapshot
            }
            model.measured(rebuilt(report))
            spin(2)
        }
        let sampled = cpuTime() - before
        before = cpuTime()
        var changing = report
        for index in 0..<samples {
            withAnimation(Motion.data) { model.now = Date() }
            changing.worktrees[index].usage?.freeable += 50 << 20
            model.measured(changing)
            spin(2)
        }
        let changed = cpuTime() - before

        // One goes, which slides the rest up.
        before = cpuTime()
        for _ in 0..<samples {
            changing.worktrees.remove(at: 1)
            model.measured(changing)
            spin(2)
        }
        let removed = cpuTime() - before

        // The rest of a sample: working out the report, which AppStore does on the main thread.
        let processes = (0..<700).map { process($0) }
        let worktrees = report.worktrees.map(\.worktree)
        let measured = Dictionary(uniqueKeysWithValues: report.worktrees.map {
            ($0.id, WorktreeStore.Measured(usage: $0.usage!, git: $0.git!, measuredAt: start, signature: ""))
        })
        let landings = Dictionary(uniqueKeysWithValues: report.worktrees.map { ($0.id, $0.landing!) })
        var began = CACurrentMediaTime()
        for _ in 0..<5 {
            _ = IdleWorktrees.report(worktrees, measured: measured, running: [], processes: processes, hibernated: [], landings: landings)
        }
        let reporting = (CACurrentMediaTime() - began) / 5
        began = CACurrentMediaTime()
        for _ in 0..<20 { _ = DiskList(report, now: start) }
        let laying = (CACurrentMediaTime() - began) / 20
        began = CACurrentMediaTime()
        for _ in 0..<20 { _ = DiskList(report, now: start, sort: .name) }
        let naming = (CACurrentMediaTime() - began) / 20
        began = CACurrentMediaTime()
        for _ in 0..<20 { _ = DiskList(report, now: start, query: "billing") }
        let searching = (CACurrentMediaTime() - began) / 20

        setlinebuf(stdout)
        print("""
        \(count) worktrees
          open, first time     \(ms(first))
          open again           \(ms(again.sorted()[2])) median of 5, worst \(ms(again.max()!))
          a sample, no change  \(ms(max(0, sampled - idle) / Double(samples))) CPU over 2 s (idle panel \(ms(idle / Double(samples))))
          a sample, one grew   \(ms(max(0, changed - idle) / Double(samples))) CPU over 2 s
          a sample, one left   \(ms(max(0, removed - idle) / Double(samples))) CPU over 2 s
          list: lay out \(ms(laying)), by name \(ms(naming)), search \(ms(searching))
          IdleWorktrees.report \(ms(reporting)) with 700 processes (CorralCore)
        """)
        window.orderOut(nil)
    }
    defaults.removePersistentDomain(forName: suite)
}
