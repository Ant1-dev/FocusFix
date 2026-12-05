import CoreGraphics
import Foundation

/// Listen-only tap on left mouse down/up. It receives copies of events and can never
/// modify, delay, or swallow a click.
@MainActor
final class EventMonitor {
    enum Event {
        case down(CGPoint)
        case up(CGPoint)
    }

    /// Stamped into `eventSourceUserData` of every event FocusFix posts itself,
    /// so those events are ignored here and can't re-trigger detection.
    static let syntheticTag: Int64 = 0x464F_4358 // "FOCX"

    private let handler: (Event) -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    init(handler: @escaping (Event) -> Void) {
        self.handler = handler
    }

    var isRunning: Bool { tap != nil }

    /// Returns false if macOS refused the tap (normally: Accessibility not granted).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
                 | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .listenOnly,
                                          eventsOfInterest: mask,
                                          callback: eventMonitorCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }

        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        self.source = nil
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns taps off if a callback is slow; turn it straight back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .leftMouseDown, .leftMouseUp:
            guard event.getIntegerValueField(.eventSourceUserData) != Self.syntheticTag else { return }
            handler(type == .leftMouseDown ? .down(event.location) : .up(event.location))
        default:
            break
        }
    }
}

/// C callback. The run loop source is on the main run loop, so this runs on the main thread.
private func eventMonitorCallback(proxy: CGEventTapProxy,
                                  type: CGEventType,
                                  event: CGEvent,
                                  refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        let monitor = Unmanaged<EventMonitor>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated { monitor.handle(type: type, event: event) }
    }
    return Unmanaged.passUnretained(event)
}
