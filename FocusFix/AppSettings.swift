import AppKit
import Observation
import ServiceManagement

/// User preferences, persisted in UserDefaults. Launch at login is read from
/// `SMAppService` instead, since the system (and the user, in System Settings) owns that state.
@MainActor
@Observable
final class AppSettings {
    static let defaultRestoreDelayMs = 50.0
    static let defaultWatchDelayMs = 400.0

    /// How long after mouse up FocusFix acts in the bug case.
    var restoreDelayMs: Double {
        didSet { defaults.set(restoreDelayMs, forKey: Keys.restoreDelay) }
    }
    /// When a notification opens a different app, how long macOS gets to switch on its own.
    var watchDelayMs: Double {
        didSet { defaults.set(watchDelayMs, forKey: Keys.watchDelay) }
    }
    /// Bundle IDs FocusFix never restores focus to.
    var excludedBundleIDs: [String] {
        didSet { defaults.set(excludedBundleIDs, forKey: Keys.excluded) }
    }
    private(set) var launchAtLoginStatus: SMAppService.Status = SMAppService.mainApp.status

    @ObservationIgnored private let defaults = UserDefaults.standard

    private enum Keys {
        static let restoreDelay = "restoreDelayMs"
        static let watchDelay = "watchDelayMs"
        static let excluded = "excludedBundleIDs"
    }

    init() {
        restoreDelayMs = defaults.object(forKey: Keys.restoreDelay) as? Double ?? Self.defaultRestoreDelayMs
        watchDelayMs = defaults.object(forKey: Keys.watchDelay) as? Double ?? Self.defaultWatchDelayMs
        excludedBundleIDs = defaults.stringArray(forKey: Keys.excluded) ?? []
    }

    // MARK: Timing

    var timingIsDefault: Bool {
        restoreDelayMs == Self.defaultRestoreDelayMs && watchDelayMs == Self.defaultWatchDelayMs
    }

    func resetTiming() {
        restoreDelayMs = Self.defaultRestoreDelayMs
        watchDelayMs = Self.defaultWatchDelayMs
    }

    // MARK: Exclusions

    func isExcluded(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        return excludedBundleIDs.contains(id)
    }

    func addExcludedApp(at url: URL) {
        guard let id = Bundle(url: url)?.bundleIdentifier, !excludedBundleIDs.contains(id) else { return }
        excludedBundleIDs.append(id)
    }

    func removeExcluded(_ bundleID: String) {
        excludedBundleIDs.removeAll { $0 == bundleID }
    }

    // MARK: Launch at login

    var launchAtLogin: Bool { launchAtLoginStatus == .enabled }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        defer { refreshLaunchAtLogin() }
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    /// The user can change this in System Settings → General → Login Items, so re-read it.
    func refreshLaunchAtLogin() {
        launchAtLoginStatus = SMAppService.mainApp.status
    }
}
