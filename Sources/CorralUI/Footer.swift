import CorralCore
import SwiftUI

/// What to do about the list above. A toast takes the footer's place for a few seconds, and
/// closing it puts the buttons back. One button is filled, and while another asks for its second
/// click, that's the one.
struct FooterView: View {
    let model: PanelModel
    /// Just after a toast goes, so a click meant for its Undo doesn't land on the button
    /// fading in where it was.
    @State private var settling = false

    /// Nothing to say or do, so the panel ends right below its rows.
    private var isEmpty: Bool {
        guard model.toast == nil, model.canAct else { return false }
        switch model.tab {
        case .memory:
            return model.snapshot.takenAt != .distantPast && model.idleAgents.isEmpty && model.leakedServers.allSatisfy { model.stopping.contains($0.id) }
        case .disk:
            return model.disk != nil && model.review == nil && model.list.finished.isEmpty && model.list.unfinished.isEmpty
        }
    }

    var body: some View {
        ZStack {
            if let toast = model.toast {
                ToastBar(toast: toast, model: model)
                    .id(toast.id)
                    .transition(Motion.rise)
            } else {
                Group {
                    switch model.tab {
                    case .memory: MemoryControls(model: model)
                    case .disk: DiskControls(model: model)
                    }
                }
                .allowsHitTesting(!settling)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, Metrics.inset)
        .padding(.vertical, 14)
        .frame(minHeight: 56)
        .frame(height: isEmpty ? 6 : nil, alignment: .top)
        .contentShape(Rectangle())
        // A toast stays while the pointer rests on it: someone's reading it, or reaching for Undo.
        .onHover { model.holdsToast = $0 }
        .onChange(of: model.toast?.id) { old, new in
            guard old != nil, new == nil else { return }
            settling = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                settling = false
            }
        }
        .animation(Motion.swap, value: model.toast?.id)
        .animation(Motion.layout, value: isEmpty)
    }
}

/// Stop the leaked servers, in two clicks, and put the idle agents to sleep, in one, with Undo.
struct MemoryControls: View {
    let model: PanelModel

