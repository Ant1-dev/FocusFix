import AppKit
import SwiftUI

/// Owns the first-run window. AppKit-hosted because a SwiftUI `Window` scene in a
/// menu-bar-only app can't be reliably opened at launch on macOS 14.
@MainActor
final class OnboardingController {
    private let permissions: PermissionManager
    private var window: NSWindow?

    init(permissions: PermissionManager) {
        self.permissions = permissions
    }

    func show() {
        if window == nil {
            let view = OnboardingView(permissions: permissions) { [weak self] in self?.window?.close() }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "FocusFix Setup"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        // An accessory app has to activate itself for its window to come to the front.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct OnboardingView: View {
    let permissions: PermissionManager
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Turn on Accessibility access")
                .font(.title2.weight(.semibold))

            Text("When you click a notification for an app that's already in front, macOS can leave your typing stuck in Notification Center. FocusFix notices those clicks and hands keyboard focus back to your app.")
                .fixedSize(horizontal: false, vertical: true)

            Text("To do that, macOS requires Accessibility access. FocusFix only watches mouse clicks. It never reads what you type.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            statusRow

            if permissions.isTrusted {
                HStack {
                    Spacer()
                    Button("Done", action: onDone)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("1. Click Open System Settings.")
                    Text("2. Turn on FocusFix in the list. If it's missing, add it with the + button.")
                    Text("3. Come back here. This window updates on its own.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)

                HStack {
                    Spacer()
                    Button("Open System Settings") { permissions.requestAccess() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            Image(systemName: permissions.isTrusted ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(permissions.isTrusted ? .green : .secondary)
            Text(permissions.isTrusted ? "Accessibility access is on" : "Waiting for Accessibility access…")
                .fontWeight(.medium)
        }
    }
}
