import AppKit
import CorralCore
import SwiftUI

/// A worktree with something running in it: its name over the repository or branch it's of, its
/// memory over the port it serves, and between them the one thing to do about it. Click it to
/// see what's inside.
struct WorktreeRow: View {
    @Environment(\.palette) private var palette
    let checkout: Checkout
    let model: PanelModel

    /// Asking covers exactly these. If one exits or another starts, it asks again.
    private static func stopID(_ checkout: Checkout, _ groups: [ProcessGroup]) -> String {
        "wt:\(checkout.id):" + groups.map(\.id).sorted().joined(separator: ",")
    }

    /// What "Stop Everything" would stop, or put to sleep where it can. The rest is busy, or another
    /// app's to stop.
    private var stoppable: [ProcessGroup] {
        checkout.groups.filter { !model.stopping.contains($0.id) && (model.policy(for: $0) == .stop || model.canHibernate($0)) }
    }

    var body: some View {
        let open = model.expanded.contains(checkout.id)
        VStack(alignment: .leading, spacing: 0) {
            face(open: open)
            Fold(open: open) { WorktreeInside(checkout: checkout, model: model) }
        }
        .contextMenu { menu }
    }

    private func face(open: Bool) -> some View {
        let leaked = model.leakedOnly(checkout)
        let idle = model.idleAgents(in: checkout)
        let busy = checkout.groups.contains { model.stopping.contains($0.id) }
        let stopID = Self.stopID(checkout, leaked)
        let everything = stoppable
        let everythingID = "all:" + Self.stopID(checkout, everything)
        let state = state(leaked: !leaked.isEmpty, open: open)
        let port = checkout.groups.lazy.filter { [.stacks, .leaked, .other].contains($0.bucket) }.compactMap(\.ports.first).first
        // As tall open as closed, though open it may have less to say.
        let isTall = port != nil || self.state(leaked: !leaked.isEmpty, open: false) != nil
        let toggle = { withAnimation(Motion.layout) { model.toggle(checkout.id) } }
        return Row(height: isTall ? Metrics.row : Metrics.singleRow, action: toggle) {
            if model.armed == stopID { withAnimation(Motion.swap) { model.disarm() } }
        } content: { _ in
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    Chevron(open: open).frame(width: Metrics.textInset, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(checkout.name).font(Typeface.title).foregroundStyle(palette.text)
                            if !open, checkout.agents.contains(where: { $0.agent?.state == .working }) { WorkingStar() }
                        }
                        .frame(height: Metrics.titleLine)
                        if isTall {
                            Text(state?.text ?? "").font(Typeface.detail).foregroundStyle(state?.color ?? palette.text2).frame(height: Metrics.detailLine)
                        }
                    }
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(about)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(open ? "Expanded" : "Collapsed")
                .accessibilityAction(.default, toggle)
                Group {
                    if !model.canAct || busy {
                        EmptyView()
                    } else if model.armed == everythingID {
                        TwoClickCapsule(
                            id: everythingID, model: model, title: "Stop everything", small: true, help: "", armedHelp: Self.outcome(of: everything, in: checkout, model)
                        ) {
                            model.actions.stop(everything)
                        }
                    } else if !leaked.isEmpty {
                        TwoClickCapsule(
                            id: stopID, model: model, title: "Stop", small: true,
                            help: "Stop \(Format.names(leaked.map(\.displayTitle), limit: 1)). Whatever started \(leaked.count == 1 ? "it" : "them") has closed.",
                            armedHelp: "Click again to stop. \(leaked.count == 1 ? "It" : "They") won’t restart on \(leaked.count == 1 ? "its" : "their") own."
                        ) {
                            model.actions.stop(leaked)
                        }
                    } else if !idle.isEmpty {
                        MoonButton(count: idle.count, help: "Put \(Format.names(idle.map { "“\($0.displayTitle)”" }, limit: 2)) to sleep. That frees \(idle.count == 1 ? "its" : "their") memory, and Wake carries on from there.") {
                            model.actions.hibernate(idle)
                        }
                    }
                }
                .padding(.leading, 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Bytes(checkout.memory).frame(height: Metrics.titleLine)
                    if isTall {
                        ZStack {
                            if let port, !open { PortLink(port: port) { model.actions.open("http://localhost:\(port)") } }
                        }
                        .frame(height: Metrics.detailLine)
                    }
                }
                .frame(width: Metrics.value, alignment: .trailing)
            }
        }
    }

    /// What needs noticing about it, or else where it is: the repository a worktree is of, or
    /// the branch a repository is on. Open, it leaves an agent that needs you to that agent's line.
    private func state(leaked: Bool, open: Bool) -> (text: String, color: Color)? {
        let busy = checkout.groups.filter { model.stopping.contains($0.id) }
        if !busy.isEmpty {
            return (busy.contains { $0.agent != nil && model.policy(for: $0) == .hibernate } ? "Going to sleep…" : "Stopping…", palette.text2)
        }
        if leaked { return ("Leaked server", palette.coral) }
        if !open, checkout.agents.contains(where: { $0.agent?.state == .waiting }) { return ("Needs you", palette.mango) }
        let place = switch checkout.kind {
        case .main: checkout.branch
        case .worktree: checkout.repoName
        case .project: nil as String?
        }
        return place.map { ($0, palette.text2) }
    }

    private var about: String {
        var lines = [checkout.name, checkout.isMissing ? "Its folder is gone" : Format.path(checkout.path)]
        if checkout.kind != .project { lines.append(checkout.branch.map { "Branch \($0)" } ?? "On no branch") }
        if let edited = checkout.lastEdited { lines.append("Edited " + Format.ago(model.now.timeIntervalSince(edited))) }
        return lines.joined(separator: "\n")
    }

    /// What a click on "Stop everything?" does to what's running, line by line.
    private static func outcome(of groups: [ProcessGroup], in checkout: Checkout, _ model: PanelModel) -> String {
        let hibernates = groups.filter(model.canHibernate)
        let stops = groups.filter { !model.canHibernate($0) }
        let left = checkout.groups.count - groups.count
        var lines: [String] = []
        if !stops.isEmpty { lines.append("Stops \(Format.names(stops.map(\.displayTitle), limit: 6))") }
        if !hibernates.isEmpty { lines.append("Puts \(Format.names(hibernates.map { "“\($0.displayTitle)”" }, limit: 6)) to sleep") }
        if left > 0 { lines.append("Leaves \(DiskText.count(left, "thing", "things")) that \(left == 1 ? "is" : "are") working or that another app runs") }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder private var menu: some View {
        if !checkout.isMissing {
            Button("Show in Finder") { model.actions.reveal(checkout.path) }
            Button("Open in Terminal") { model.actions.openTerminal(checkout.path) }
        }
        Button("Copy Path") { model.actions.copy(checkout.path) }
        if model.canAct {
            let leaked = checkout.groups.filter { $0.bucket == .leaked && model.policy(for: $0) == .stop }
            if !leaked.isEmpty, !leaked.allSatisfy({ model.settings.keptServers.contains($0.id) }) {
                Button("Keep Running") { withAnimation(Motion.layout) { model.keep(leaked) } }
            }
            let everything = stoppable
            if !everything.isEmpty {
                Divider()
                // Opens it, to show what would stop. Asks for longer than a button does, since the
                // pointer has to come from this menu.
                Button("Stop Everything…") {
                    withAnimation(Motion.layout) { _ = model.expanded.insert(checkout.id) }
                    model.arm("all:" + Self.stopID(checkout, everything), for: 8)
                }
            }
        }
    }
}

