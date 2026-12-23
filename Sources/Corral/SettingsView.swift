import AppKit
import CorralCore
import CorralUI
import SwiftUI

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let model: PanelModel
    private let updates: Updates
    private let uninstall: @MainActor () -> Void

    init(model: PanelModel, updates: Updates, uninstall: @escaping @MainActor () -> Void) {
        self.model = model
        self.updates = updates
        self.uninstall = uninstall
    }

    /// Opens in the middle of the screen the pointer is on, which is where Corral was just used.
    /// One that's open already comes to the front where it is.
    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let window = self.window ?? make(for: screen)
        self.window = window
        if !window.isVisible || window.screen != screen { place(window, on: screen) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // An app without a Dock icon isn't always given the front when it asks.
        window.orderFrontRegardless()
    }

    private func make(for screen: NSScreen) -> NSWindow {
        // The window is as tall as what's in it, so nothing scrolls unless the screen is short.
        let view = SettingsView(settings: model.settings, model: model, updates: updates, uninstall: uninstall)
            .frame(maxHeight: screen.visibleFrame.height - 40)
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = .preferredContentSize
        // The banner starts at the very top, behind the title bar.
        controller.safeAreaRegions = []
        let window = NSWindow(contentViewController: controller)
        window.title = "Corral Settings"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        // The sky goes up behind it, and says whose settings these are.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        // On the desktop you're on, not the one it was last open on.
        window.collectionBehavior = .moveToActiveSpace
        return window
    }

    /// In the middle, a little above halfway up. Its size comes first: until it's laid out the
    /// window is a dot, and the middle of a dot is nowhere near the middle of the window.
    private func place(_ window: NSWindow, on screen: NSScreen) {
        if let view = window.contentViewController?.view {
            // Twice: how tall it is depends on how wide it is, which it only knows after the first.
            for _ in 0..<2 {
                view.layoutSubtreeIfNeeded()
                window.setContentSize(view.fittingSize)
            }
        }
        let room = screen.visibleFrame, size = window.frame.size
        window.setFrameOrigin(NSPoint(x: (room.midX - size.width / 2).rounded(), y: (room.minY + (room.height - size.height) * 0.55).rounded()))
    }
}

/// One line per setting: its name and its control. What else there is to say about one is in its
/// tooltip.
struct SettingsView: View {
    @Bindable var settings: CorralSettings
    let model: PanelModel
    let updates: Updates
    let uninstall: @MainActor () -> Void
    @State private var opensAtLogin = LoginItem.isEnabled
    @State private var command = CommandLineTool.installedAt
    @State private var commandError: String?
    @State private var updateStatus: (message: String, detail: String?)?
    @State private var isChecking = false

    var body: some View {
        VStack(spacing: 0) {
            SettingsBanner(width: Self.width)
            ViewThatFits(in: .vertical) {
                form.fixedSize(horizontal: false, vertical: true)
                form
            }
            // The space a form leaves above its first group: the banner has its own.
            .padding(.top, -12)
        }
        .frame(width: Self.width)
    }

    private static let width: CGFloat = 460

    private var form: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { LoginItem.set(opensAtLogin) }
                LabeledContent("Shortcut") { ShortcutRecorder(shortcut: $settings.shortcut) }
                    .help("Opens and closes Corral from any app")
                Picker("Menu bar shows", selection: $settings.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                terminal
                commandLineTool
                Toggle("Read-only", isOn: $settings.readOnly)
                    .disabled(settings.readOnlyIsManaged)
                    .help("Corral never stops or moves anything." + (settings.readOnlyIsManaged ? " Your organization turned this on." : ""))
            }

            Section {
                Picker("Suggest sleep", selection: $settings.idleMinutes) {
                    ForEach(options([15, 30, 60, 120, 240], settings.idleMinutes), id: \.self) { Text("After \(Self.duration(minutes: $0)) idle").tag($0) }
                }
                Picker("Sleep automatically", selection: hibernateAfter) {
                    ForEach(hibernateChoices, id: \.self) { Text($0 == 0 ? "Never" : "After \(Self.duration(minutes: $0 * 60)) idle").tag($0) }
                }
                .disabled(settings.readOnly || hibernateChoices.count == 1)
                .help("Agents that are working or need you are left alone")
                Toggle("Include Claude Desktop sessions", isOn: $settings.hibernateDesktopSessions)
            } header: {
                Text("Agents")
            } footer: {
                Text("A sleeping agent uses no memory. Wake it, and it carries on where it left off.")
            }

            Section("Notifications") {
                Toggle("Low memory", isOn: $settings.pressureAlerts)
                Picker("Memory moved to disk", selection: swapLimit) {
                    Text("Never").tag(0)
                    ForEach(options([4, 8, 16, 32, 64], settings.swapAlertGB), id: \.self) { Text("Over \($0) GB").tag($0) }
                }
                .help("macOS moves memory to disk, called swap, when it runs out. Everything gets slower then.")
            }

