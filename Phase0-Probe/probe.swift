// FocusFix — Phase 0 probe
//
// Answers three questions before we build the real app:
//   1. Are notification clicks owned by com.apple.notificationcenterui on this macOS?
//   2. In the broken state, what does Accessibility think is focused?
//   3. Does the AX-only fix restore typing, or do we need the synthetic click?
//
// Modes:
//   ./probe              log only (never touches anything)
//   ./probe --ax-only    after a notification click: AXFrontmost + AXMain + AXRaise, no click
//   ./probe --fix        AX attempt, then one synthetic click at a spot in the front window
//   ./probe --try <name> no-click experiments (see `tryStrategies`); `--try ladder` runs them
//                        in order and stops at the first one that moves focus to the target app
//
// Options:
//   --delay <seconds>    wait after the notification click's mouse UP (default 0.05)
//   --gap <seconds>      self-bounce: time between activating the probe and the target (default 0.02)
//   --spot bottom|center|top   where the synthetic click lands (default bottom = 40pt above bottom edge)

import Cocoa
import ApplicationServices

// MARK: - Config

struct Config {
    var fix = false
    var axOnly = false
    var delay: Double = 0.05
    var gap: Double = 0.02
    var spot = "bottom"
    var tryList: [String]? = nil
}

/// Least invasive first.
let tryStrategies = ["win-focus", "nc-unfocus", "nc-unfront", "self-bounce", "finder-bounce"]

let usage = """
usage: probe [--ax-only | --fix | --try <strategy|ladder>] [--delay 0.05] [--gap 0.02] [--spot bottom|center|top]
  (no flags)  log clicks only
  --ax-only   after a notification click, try the Accessibility fix only
  --fix       Accessibility fix, then one synthetic click in the front window
  --try       no-click experiment: win-focus, nc-unfocus, nc-unfront, self-bounce,
              finder-bounce, or `ladder` (all in order, stop at the first that works)
"""

var config = Config()
var argIterator = CommandLine.arguments.dropFirst().makeIterator()
while let arg = argIterator.next() {
    switch arg {
    case "--fix": config.fix = true
    case "--ax-only": config.fix = true; config.axOnly = true
    case "--delay":
        guard let v = argIterator.next(), let d = Double(v) else { print(usage); exit(1) }
        config.delay = d
    case "--gap":
        guard let v = argIterator.next(), let d = Double(v) else { print(usage); exit(1) }
        config.gap = d
    case "--try":
        guard let v = argIterator.next(), v == "ladder" || tryStrategies.contains(v) else { print(usage); exit(1) }
        config.tryList = v == "ladder" ? tryStrategies : [v]
    case "--spot":
        guard let v = argIterator.next(), ["bottom", "center", "top"].contains(v) else { print(usage); exit(1) }
        config.spot = v
    case "-h", "--help": print(usage); exit(0)
    default: print("unknown argument: \(arg)\n\(usage)"); exit(1)
    }
}

let notificationCenterBundleID = "com.apple.notificationcenterui"
/// Stamped on every event we post so our own click never re-triggers the detector.
let syntheticTag: Int64 = 0x464F_4358 // "FOCX"

let systemWide = AXUIElementCreateSystemWide()
var eventTap: CFMachPort?

// MARK: - Logging

let timeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

func log(_ message: String) {
    print("\(timeFormatter.string(from: Date()))  \(message)")
}

// MARK: - Accessibility helpers

func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
}

func stringAttr(_ el: AXUIElement, _ name: String) -> String? {
    attr(el, name) as? String
}

