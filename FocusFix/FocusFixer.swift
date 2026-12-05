import AppKit
import ApplicationServices
import os

/// Hands keyboard focus back from Notification Center to the app the user is in.
///
/// Why a "bounce": in the bug state the target app already counts as active, so asking
/// macOS to activate it again does nothing, while Notification Center's invisible panel
/// keeps key focus. FocusFix (which has no windows) activates itself for ~20ms, which makes
/// Notification Center let go, then activates the target. That second activation is real,
/// so it takes focus back. No synthetic clicks, nothing visible. (Proven in the Phase 0 probe.)
@MainActor
final class FocusFixer {
    /// User-tunable delays and exclusions.
    private let settings: AppSettings
    /// Wait after mouse up before acting, so Notification Center has handled the click.
    private var restoreDelay: TimeInterval { settings.restoreDelayMs / 1000 }
    /// For clicks that open another app: how long to let macOS switch on its own.
    private var watchDelay: TimeInterval { settings.watchDelayMs / 1000 }
    /// Time between activating FocusFix and re-activating the target.
    var bounceGap: TimeInterval = 0.02
    /// How long after a bounce to check whether it stuck.
    var verifyDelay: TimeInterval = 0.08
    var maxAttempts = 3

    /// Reports a one-line outcome for the menu.
    var onOutcome: ((String) -> Void)?

    private let logger = Logger(subsystem: "com.focusfix.FocusFix", category: "fix")
    /// Bumped on every new notification click so older, still-pending work stands down.
    private var generation = 0
    private var mouseUpAt = Date()

    init(settings: AppSettings) {
        self.settings = settings
    }

    func handle(_ decision: FocusDecision) {
        generation += 1
        let gen = generation
        mouseUpAt = Date()

        switch decision {
        case .restoreNow(let app):
            after(restoreDelay) { [weak self] in self?.restore(app, attempt: 1, gen: gen) }

        case .watch:
            after(watchDelay) { [weak self] in
                guard let self, gen == self.generation else { return }
                guard Self.notificationCenterHasFocus() else {
                    self.report("macOS switched apps on its own, nothing to do", level: .info)
                    return
                }
                guard let app = NotificationClickDetector.topWindowOwner() else { return }
                self.logger.notice("watch: Notification Center still has focus after \(self.ms())ms, restoring \(app.localizedName ?? "?", privacy: .public)")
                self.restore(app, attempt: 1, gen: gen)
            }

        case .ignore:
            break
        }
    }

    private func restore(_ app: NSRunningApplication, attempt: Int, gen: Int) {
        guard gen == generation else { return } // a newer click took over
        if attempt == 1, settings.isExcluded(app) {
            report("skipped: \(app.localizedName ?? "?") is excluded", level: .info)
            return
        }
        if attempt == 1, Self.focusedPid() == app.processIdentifier {
            report("focus was already on \(app.localizedName ?? "?")", level: .info)
            return
        }

        // 1. Activate FocusFix (windowless, so nothing appears). Notification Center lets go.
        _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()),
                                         kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSApp.activate(ignoringOtherApps: true)

        after(bounceGap) { [weak self] in
            guard let self, gen == self.generation else { return }
            // 2. Activate the target. It isn't active any more, so this is a real activation.
            _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                             kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            app.activate()

            // 3. Verify, and retry if Notification Center grabbed focus back.
            self.after(self.verifyDelay) { [weak self] in
                guard let self, gen == self.generation else { return }
                let name = app.localizedName ?? "?"
                if Self.focusedPid() == app.processIdentifier {
                    self.report("focus restored to \(name) in \(self.ms())ms (attempt \(attempt))", level: .default)
                } else if attempt < self.maxAttempts {
                    self.logger.notice("attempt \(attempt) didn't stick, retrying")
                    self.restore(app, attempt: attempt + 1, gen: gen)
                } else {
                    self.report("couldn't restore focus to \(name) after \(attempt) attempts", level: .error)
                }
            }
        }
    }

    // MARK: - Helpers

    private func report(_ message: String, level: OSLogType) {
        logger.log(level: level, "\(message, privacy: .public)")
        onOutcome?(message)
    }

    private func ms() -> Int { Int(Date().timeIntervalSince(mouseUpAt) * 1000) }

    private func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(work) }
    }

    private static let systemWide = AXUIElementCreateSystemWide()

    /// The app macOS routes keystrokes to, which can differ from the app whose window is on top.
    static func focusedPid() -> pid_t? {
        guard let app = systemWide.element(kAXFocusedApplicationAttribute) else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(app, &pid) == .success ? pid : nil
    }

    static func notificationCenterHasFocus() -> Bool {
        guard let pid = focusedPid() else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            == NotificationClickDetector.notificationCenterBundleID
    }
}