/// What runs in a worktree, servers first, and the ways to open its folder.
struct WorktreeInside: View {
    let checkout: Checkout
    let model: PanelModel

    static let order: [Bucket] = [.leaked, .stacks, .build, .agents, .shared, .other]

    var body: some View {
        // Servers first, then builds, then agents, starting with any that need you, then the rest.
        let rank = { (group: ProcessGroup) -> (Int, Int) in
            let state = switch group.agent?.state {
            case .waiting: 0
            case .working: 1
            default: 2
            }
            return (Self.order.firstIndex(of: group.bucket) ?? Self.order.count, state)
        }
        let visible = checkout.groups
            .filter { $0.memory >= 4 << 20 || $0.agent != nil || !$0.ports.isEmpty }
            .sorted { (rank($0).0, rank($0).1, $1.memory) < (rank($1).0, rank($1).1, $0.memory) }
        let allLeaked = !model.leakedOnly(checkout).isEmpty
        VStack(alignment: .leading, spacing: 0) {
            ForEach(visible) { GroupItem(group: $0, saysLeaked: !allLeaked, model: model) }
            if !checkout.isMissing {
                ButtonRow {
                    Button("Show in Finder") { model.actions.reveal(checkout.path) }
                    Button("Open in Terminal") { model.actions.openTerminal(checkout.path) }
                }
                .buttonStyle(CapsuleStyle(small: true, fills: true))
                .padding(.leading, Metrics.inset + Metrics.textInset)
                .padding(.top, 6)
            }
        }
        .padding(.bottom, 12)
    }
}

/// A server, build, agent or service inside a row, with what can be done to it.
struct GroupItem: View {
    @Environment(\.palette) private var palette
    let group: ProcessGroup
    /// Whether to say that it leaked: not when its row says so already.
    var saysLeaked = true
    let model: PanelModel

