import SwiftUI

/// Menu bar only (LSUIElement = YES): no Dock icon, no main window.
@main
struct FocusFixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(permissions: appDelegate.permissions,
                        controller: appDelegate.controller,
                        onboarding: appDelegate.onboarding,
                        settingsWindow: appDelegate.settingsWindow)
        } label: {
            MenuBarIcon(permissions: appDelegate.permissions, controller: appDelegate.controller)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let permissions = PermissionManager()
    let settings = AppSettings()
    let controller: FocusFixController
    let onboarding: OnboardingController
    let settingsWindow: SettingsWindowController

    override init() {
        controller = FocusFixController(permissions: permissions, settings: settings)
        onboarding = OnboardingController(permissions: permissions)
        settingsWindow = SettingsWindowController(settings: settings, controller: controller)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        permissions.onTrustChange = { [weak self] _ in self?.controller.updateMonitoring() }
        permissions.startMonitoring()
        controller.updateMonitoring()
        if !permissions.isTrusted {
            onboarding.show()
        }
    }
}

/// Keyboard when active, a slashed keyboard when paused, a warning when access is missing.
struct MenuBarIcon: View {
    let permissions: PermissionManager
    let controller: FocusFixController

    var body: some View {
        if !permissions.isTrusted {
            Image(systemName: "exclamationmark.triangle")
        } else if controller.isEnabled {
            Image(systemName: "keyboard")
        } else {
            Image(systemName: "keyboard.badge.ellipsis")
        }
    }
}

struct MenuContent: View {
    let permissions: PermissionManager
    @Bindable var controller: FocusFixController
    let onboarding: OnboardingController
    let settingsWindow: SettingsWindowController

    var body: some View {
        if permissions.isTrusted {
            Text(controller.isMonitoring ? "Watching notification clicks" : "Paused")
        } else {
            Text("Accessibility access: missing")
            Button("Set Up Accessibility Access…") { onboarding.show() }
        }
        Toggle("Enabled", isOn: $controller.isEnabled)

        if let last = controller.lastClickSummary {
            Divider()
            Text("Last notification click")
            Text(last)
            if let outcome = controller.lastOutcome { Text(outcome) }
        }

        Divider()
        Button("Settings…") { settingsWindow.show() }
            .keyboardShortcut(",")
        Button("Quit FocusFix") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
