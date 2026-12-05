import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// AppKit-hosted for the same reason as onboarding: a menu-bar-only app has to
/// activate itself, or the window opens behind whatever app is in front.
@MainActor
final class SettingsWindowController {
    private let settings: AppSettings
    private let controller: FocusFixController
    private var window: NSWindow?

    init(settings: AppSettings, controller: FocusFixController) {
        self.settings = settings
        self.controller = controller
    }

    func show() {
        if window == nil {
            let view = SettingsView(settings: settings, controller: controller)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "FocusFix Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("FocusFixSettings")
            self.window = window
        }
        settings.refreshLaunchAtLogin()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @Bindable var settings: AppSettings
    @Bindable var controller: FocusFixController
    @State private var launchError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Fix keyboard focus after notification clicks", isOn: $controller.isEnabled)
                Toggle("Launch at login", isOn: launchAtLoginBinding)
                if settings.launchAtLoginStatus == .requiresApproval {
                    Text("Approve FocusFix in System Settings → General → Login Items.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let launchError {
                    Text("Couldn't change launch at login: \(launchError)")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                if settings.excludedBundleIDs.isEmpty {
                    Text("No excluded apps")
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.excludedBundleIDs, id: \.self) { bundleID in
                    ExcludedAppRow(bundleID: bundleID) { settings.removeExcluded(bundleID) }
                }
                Button("Add App…", action: chooseApps)
            } header: {
                Text("Excluded apps")
            } footer: {
                Text("FocusFix won't move keyboard focus to these apps.")
            }

            Section {
                delaySlider("Restore delay", value: $settings.restoreDelayMs, range: 0...200, step: 10)
                delaySlider("Wait for app switch", value: $settings.watchDelayMs, range: 200...1000, step: 50)
                Button("Reset to Defaults", action: settings.resetTiming)
                    .disabled(settings.timingIsDefault)
            } header: {
                Text("Timing")
            } footer: {
                Text("**Restore delay:** how soon after you release the mouse FocusFix steps in. Raise it if focus sometimes doesn't come back.\n**Wait for app switch:** when a notification opens a different app, how long macOS gets to handle it first.")
            }

            Section {
                LabeledContent("Version", value: Self.version)
                Link("FocusFix on GitHub", destination: URL(string: "https://github.com/Ant1-dev/FocusFix")!)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 600)
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding {
            settings.launchAtLogin
        } set: { enabled in
            do {
                try settings.setLaunchAtLogin(enabled)
                launchError = nil
            } catch {
                launchError = error.localizedDescription
            }
        }
    }

    private func delaySlider(_ title: String, value: Binding<Double>,
                             range: ClosedRange<Double>, step: Double) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: step)
                Text("\(Int(value.wrappedValue)) ms")
                    .monospacedDigit()
                    .frame(width: 64, alignment: .trailing)
            }
        }
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.title = "Exclude Apps"
        panel.prompt = "Exclude"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(settings.addExcludedApp(at:))
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

/// Icon and name for an excluded app, resolved from its bundle ID.
private struct ExcludedAppRow: View {
    let bundleID: String
    let onRemove: () -> Void

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        HStack(spacing: 8) {
            if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 20, height: 20)
            }
            Text(url.map { FileManager.default.displayName(atPath: $0.path) } ?? bundleID)
            Spacer()
            Button(action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove from excluded apps")
            .accessibilityLabel("Remove \(bundleID)")
        }
    }
}