    var body: some View {
        let leaked = model.leakedServers.filter { !model.stopping.contains($0.id) }
        let idle = model.idleAgents
        if model.canAct {
            // The moon goes first when both don't fit on the line, and then what each frees.
            ViewThatFits(in: .horizontal) {
                buttons(leaked, idle, sized: true, moon: true, named: true)
                buttons(leaked, idle, sized: true, moon: true)
                buttons(leaked, idle, sized: true, moon: false)
                buttons(leaked, idle, sized: false, moon: true)
            }
            .animation(Motion.swap, value: leaked.map(\.id))
            .animation(Motion.swap, value: idle.map(\.id))
        } else {
            ReadOnlyLabel(managed: model.settings.readOnlyIsManaged).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func buttons(_ leaked: [ProcessGroup], _ idle: [ProcessGroup], sized: Bool, moon: Bool, named: Bool = false) -> some View {
        ButtonRow(isFooter: true) {
            if !leaked.isEmpty {
                let it = leaked.count == 1 ? "it" : "them"
                // Asking covers exactly these servers. If one exits or another leaks, it asks again.
                TwoClickCapsule(
                    id: "leaked:" + leaked.map(\.id).sorted().joined(separator: ","), model: model,
                    title: "Stop \(leaked.count) leaked", amount: sized ? Format.bytes(leaked.reduce(0) { $0 + $1.memory }) : nil, fills: true,
                    help: "\(Format.names(leaked.map(\.displayTitle), limit: 2)): still running after whatever started \(it) closed. Right-click to keep \(it) running.",
                    armedHelp: "Click again to stop \(it). \(leaked.count == 1 ? "It won’t restart on its" : "They won’t restart on their") own."
                ) {
                    model.actions.stop(leaked)
                }
                .contextMenu {
                    Button("Keep Running") { withAnimation(Motion.layout) { model.keep(leaked) } }
                }
                .transition(.opacity)
            }
            if !idle.isEmpty {
                Button { model.actions.hibernate(idle) } label: {
                    CapsuleLabel(symbol: moon ? "moon.fill" : nil, title: named ? "Put \(DiskText.count(idle.count, "agent", "agents")) to sleep" : "Put \(idle.count) to sleep", amount: sized ? Format.bytes(idle.reduce(0) { $0 + $1.memory }) : nil)
                }
                .buttonStyle(CapsuleStyle(kind: model.armed == nil ? .primary : .quiet, fills: true))
                .help("Stops \(Format.names(idle.map(\.displayTitle), limit: 3)) and frees \(idle.count == 1 ? "its" : "their") memory. Wake carries on from there.")
                .transition(.opacity)
            }
        }
    }
}

/// The Disk tab's footer: Review for what's checked; on the review page, Cancel and Move to
/// Trash; and Stop moving while they do. Move to Trash ignores the first moment after it
/// appears, so a double-click on Review can't press it.
struct DiskControls: View {
    let model: PanelModel

    var body: some View {
        HStack(spacing: 8) {
            if let progress = model.cleaning {
                cleaning(progress)
            } else if let review = model.review {
                reviewing(review)
            } else {
                choosing
            }
        }
    }

    @ViewBuilder private var choosing: some View {
        if !model.canAct { ReadOnlyLabel(managed: model.settings.readOnlyIsManaged) }
        Spacer(minLength: 0)
        if model.canAct, !model.list.finished.isEmpty || !model.list.unfinished.isEmpty {
            let checked = model.checked
            Button { model.pressReview() } label: {
                CapsuleLabel(title: checked.isEmpty ? "Review" : "Review " + DiskText.count(checked.count, "worktree", "worktrees"), amount: checked.isEmpty ? nil : Format.size(DiskReport.freeable(checked)))
            }
            .buttonStyle(CapsuleStyle(kind: model.armed == nil ? .primary : .quiet))
            .disabled(checked.isEmpty)
            .help(checked.isEmpty ? "Select the worktrees you’re done with" : "See what’s in them before anything moves")
            .keyRing(model.stop == .primary)
        }
    }

    private func reviewing(_ review: CleanUpReview) -> some View {
        let isOver = review.staying.count == review.rows.count
        let count = review.wanted.count
        return ButtonRow(isFooter: true) {
            Button(isOver ? "Done" : "Cancel") { model.actions.cancelReview() }
                .buttonStyle(CapsuleStyle(fills: true))
                .keyRing(model.stop == .secondary)
            if !isOver {
                Button { model.confirmReview() } label: {
                    Text(
                        review.isChecking ? "Checking \(review.checked.formatted()) of \(review.rows.count.formatted())"
                            : count < 2 ? "Move to Trash" : "Move \(count.formatted()) to Trash"
                    )
                    .monospacedDigit()
                }
                .buttonStyle(CapsuleStyle(kind: .primary, fills: true))
                .disabled(!review.isReady || !model.canAct)
                .help("Branches and commits stay. You get the space back once you empty the Trash, and until then Undo restores them as they were.")
                .keyRing(model.stop == .primary)
            }
        }
    }

    @ViewBuilder private func cleaning(_ progress: DiskReport.Progress) -> some View {
        Quiet(text: model.stopsCleaning ? "Stopping after this one" : "Moving \(min(progress.done + 1, progress.total).formatted()) of \(progress.total.formatted())")
        Spacer(minLength: 0)
        Button("Stop moving") { model.stopCleaning() }
            .buttonStyle(CapsuleStyle())
            .disabled(model.stopsCleaning)
            .help("The one that’s moving finishes, and the rest stay")
            .keyRing(model.stop == .primary)
    }
}

/// How far something has got.
private struct Quiet: View {
    @Environment(\.palette) private var palette
    let text: String

    var body: some View {
        Text(text).font(Typeface.body.monospacedDigit()).foregroundStyle(palette.text2).lineLimit(1)
    }
}

private struct ReadOnlyLabel: View {
    @Environment(\.palette) private var palette
    let managed: Bool

    var body: some View {
        Text("Read-only")
            .font(Typeface.body)
            .foregroundStyle(palette.text2)
            .help("Corral can’t stop or move anything. " + (managed ? "Your organization turned this on." : "You can change this in Settings."))
    }
}

/// What just happened, a second line only when something didn't go as asked, and Undo.
private struct ToastBar: View {
    @Environment(\.palette) private var palette
    let toast: Toast
    let model: PanelModel

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(toast.message).font(Typeface.title).foregroundStyle(palette.text).lineLimit(2)
                if let detail = toast.detail { Text(detail).font(Typeface.detail).foregroundStyle(palette.text2).lineLimit(4) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .help([toast.message, toast.detail].compactMap { $0 }.joined(separator: "\n"))
            Spacer(minLength: 0)
            if let action = toast.action {
                Button("Undo") {
                    model.toast = nil
                    model.actions.undo(action)
                }
                .buttonStyle(CapsuleStyle())
                .keyRing(model.stop == .primary)
            }
            IconButton(symbol: "xmark", help: "Dismiss", filled: true, size: Metrics.control) { model.toast = nil }
        }
        .accessibilityElement(children: .contain)
    }
}
