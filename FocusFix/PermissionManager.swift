import AppKit
import ApplicationServices
import Observation

/// Tracks whether FocusFix is trusted for Accessibility.
///
/// Accessibility is the only permission FocusFix needs: it covers reading the element
/// under the cursor and activating apps. The event tap only listens to mouse clicks,
/// which doesn't require Input Monitoring (that's for keyboard events, which FocusFix never reads).
@MainActor
@Observable
final class PermissionManager {
    private(set) var isTrusted = AXIsProcessTrusted()

    /// Called whenever `isTrusted` flips.
    @ObservationIgnored var onTrustChange: ((Bool) -> Void)?

    @ObservationIgnored private var timer: Timer?

    /// macOS has no notification for this, so poll once a second. AXIsProcessTrusted is cheap.
    func startMonitoring() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        let trusted = AXIsProcessTrusted()
        guard trusted != isTrusted else { return }
        isTrusted = trusted
        onTrustChange?(trusted)
    }

    /// Adds FocusFix to the Accessibility list (so the user only has to flip the switch)
    /// and opens that pane of System Settings.
    func requestAccess() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        // prompt: true is what reliably adds the app to the list. macOS shows its own
        // dialog only the first time; opening Settings below covers every later attempt.
        _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