func elementAttr(_ el: AXUIElement, _ name: String) -> AXUIElement? {
    guard let v = attr(el, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

func pid(of el: AXUIElement) -> pid_t? {
    var p: pid_t = 0
    return AXUIElementGetPid(el, &p) == .success ? p : nil
}

func bundleID(_ pid: pid_t) -> String {
    NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?(pid \(pid))"
}

func truncate(_ s: String, _ n: Int = 30) -> String {
    let flat = s.replacingOccurrences(of: "\n", with: " ")
    return flat.count > n ? String(flat.prefix(n)) + "…" : flat
}

/// e.g. AXButton/AXCloseButton#id"Close"
func describe(_ el: AXUIElement) -> String {
    var s = stringAttr(el, kAXRoleAttribute) ?? "?"
    if let sub = stringAttr(el, kAXSubroleAttribute) { s += "/\(sub)" }
    if let ident = stringAttr(el, "AXIdentifier"), !ident.isEmpty { s += "#\(ident)" }
    if let label = stringAttr(el, kAXTitleAttribute) ?? stringAttr(el, kAXDescriptionAttribute), !label.isEmpty {
        s += "\"\(truncate(label))\""
    }
    return s
}

/// Hit element and up to 6 parents, innermost first.
func ancestry(_ el: AXUIElement, depth: Int = 6) -> String {
    var chain = [describe(el)]
    var current = el
    for _ in 0..<depth {
        guard let parent = elementAttr(current, kAXParentAttribute) else { break }
        chain.append(describe(parent))
        current = parent
    }
    return chain.joined(separator: " ← ")
}

func boolAttr(_ el: AXUIElement?, _ name: String) -> String {
    guard let el, let v = attr(el, name) as? Bool else { return "?" }
    return v ? "yes" : "no"
}

// MARK: - Window server view (independent of Accessibility)

/// Owner of the topmost normal (layer 0) on-screen window. Reliable in a CLI,
/// unlike NSWorkspace.frontmostApplication, which needs AppKit notifications to stay fresh.
func topWindowOwner() -> (pid: pid_t, bounds: CGRect)? {
    let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return nil }
    for w in list {
        guard (w[kCGWindowLayer as String] as? Int) == 0,
              let pid = w[kCGWindowOwnerPID as String] as? pid_t,
              let boundsDict = w[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              rect.width > 100, rect.height > 100
        else { continue }
        return (pid, rect)
    }
    return nil
}

// MARK: - Focus report

func focusReport(_ label: String) {
    let top = topWindowOwner()
    let topDesc = top.map { "\(bundleID($0.pid)) pid \($0.pid)" } ?? "none"

    guard let app = elementAttr(systemWide, kAXFocusedApplicationAttribute) else {
        log("[\(label)] AX focused app: NONE | top window owner: \(topDesc)")
        return
    }
    let appPid = pid(of: app) ?? -1
    let mismatch = top.map { $0.pid != appPid } ?? false
    let window = elementAttr(app, kAXFocusedWindowAttribute)
    let focused = elementAttr(app, kAXFocusedUIElementAttribute)

    log("[\(label)] AX focused app: \(bundleID(appPid)) pid \(appPid) | top window owner: \(topDesc)\(mismatch ? "   ⚠️ MISMATCH" : "")")
    log("    AXFrontmost=\(boolAttr(app, kAXFrontmostAttribute))  focused window: \(window.map(describe) ?? "none")  main=\(boolAttr(window, kAXMainAttribute)) focused=\(boolAttr(window, kAXFocusedAttribute))")
    log("    focused element: \(focused.map(describe) ?? "none")")

    // What does the app that owns the top window think about itself?
    if let top, top.pid != appPid {
        let topApp = AXUIElementCreateApplication(top.pid)
        let topWin = elementAttr(topApp, kAXFocusedWindowAttribute)
        log("    top app self-view: AXFrontmost=\(boolAttr(topApp, kAXFrontmostAttribute))  focused window main=\(boolAttr(topWin, kAXMainAttribute)) focused=\(boolAttr(topWin, kAXFocusedAttribute))  focused element: \(elementAttr(topApp, kAXFocusedUIElementAttribute).map(describe) ?? "none")")
    }
}

// MARK: - Fix

func clickPoint(in r: CGRect) -> CGPoint {
    switch config.spot {
    case "center": return CGPoint(x: r.midX, y: r.midY)
    case "top": return CGPoint(x: r.midX, y: r.minY + 12)
    default: return CGPoint(x: r.midX, y: r.maxY - 40)
    }
}

func postClick(in bounds: CGRect) {
    let target = clickPoint(in: bounds)
    let original = CGEvent(source: nil)?.location ?? target
    let source = CGEventSource(stateID: .hidSystemState)
    source?.userData = syntheticTag

    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type,
                              mouseCursorPosition: target, mouseButton: .left) else { continue }
        e.setIntegerValueField(.eventSourceUserData, value: syntheticTag)
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        e.post(tap: .cghidEventTap)
    }
    // Give the window server a moment to deliver the click before moving the cursor back.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
        CGWarpMouseCursorPosition(original)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
    log("fix(b) click posted at (\(Int(target.x)), \(Int(target.y))), cursor returned to (\(Int(original.x)), \(Int(original.y)))")
}

