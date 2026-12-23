import CorralCore
import SwiftUI

/// What's worth knowing above the list, at most one thing at a time: that the icon is hidden, a
/// new version, a disk that's almost full, and opening Corral at login.
struct Notices: View {
    let model: PanelModel

    var body: some View {
        if model.hidesIcon {
            let shortcut = model.settings.shortcut?.display
            Notice(
                title: "Corral’s icon doesn’t fit in your menu bar", detail: shortcut.map { "Press \($0) to open Corral" },
                button: shortcut == nil ? ("Set a shortcut", { model.actions.openSettings() }) : nil
            ) {
                UserDefaults.standard.set(true, forKey: "hiddenIconNoticeDismissed")
                withAnimation(Motion.layout) { model.hidesIcon = false }
            }
        } else if let update = model.visibleUpdate {
            Notice(
                title: "Corral \(update.version) is available", link: ("What’s new", { model.actions.open(update.page.absoluteString) }),
                button: ("Install", { model.actions.installUpdate(update) }), busyTitle: "Installing…", isBusy: model.installing
            ) {
                withAnimation(Motion.layout) { model.settings.skippedUpdate = update.version }
            }
        } else if let freeable = model.diskNudge {
            Notice(
                title: "Your disk is almost full", detail: "Idle worktrees take \(Format.size(freeable))",
                button: ("Show worktrees", {
                    model.hideNudge()
                    model.select(.disk)
                })
            ) {
                withAnimation(Motion.layout) { model.hideNudge() }
            }
        } else if model.offersLogin, model.tab == .memory {
            Notice(title: "Open Corral when you log in", button: ("Turn on", {
                model.actions.setOpenAtLogin(true)
                model.dismissLogin()
            })) {
                withAnimation(Motion.layout) { model.dismissLogin() }
            }
        }
    }
}

/// A notice: one line, a second if it needs one, and what to do about it. ✕ puts it away.
private struct Notice: View {
    @Environment(\.palette) private var palette
    let title: String
    var detail: String?
    var link: (title: String, action: () -> Void)?
    var button: (title: String, action: () -> Void)?
    /// What the button says while it works.
    var busyTitle: String?
    var isBusy = false
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typeface.title).foregroundStyle(palette.text)
                if let detail { Text(detail).font(Typeface.detail).foregroundStyle(palette.text2) }
                if let link { WebLink(title: link.title, open: link.action) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let button {
                Button(action: button.action) {
                    SteadyLabel(text: isBusy ? busyTitle ?? button.title : button.title, longest: busyTitle ?? button.title)
                }
                .buttonStyle(CapsuleStyle(small: true))
                .disabled(isBusy)
            }
            IconButton(symbol: "xmark", help: "Dismiss", action: dismiss)
        }
        .padding(.leading, Metrics.inset - Metrics.gutter)
        // The ✕ itself ends on the right line; the circle it gets under the pointer reaches past it.
        .padding(.trailing, 3)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.hover))
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .transition(.opacity)
    }
}
