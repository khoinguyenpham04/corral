import CorralCore
import SwiftUI

/// What isn't a worktree, a line each until it's opened: services every worktree shares,
/// sleeping agents, other apps, and what Corral has done.
struct OtherRows: View {
    let model: PanelModel

    var body: some View {
        let snapshot = model.snapshot
        VStack(spacing: 0) {
            if !snapshot.shared.isEmpty {
                OpenRow(id: "shared", title: "Shared services", bytes: snapshot.sharedMemory, model: model) {
                    ForEach(snapshot.shared) { GroupItem(group: $0, model: model) }
                }
            }
            if !model.hibernated.isEmpty {
                OpenRow(id: "hibernated", title: "Sleeping agents", model: model) {
                    Capped(id: "hibernated", items: model.hibernated, model: model) { HibernatedItem(record: $0, model: model) }
                    if model.hibernated.count > 1 {
                        InsideButton("Wake all") { model.actions.wake(model.hibernated) }
                    }
                }
            }
            if !snapshot.elsewhere.isEmpty {
                OpenRow(id: "elsewhere", title: "Other apps", model: model) {
                    if let summary = snapshot.system.summary { MacMemory(summary: summary) }
                    Capped(id: "elsewhere", items: Array(snapshot.elsewhere.prefix(20)), model: model) { app in
                        ItemRow(title: app.name) {
                            AppIcon(app)
                        } status: {
                            EmptyView()
                        } act: { _ in
                            EmptyView()
                        } trailing: {
                            Bytes(app.memory, quiet: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !model.activity.isEmpty {
                OpenRow(id: "activity", title: "Activity", model: model) {
                    Capped(id: "activity", items: Array(model.activity.prefix(20)), model: model) { entry in
                        ActivityItem(entry: entry, canRestore: model.savedCopies.contains { $0.folder == entry.saved?.copy })
                    }
                    InsideButton("Show log in Finder") { model.actions.reveal(ActivityLog.shared.url.path) }
                }
            }
        }
    }
}

/// How full the Mac's memory is, over the apps that fill it.
private struct MacMemory: View {
    @Environment(\.palette) private var palette
    let summary: String

    var body: some View {
        Row(height: Metrics.item) { _ in
            Text(summary)
                .font(Typeface.detail.monospacedDigit())
                .foregroundStyle(palette.text2)
                .lineLimit(1)
                .padding(.leading, Metrics.textInset)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help("An app’s number includes memory that macOS compressed or moved to disk, as in Activity Monitor. Together they can come to more than your Mac has.")
    }
}

/// A row that opens in place.
private struct OpenRow<Inside: View>: View {
    let id: String
    let title: String
    var bytes: UInt64?
    let model: PanelModel
    @ViewBuilder let inside: () -> Inside

    var body: some View {
        let open = model.expanded.contains(id)
        VStack(alignment: .leading, spacing: 0) {
            FoldRow(title: title, bytes: bytes, open: open) { withAnimation(Motion.layout) { model.toggle(id) } }
            Fold(open: open) {
                inside()
                Color.clear.frame(height: 10)
            }
        }
        .id(id)
    }
}

/// The first few of a list, and the rest once they're asked for.
private struct Capped<Item: Identifiable, Line: View>: View {
    let id: String
    let items: [Item]
    let model: PanelModel
    @ViewBuilder let line: (Item) -> Line

    var body: some View {
        let all = model.uncapped.contains(id)
        let shown = PanelModel.shown(items.count, of: 5)
        ForEach(all ? items : Array(items.prefix(shown))) { line($0) }
        if shown < items.count {
            ShowMore(count: items.count - shown, open: all) { withAnimation(Motion.layout) { model.toggleCap(id) } }
        }
    }
}

/// A button for everything in an open row, under it.
private struct InsideButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .buttonStyle(CapsuleStyle(small: true))
            .padding(.leading, Metrics.inset + Metrics.textInset)
            .padding(.top, 6)
    }
}

private struct HibernatedItem: View {
    let record: HibernationRecord
    let model: PanelModel

    var body: some View {
        ItemRow(title: record.title) {
            AppIcon(record.harness)
        } status: {
            EmptyView()
        } act: { hovering in
            if hovering {
                IconButton(symbol: "xmark", help: "Remove it from this list. The session stays in its agent’s history.") { model.actions.forget([record]) }
            }
        } trailing: {
            Button("Wake") { model.actions.wake([record]) }
                .buttonStyle(CapsuleStyle(small: true))
                .help(record.resume.shellLine ?? "Open it in \(record.host.name)")
        }
        .help(about)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(record.title)
        .accessibilityActions {
            Button("Wake") { model.actions.wake([record]) }
            Button("Remove from this list") { model.actions.forget([record]) }
        }
    }

    private var about: String {
        [
            record.title, "\(record.harness.displayName) in \(record.host.name)", record.checkout.map { "Worked in \($0)" },
            "Put to sleep " + Format.ago(model.now.timeIntervalSince(record.hibernatedAt)), "Used \(Format.bytes(record.memory))",
        ]
        .compactMap { $0 }.joined(separator: "\n")
    }
}

private struct ActivityItem: View {
    @Environment(\.palette) private var palette
    let entry: ActivityEntry
    /// It's a worktree that's still under Recently deleted.
    let canRestore: Bool

    var body: some View {
        Row(height: Metrics.item) { _ in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Self.sentence(entry)).font(Typeface.body).foregroundStyle(palette.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(Self.time(entry.date)).font(Typeface.detail).foregroundStyle(palette.text2).lineLimit(1).fixedSize()
            }
            .padding(.leading, Metrics.textInset)
        }
        .help(about)
        .accessibilityElement(children: .combine)
    }

    private var about: String {
        var lines = [Self.sentence(entry) + " " + entry.source.label]
        if let checkout = entry.checkout { lines.append("In \(checkout)") }
        if ![.woke, .forgot, .restored].contains(entry.action), entry.memory > 0 {
            lines.append("Freed \(entry.action == .trashed ? Format.size(entry.memory) : Format.bytes(entry.memory))")
        }
        lines += entry.processes.map { "\($0.pid)  \($0.command)" }
        if canRestore, entry.action == .trashed { lines.append("Restore it under Recently deleted on the Disk tab.") }
        return lines.joined(separator: "\n")
    }

    static func sentence(_ entry: ActivityEntry) -> String {
        switch entry.action {
        case .stopped: "Stopped \(entry.title)"
        case .hibernated: "Put “\(entry.title)” to sleep"
        case .woke: "Woke “\(entry.title)”"
        case .forgot: "Removed “\(entry.title)”"
        case .failed: "Couldn’t stop \(entry.title)"
        case .trashed: "Moved “\(entry.title)” to the Trash"
        case .restored: "Restored “\(entry.title)”"
        }
    }

    /// "3:02 PM" today, "Oct 14" before.
    static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day())
    }
}