func fixFocus() {
    guard let top = topWindowOwner() else { log("fix: no top window found"); return }
    let appEl = AXUIElementCreateApplication(top.pid)
    log("fix: target \(bundleID(top.pid)) pid \(top.pid), window \(top.bounds)")

    // (a) Clean attempt via Accessibility.
    let rFront = AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    var rMain = AXError.noValue
    var rRaise = AXError.noValue
    if let win = elementAttr(appEl, kAXFocusedWindowAttribute) ?? elementAttr(appEl, kAXMainWindowAttribute) {
        rMain = AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
        rRaise = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
    }
    log("fix(a) AX results (0 = success): frontmost=\(rFront.rawValue) main=\(rMain.rawValue) raise=\(rRaise.rawValue)")

    if config.axOnly {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            focusReport("after AX fix")
            log("--ax-only: no click posted. TYPE NOW and note whether text appears.")
        }
        return
    }

    // (b) Fallback: one real click in the front window.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
        postClick(in: top.bounds)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            focusReport("after click")
            log("TYPE NOW and note whether text appears.")
        }
    }
}

// MARK: - No-click experiments

func systemFocusedPid() -> pid_t? {
    elementAttr(systemWide, kAXFocusedApplicationAttribute).flatMap { pid(of: $0) }
}

func appElement(bundleID: String) -> AXUIElement? {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        .map { AXUIElementCreateApplication($0.processIdentifier) }
}

func setBool(_ el: AXUIElement, _ name: String, _ value: Bool) -> Int32 {
    AXUIElementSetAttributeValue(el, name as CFString, value ? kCFBooleanTrue : kCFBooleanFalse).rawValue
}

/// Applies one strategy, then calls `done` once it has had its chance to act.
func apply(_ name: String, target: pid_t, done: @escaping () -> Void) {
    let targetApp = AXUIElementCreateApplication(target)
    let targetWindow = elementAttr(targetApp, kAXFocusedWindowAttribute) ?? elementAttr(targetApp, kAXMainWindowAttribute)

    switch name {
    case "win-focus":
        guard let win = targetWindow else { log("try win-focus: target has no window"); return done() }
        log("try win-focus: target window AXFocused=true → \(setBool(win, kAXFocusedAttribute, true))")
        done()

    case "nc-unfocus":
        guard let nc = appElement(bundleID: notificationCenterBundleID),
              let ncWin = elementAttr(nc, kAXFocusedWindowAttribute) else { log("try nc-unfocus: no NC window"); return done() }
        log("try nc-unfocus: NC window AXFocused=false → \(setBool(ncWin, kAXFocusedAttribute, false))")
        done()

    case "nc-unfront":
        guard let nc = appElement(bundleID: notificationCenterBundleID) else { log("try nc-unfront: NC not found"); return done() }
        log("try nc-unfront: NC AXFrontmost=false → \(setBool(nc, kAXFrontmostAttribute, false))")
        done()

    case "self-bounce":
        // Activate this windowless process (nothing visible), then hand activation back to the target.
        let rSelf = setBool(AXUIElementCreateApplication(getpid()), kAXFrontmostAttribute, true)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + config.gap) {
            let rBack = setBool(targetApp, kAXFrontmostAttribute, true)
            let activated = NSRunningApplication(processIdentifier: target)?.activate() ?? false
            log("try self-bounce: probe frontmost → \(rSelf), target frontmost → \(rBack), activate → \(activated)  [applied \(msSinceMouseUp())ms after mouse up]")
            done()
        }

    case "finder-bounce":
        // Same idea, but bounce through Finder (may flash Finder windows).
        guard let finder = appElement(bundleID: "com.apple.finder") else { log("try finder-bounce: Finder not running"); return done() }
        let rFinder = setBool(finder, kAXFrontmostAttribute, true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            log("try finder-bounce: Finder AXFrontmost=true → \(rFinder), focused app now \(systemFocusedPid().map(bundleID) ?? "none")")
            log("try finder-bounce: target AXFrontmost=true → \(setBool(targetApp, kAXFrontmostAttribute, true))")
            done()
        }

    default:
        log("try: unknown strategy \(name)")
        done()
    }
}

