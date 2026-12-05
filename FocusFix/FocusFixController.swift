import AppKit
import Observation
import os

/// Ties it together: runs the event monitor while enabled and trusted, turns
/// notification clicks into decisions, and hands them to `FocusFixer`.
@MainActor
@Observable
final class FocusFixController {
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            updateMonitoring()
        }
    }
    private(set) var isMonitoring = false
    /// Short summary of the most recent notification click, shown in the menu.
    private(set) var lastClickSummary: String?
    /// What the fixer did about it.
    private(set) var lastOutcome: String?

    @ObservationIgnored private let permissions: PermissionManager
    @ObservationIgnored private var monitor: EventMonitor!
    @ObservationIgnored private let fixer: FocusFixer
    @ObservationIgnored private var pending: (click: NotificationClick, decision: FocusDecision, downAt: Date)?

    private static let enabledKey = "enabled"
    @ObservationIgnored private let logger = Logger(subsystem: "com.focusfix.FocusFix", category: "detection")

    init(permissions: PermissionManager, settings: AppSettings) {
        self.permissions = permissions
        self.fixer = FocusFixer(settings: settings)
        self.isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        self.monitor = EventMonitor { [weak self] event in self?.handle(event) }
        fixer.onOutcome = { [weak self] outcome in self?.lastOutcome = outcome }
    }

    /// Call on launch and whenever the Accessibility permission changes.
    func updateMonitoring() {
        let shouldRun = isEnabled && permissions.isTrusted
        if shouldRun, !monitor.isRunning {
            isMonitoring = monitor.start()
            logger.notice("monitor start → \(self.isMonitoring ? "running" : "FAILED", privacy: .public)")
        } else if !shouldRun, monitor.isRunning {
            monitor.stop()
            isMonitoring = false
            logger.notice("monitor stopped (enabled=\(self.isEnabled), trusted=\(self.permissions.isTrusted))")
        }
    }

    private func handle(_ event: EventMonitor.Event) {
        switch event {
        case .down(let point):
            // Inspect now: the banner may already be gone by mouse up.
            if let click = NotificationClickDetector.detect(at: point) {
                pending = (click, NotificationClickDetector.decide(click), Date())
            } else {
                pending = nil
            }
        case .up:
            // Notification Center acts on mouse up, so that's when the click is complete.
            guard let pending else { return }
            self.pending = nil
            clickCompleted(pending.click, decision: pending.decision, downAt: pending.downAt)
        }
    }

    private func clickCompleted(_ click: NotificationClick, decision: FocusDecision, downAt: Date) {
        let heldMs = Int(Date().timeIntervalSince(downAt) * 1000)
        let frontmost = click.frontmost?.localizedName ?? "none"
        // Only the app name is logged, never the notification's text.
        logger.notice("""
            notification click: target=\(click.target.description, privacy: .public) \
            app=\(click.appName ?? "?", privacy: .public) \
            frontmost=\(frontmost, privacy: .public) \
            decision=\(decision.description, privacy: .public) held=\(heldMs)ms
            """)

        let time = Date().formatted(date: .omitted, time: .standard)
        lastClickSummary = "\(time): \(click.appName ?? "?") \(click.target) → \(decision)"

        lastOutcome = nil
        fixer.handle(decision)
    }
}