            // Further below the last group than its own rows are, though it has no name.
            Section(header: Color.clear.frame(height: 1).accessibilityHidden(true)) {
                LabeledContent("Version \(UpdateCheck.currentVersion)") { update }
                Toggle("Check for updates daily", isOn: $settings.checkForUpdates)
                    .disabled(settings.isManaged("checkForUpdates"))
                    .help("Corral asks GitHub for new releases, without an account")
                HStack(spacing: 16) {
                    Link("Send Feedback", destination: UpdateCheck.feedback)
                    Link("View on GitHub", destination: URL(string: UpdateCheck.project)!)
                    Spacer()
                    Button("Uninstall Corral…", role: .destructive, action: uninstall)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var terminal: some View {
        Picker("Terminal", selection: $settings.resumeTerminal) {
            Text("Automatic").tag("auto")
            Divider()
            ForEach(Resumer.terminals.filter { Resumer.isInstalled($0.id) }, id: \.id) { terminal in
                Label { Text(terminal.name) } icon: {
                    if let icon = Icons.menu(terminal.id) { Image(nsImage: icon) }
                }
                .tag(terminal.id)
            }
            Divider()
            Text("Copy the command instead").tag("copy")
        }
        .help("Where Corral wakes agents and opens folders. Automatic wakes an agent in the terminal it ran in.")
    }

    @ViewBuilder private var commandLineTool: some View {
        LabeledContent("Command line tool") {
            if let command {
                Text(Format.path(command.path)).textSelection(.enabled)
            } else {
                Button("Install") {
                    do {
                        command = try CommandLineTool.install()
                        commandError = nil
                    } catch {
                        commandError = error.localizedDescription
                    }
                }
            }
        }
        .help("Corral in a terminal. Try corral ls or corral sleep.")
        if let commandError { Text(commandError).foregroundStyle(.red) }
    }

    private var update: some View {
        HStack(spacing: 8) {
            if let updateStatus, model.update == nil { Text(updateStatus.message).help(updateStatus.detail ?? "") }
            if let update = model.update {
                Button(model.installing ? "Installing…" : "Install \(update.version)") { model.actions.installUpdate(update) }.disabled(model.installing)
            } else {
                Button("Check for Updates") {
                    isChecking = true
                    Task {
                        updateStatus = await updates.check()
                        isChecking = false
                    }
                }
                .disabled(isChecking)
            }
        }
    }

    /// Off and how long in one menu: zero is off.
    private var hibernateAfter: Binding<Int> {
        Binding { settings.autoHibernate ? settings.autoHibernateHours : 0 } set: { hours in
            settings.autoHibernate = hours > 0
            if hours > 0 { settings.autoHibernateHours = hours }
        }
    }

    /// Hours, after never. What a configuration profile sets leaves less to choose from.
    private var hibernateChoices: [Int] {
        let hours = settings.isManaged("autoHibernateHours") ? [settings.autoHibernateHours] : options([1, 2, 4, 8, 24], settings.autoHibernateHours)
        guard settings.isManaged("autoHibernate") else { return [0] + hours }
        return settings.autoHibernate ? hours : [0]
    }

    private var swapLimit: Binding<Int> {
        Binding { settings.swapAlert ? settings.swapAlertGB : 0 } set: { limit in
            settings.swapAlert = limit > 0
            if limit > 0 { settings.swapAlertGB = limit }
        }
    }

    /// The usual choices, and the one that's set when it's another, say from a configuration profile.
    private func options(_ usual: [Int], _ current: Int) -> [Int] { usual.contains(current) ? usual : (usual + [current]).sorted() }

    private static func duration(minutes: Int) -> String {
        minutes % 60 == 0 ? DiskText.count(minutes / 60, "hour", "hours") : DiskText.count(minutes, "minute", "minutes")
    }
}

/// Click, then press the new shortcut. Escape cancels; Delete clears it.
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut?
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            let canClear = shortcut != nil && !recording
            Button {
                shortcut = nil
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove the shortcut")
            .opacity(canClear ? 1 : 0)
            .disabled(!canClear)
            Button {
                recording ? stop() : start()
            } label: {
                // As wide as the longest it can say, so it keeps its size.
                ZStack {
                    Text("Press a shortcut").hidden()
                    Text(recording ? "Press a shortcut" : shortcut?.display ?? "Record shortcut")
                }
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let key = event.charactersIgnoringModifiers?.uppercased() ?? ""
            MainActor.assumeIsolated {
                if keyCode == 53 { stop(); return }
                if keyCode == 51 { shortcut = nil; stop(); return }
                guard !flags.intersection([.command, .option, .control]).isEmpty, !key.isEmpty else { return }
                var carbon: UInt32 = 0
                var symbols = ""
                if flags.contains(.control) { carbon |= 4096; symbols += "⌃" }
                if flags.contains(.option) { carbon |= 2048; symbols += "⌥" }
                if flags.contains(.shift) { carbon |= 512; symbols += "⇧" }
                if flags.contains(.command) { carbon |= 256; symbols += "⌘" }
                shortcut = Shortcut(keyCode: UInt32(keyCode), modifiers: carbon, display: symbols + key)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