/// Runs strategies in order. Stops at the first one after which the system-wide
/// focused app is the target. Note: earlier steps aren't undone, so a ladder win
/// must be re-checked with that strategy alone.
/// A single strategy is retried up to 3 times if NC takes focus back.
func runTry(_ list: [String], index: Int = 0, attempt: Int = 1, target: pid_t) {
    guard index < list.count else { log("try: ❌ no strategy moved focus. Typing is probably still broken."); return }
    let name = list[index]
    apply(name, target: target) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if systemFocusedPid() == target {
                log("try: ✅ \(name) moved focus to \(bundleID(target)) (verified \(msSinceMouseUp())ms after mouse up, attempt \(attempt)). TYPE NOW.")
                focusReport("after \(name)")
                print("")
            } else if list.count == 1 && attempt < 3 {
                log("try: ↻ \(name) attempt \(attempt) didn't stick, retrying")
                runTry(list, index: index, attempt: attempt + 1, target: target)
            } else {
                focusReport("after \(name)")
                log("try: ❌ \(name) did not move focus")
                runTry(list, index: index + 1, target: target)
            }
        }
    }
}

// MARK: - Click handling

func handleClick(at pt: CGPoint) {
    var hit: AXUIElement?
    let err = AXUIElementCopyElementAtPosition(systemWide, Float(pt.x), Float(pt.y), &hit)
    guard err == .success, let hit else {
        log("click at (\(Int(pt.x)), \(Int(pt.y))) → no AX element (AXError \(err.rawValue))")
        return
    }
    let p = pid(of: hit) ?? -1
    let bid = bundleID(p)
    let isNotification = bid == notificationCenterBundleID

    log("\(isNotification ? "🔔 NOTIFICATION CLICK" : "click") at (\(Int(pt.x)), \(Int(pt.y))) → \(bid)")
    guard isNotification else { return }

    log("    hit: \(ancestry(hit))")
    notificationClickPending = true // the fix runs on the matching mouse up
}

var notificationClickPending = false
var mouseUpTime = CFAbsoluteTimeGetCurrent()
var pendingFix: DispatchWorkItem?

func msSinceMouseUp() -> Int { Int((CFAbsoluteTimeGetCurrent() - mouseUpTime) * 1000) }

/// Debounced: a newer notification click cancels a fix that hasn't started yet.
func scheduleFix() {
    pendingFix?.cancel()
    let work = DispatchWorkItem {
        if let list = config.tryList {
            if let top = topWindowOwner() { runTry(list, target: top.pid) } else { log("try: no top window") }
        } else {
            focusReport("\(Int(config.delay * 1000))ms after mouse up")
            if config.fix { fixFocus() }
            print("")
        }
    }
    pendingFix = work
    DispatchQueue.main.asyncAfter(deadline: .now() + config.delay, execute: work)
}

let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
        log("(event tap was disabled by the system; re-enabled)")
        return Unmanaged.passUnretained(event)
    }
    guard type == .leftMouseDown || type == .leftMouseUp else { return Unmanaged.passUnretained(event) }

    if event.getIntegerValueField(.eventSourceUserData) == syntheticTag {
        if type == .leftMouseDown { log("(our synthetic click seen by the tap and ignored)") }
        return Unmanaged.passUnretained(event)
    }
    if type == .leftMouseUp {
        if notificationClickPending {
            notificationClickPending = false
            mouseUpTime = CFAbsoluteTimeGetCurrent()
            scheduleFix()
        }
        return Unmanaged.passUnretained(event)
    }
    handleClick(at: event.location)
    return Unmanaged.passUnretained(event)
}

// MARK: - Main

setvbuf(stdout, nil, _IOLBF, 0)
AXUIElementSetMessagingTimeout(systemWide, 0.5)

let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
guard AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary) else {
    print("""
    Accessibility permission missing.
    Grant it to the terminal app you're running this from:
      System Settings → Privacy & Security → Accessibility → enable your terminal
    Then quit and reopen the terminal, and run the probe again.
    """)
    exit(1)
}

let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                  options: .listenOnly, eventsOfInterest: mask,
                                  callback: tapCallback, userInfo: nil) else {
    print("Could not create the event tap. Try also granting Input Monitoring to your terminal.")
    exit(1)
}
eventTap = tap
CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
CGEvent.tapEnable(tap: tap, enable: true)

let mode: String
if let list = config.tryList {
    mode = "TRY " + list.joined(separator: " → ")
} else {
    mode = config.axOnly ? "AX-ONLY" : (config.fix ? "FIX (AX + click, spot: \(config.spot))" : "LOG ONLY")
}
print("FocusFix probe running — mode: \(mode), delay: \(config.delay)s after mouse up, gap: \(config.gap)s. Ctrl-C to stop.\n")

// Run as a windowless accessory app (no Dock icon) so the process *can* be activated,
// which the self-bounce experiment needs. The event tap source stays on the main run loop.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.run()
