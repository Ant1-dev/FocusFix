import AppKit
import ApplicationServices

/// A left click that landed on Notification Center, captured at mouse down
/// (the banner may be gone by mouse up).
struct NotificationClick {
    enum Target: CustomStringConvertible {
        /// The notification itself (opens its app).
        case body
        /// A collapsed group of notifications.
        case stack
        /// A control: Close, Options, Show Less, Clear All…
        case button(identifier: String?, label: String?)
        /// Empty space in the notification list.
        case listArea

        var description: String {
            switch self {
            case .body: return "body"
            case .stack: return "stack"
            case .button(let id, let label): return "button(\(label ?? id ?? "?"))"
            case .listArea: return "list area"
            }
        }

        var isCloseButton: Bool {
            if case .button(let id, let label) = self { return id == "xmark" || label == "Close" }
            return false
        }
    }

    let target: Target
    /// App named in the notification's label ("Firefox, …" → "Firefox").
    let appName: String?
    /// Owner of the topmost normal window at mouse down: the app the user was in.
    let frontmost: NSRunningApplication?
}

/// What FocusFix should do once the click completes.
enum FocusDecision: CustomStringConvertible {
    /// The bug case: Notification Center will keep keyboard focus. Hand it back right away.
    case restoreNow(NSRunningApplication)
    /// macOS should switch to another app on its own. Only step in if it doesn't.
    case watch(String)
    /// Leave it alone (the user is still working inside Notification Center, etc.).
    case ignore(String)

    var description: String {
        switch self {
        case .restoreNow(let app): return "restore \(app.localizedName ?? "?") now"
        case .watch(let why): return "watch (\(why))"
        case .ignore(let why): return "ignore (\(why))"
        }
    }
}

@MainActor
enum NotificationClickDetector {
    static let notificationCenterBundleID = "com.apple.notificationcenterui"

    private static let systemWide: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, 0.25)
        return element
    }()

    /// Returns nil unless the point is on a Notification Center element.
    static func detect(at point: CGPoint) -> NotificationClick? {
        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hitRef) == .success,
              let hit = hitRef
        else { return nil }

        var pid: pid_t = 0
        guard AXUIElementGetPid(hit, &pid) == .success,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == notificationCenterBundleID
        else { return nil }

        // Walk up to the notification (or stack) that contains the hit element.
        var alertLabel: String?
        var container: NotificationClick.Target = .listArea
        var current: AXUIElement? = hit
        for _ in 0..<8 {
            guard let element = current else { break }
            let subrole = element.string(kAXSubroleAttribute)
            if subrole == "AXNotificationCenterAlert" || subrole == "AXNotificationCenterAlertStack" {
                alertLabel = element.string(kAXDescriptionAttribute) ?? element.string(kAXTitleAttribute)
                container = subrole == "AXNotificationCenterAlert" ? .body : .stack
                break
            }
            current = element.element(kAXParentAttribute)
        }

        let target: NotificationClick.Target
        if hit.string(kAXRoleAttribute) == kAXButtonRole {
            target = .button(identifier: hit.string("AXIdentifier"),
                             label: hit.string(kAXDescriptionAttribute) ?? hit.string(kAXTitleAttribute))
        } else {
            target = container
        }

        return NotificationClick(target: target,
                                 appName: alertLabel.flatMap(appName(fromLabel:)),
                                 frontmost: topWindowOwner())
    }

    static func decide(_ click: NotificationClick) -> FocusDecision {
        guard let frontmost = click.frontmost else { return .ignore("no app window on screen") }

        switch click.target {
        case .button:
            // Close leaves Notification Center holding focus (seen in Phase 0).
            // Other controls (Options, Show Less…) mean the user is still working in it.
            return click.target.isCloseButton ? .restoreNow(frontmost) : .ignore("Notification Center control")
        case .listArea:
            return .restoreNow(frontmost)
        case .body, .stack:
            if let name = click.appName, name == frontmost.localizedName {
                return .restoreNow(frontmost) // already in front: macOS won't switch, focus gets stuck
            }
            return .watch("opening \(click.appName ?? "unknown app")")
        }
    }

    /// "Firefox, ⁨Someone⁩ (⁨#channel⁩…" → "Firefox"
    private static func appName(fromLabel label: String) -> String? {
        let isolates = CharacterSet(charactersIn: "\u{2066}\u{2067}\u{2068}\u{2069}")
        guard let first = label.components(separatedBy: ", ").first else { return nil }
        let name = first.trimmingCharacters(in: isolates.union(.whitespaces))
        return name.isEmpty ? nil : name
    }

    /// Owner of the topmost normal (layer 0) on-screen window. Notification Center's
    /// own windows sit on a higher layer, so they're skipped.
    static func topWindowOwner() -> NSRunningApplication? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width > 100, rect.height > 100
            else { continue }
            return NSRunningApplication(processIdentifier: pid)
        }
        return nil
    }
}

extension AXUIElement {
    func string(_ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    func element(_ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }
}