    var body: some View {
        let policy = model.policy(for: group)
        let busy = model.stopping.contains(group.id)
        ItemRow(
            title: group.agent == nil ? group.titleWithoutPort : group.displayTitle, asks: model.armed == group.id,
            exit: { if model.armed == group.id { withAnimation(Motion.swap) { model.disarm() } } }
        ) {
            AppIcon(group)
        } status: {
            status(policy, busy: busy)
        } act: { hovering in
            if !busy { act(policy, hovering: hovering) }
        } trailing: {
            Bytes(group.memory, quiet: true)
        }
        .help(tooltip(policy))
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            ForEach(group.agent == nil ? group.ports : [], id: \.self) { port in
                Button("Open localhost:" + String(port)) { model.actions.open("http://localhost:\(port)") }
            }
            if model.canAct, model.canHibernate(group) {
                Button("Put to sleep") { model.actions.hibernate([group]) }
            }
            if model.canAct, policy == .stop {
                Button(model.armed == group.id ? "Stop it now" : "Stop…") {
                    if model.armed == group.id {
                        model.disarm()
                        model.actions.stop([group])
                    } else {
                        model.arm(group.id, for: 8)
                    }
                }
            }
        }
    }

    @ViewBuilder private func status(_ policy: StopPolicy, busy: Bool) -> some View {
        if busy {
            Text(policy == .hibernate ? "Going to sleep…" : "Stopping…")
        } else if let agent = group.agent {
            switch agent.state {
            case .working:
                HStack(spacing: 5) {
                    WorkingStar()
                    Text("Working")
                }
            case .waiting: Text("Needs you").foregroundStyle(palette.mango)
            case .idle: Text(Format.idle(agent.idleFor(now: model.now)))
            }
        } else {
            HStack(spacing: 8) {
                if group.bucket == .leaked, saysLeaked { Text("Leaked").foregroundStyle(palette.coral) }
                ForEach(group.ports.prefix(3), id: \.self) { port in
                    PortLink(port: port) { model.actions.open("http://localhost:\(port)") }
                }
            }
        }
    }

    @ViewBuilder private func act(_ policy: StopPolicy, hovering: Bool) -> some View {
        switch policy {
        case .hibernate:
            if model.canAct, model.canHibernate(group), hovering || model.isIdle(group) {
                IconButton(symbol: "moon.fill", help: "Put it to sleep. That frees its memory, and Wake carries on from there.", filled: true, tint: palette.moon) { model.actions.hibernate([group]) }
            }
        case .stop:
            if model.canAct, hovering || model.armed == group.id {
                StopIcon(id: group.id, model: model, help: stopHelp) { model.actions.stop([group]) }
            }
        case let .managed(managed):
            if let command = managed.command, hovering {
                IconButton(symbol: "doc.on.doc", help: "Copy “\(command)”") { model.actions.copy(command) }
            }
        }
    }

    private var stopHelp: String {
        guard let agent = group.agent else { return "Stop \(group.displayTitle)" }
        return "Stop \(group.displayTitle). \(agent.harness.displayName) can’t resume this session."
    }

    private func tooltip(_ policy: StopPolicy) -> String {
        var lines = [group.displayTitle]
        if let agent = group.agent {
            lines.append("\(agent.harness.displayName) in \(agent.host.name)")
            if agent.state == .working, policy == .hibernate { lines.append("Corral doesn’t put an agent to sleep while it’s working.") }
        } else {
            lines.append("Started " + Format.ago(model.now.timeIntervalSince(group.startedAt)))
        }
        if !group.ports.isEmpty { lines.append("Listening on " + group.ports.map { "localhost:\($0)" }.joined(separator: ", ")) }
        if group.isOrphaned { lines.append("Leaked: whatever started it has closed, so it runs until you stop it.") }
        if case let .managed(managed) = policy { lines.append(managed.reason) }
        for proc in group.processes.prefix(6) {
            lines.append("\(proc.pid)  \(Format.bytes(proc.memory))  \(proc.command)")
        }
        if group.processes.count > 6 { lines.append("and \(group.processes.count - 6) more") }
        return lines.joined(separator: "\n")
    }
}

/// Corral's star, where an agent is working right now.
struct WorkingStar: View {
    @Environment(\.palette) private var palette

    var body: some View { Star().fill(palette.ember).frame(width: 9, height: 9).accessibilityLabel("Working") }
}

/// ✕, then a coral "Stop?" that takes the second click where the first one was.
private struct StopIcon: View {
    let id: String
    let model: PanelModel
    let help: String
    let action: () -> Void

    var body: some View {
        let armed = model.armed == id
        ZStack(alignment: .trailing) {
            if armed {
                Button("Stop?") {
                    model.disarm()
                    action()
                }
                .buttonStyle(CapsuleStyle(kind: .danger, small: true))
                .help("Click again to stop. It won’t restart on its own.")
                .transition(.opacity)
            } else {
                IconButton(symbol: "xmark", help: help) { model.arm(id) }.transition(.opacity)
            }
        }
        .animation(Motion.swap, value: armed)
    }
}
