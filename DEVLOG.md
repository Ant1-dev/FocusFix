# FocusFix dev log

Notes on dead ends and breakthroughs, kept as material for the README and a write-up after shipping.

## The bug
Click a notification from App X. The app comes forward and typing works. Click a second notification from App X while it's already frontmost. The window looks focused, but keyboard input goes nowhere until you click inside the window with the mouse. Reproduced with several apps, including Discord in Firefox.

- Matching report: https://discussions.apple.com/thread/255995404
- Related "phantom focus" reports (Sonoma, Sequoia, Tahoe): https://discussions.apple.com/thread/256232766

## Ruled out
| Idea | Verdict |
|---|---|
| A config file or `defaults` key | Doesn't exist. The bug is compiled code in WindowServer / NotificationCenter. |
| Disabling SIP and patching system binaries | Rejected. Sealed system volume, wiped by every update, weakens security. |
| `focus()`/raise on the window (Hammerspoon `win:focus()`) | ~~Probably useless. macOS already thinks the window is focused.~~ **Wrong premise** (see 2026-12-05 results): macOS thinks *Notification Center* is focused, so re-activating the real app may be exactly the fix. Still needs a trigger. |
| Detecting notification clicks by screen region | Broken. Persistent alerts stack down the whole right side. |
| Watching for app activation | Broken. The app is already frontmost, so no activation event fires. |

## Log

### 2026-12-05 — Phase 0 probe
- Machine: macOS 27.2.1 (build 26B131), Apple Silicon.
- The Xcode license hasn't been accepted, so `swiftc` from Xcode refuses to run. The standalone Command Line Tools (Swift 6.4.2) work, so the probe builds with `DEVELOPER_DIR=/Library/Developer/CommandLineTools`.
- Wrote `Phase0-Probe/probe.swift`: a listen-only tap on left mouse down, an AX hit test that logs the owning bundle ID plus the clicked element's role chain, and a focus report comparing what AX calls focused with what the window server shows on top. It also has `--ax-only` and `--fix` modes.
- Design choice: our synthetic clicks carry a tag in `eventSourceUserData`, so the detector ignores them explicitly instead of relying on "it clicks the app window, not Notification Center".
- Design choice: the fix target is the owner of the topmost layer-0 window (`CGWindowListCopyWindowInfo`), not `NSWorkspace.frontmostApplication`, which goes stale in a process with no AppKit event loop.
- **Results, log-only run (Discord in Firefox, Persistent alerts, ~15 notification clicks, typing broken):**
  - Detection assumption confirmed: every notification click is owned by `com.apple.notificationcenterui`.
  - **Breakthrough (the root cause, observed):** after a notification click, Notification Center keeps keyboard focus. Even 0.35s later, Accessibility reports NC as the focused app (`AXFrontmost=yes`) and its invisible `AXWindow/AXSystemDialog "Notification Center"` as the focused window and element. Meanwhile the window server's top window belongs to Firefox. Keystrokes go to an NC window you can't see.
  - Working theory: normally the target app's *activation* takes focus back from NC. When the app is already frontmost, activating it again is a no-op, so nothing takes focus back. That matches "first click works, second click breaks".
  - Element structure for filtering: a notification body is `AXGroup/AXNotificationCenterAlert` (or text inside it). A collapsed group is `AXNotificationCenterAlertStack`. Controls are `AXButton`s (seen: "Confirm Show Less"). Everything sits under `AXGroup#AXNotificationListItems` → `AXWindow/AXSystemDialog "Notification Center"`.
  - Side note: a button click also left NC holding focus, so the extra click on X / Clear might not be harmless noise after all. It might also need fixing.
- **Results, `--ax-only` run (same setup, ~10 clicks):**
  - Dead end: all three Accessibility calls on Firefox *returned success* (`AXFrontmost`, `AXMain`, `AXRaise` → 0), yet afterwards NC was still the focused app with its invisible window focused. Success codes didn't mean the state changed.
  - Likely reason: Firefox already counts as the active app, so "make it frontmost" is the same no-op as the second notification's activation. NC's panel holds *key focus* without being the active app, and nothing in this sequence makes it give that up.
  - Probe update: the focus report now also logs the top app's own view of itself (its `AXFrontmost` and focused window/element) to test that theory.
- **Results, `--fix` run (same setup, 7+ clicks in the visible log):**
  - **Theory confirmed: two apps both claim the foreground.** In the broken state, Firefox's self-view is `AXFrontmost=yes` with its window `main=yes focused=yes`. At the same time the system-wide focused app is Notification Center, whose invisible panel is the focused window. Firefox thinks it's in charge, but the system routes keys to NC.
  - **The synthetic click resolves the state every time.** About 150ms after the click lands (640, 1311: bottom-center of the Firefox window, Discord's message box), the system-wide focused app is Firefox and the mismatch is gone. That happened on every logged click.
  - The `eventSourceUserData` tag works: the tap saw each synthetic click and ignored it, so there was no feedback loop.
  - Cursor return works (returns to within a few points of where it was).
  - **Typing confirmed working** after every synthetic click, with no mouse touch needed. No side effects reported. Phase 0 core question answered: the click fallback is a working fix.
- **Results, `--try ladder` run (no-click experiments, ~7 clicks):**
  - ❌ `win-focus` (target window `AXFocused=true`): returns success, changes nothing. The two times it showed ✅ were timing artifacts: rapid double clicks meant a previous `self-bounce` had already fixed focus.
  - ❌ `nc-unfocus` (NC window `AXFocused=false`): returns success, changes nothing.
  - ❌ `nc-unfront` (NC `AXFrontmost=false`): rejected outright with `-25201` (illegal argument). You can't un-frontmost an app; you can only make another app frontmost.
  - ✅ **`self-bounce` moved focus to Firefox on every click.** Activate the windowless probe process (system-wide focused app briefly becomes "none", so NC has let go), then set the target's `AXFrontmost` back. Firefox's reactivation is now a real activation, and that's what takes focus back. No click is needed and nothing visible should happen.
  - `finder-bounce` was never reached.
  - Implication: in the real app, FocusFix (an `LSUIElement` app with no windows) can bounce through itself. That removes per-app safe click spots, the biggest risk in the plan.
  - Lesson for Phase 2/3: overlapping notification clicks interleave fixes. The real app should cancel any pending fix when a new notification click arrives (debounce).
  - Still to confirm: typing works with `self-bounce` *alone* (the ladder didn't undo earlier steps), and there's no visible flicker.
- **Speed pass.** Ant: self-bounce "works kinda but it's slow". In the ladder run, typing came back about 0.8s after the click: a 0.35s wait, then three useless strategies at 0.15s each before `self-bounce` ran. Probe changes:
  - Detect the notification on mouse *down* (the element is still under the cursor), but act on the matching mouse *up*. NC handles the click on mouse up, so that's the earliest moment that makes sense.
  - Default wait after mouse up is now 50ms (`--delay`), and the gap inside the bounce is 20ms (`--gap`).
  - Verify 80ms later; if NC took focus back, retry (up to 3 tries). That makes small delays safe to try.
  - Debounce: a new notification click cancels a fix that hasn't started.
  - The log now shows how many ms after mouse up the fix was applied.
- **Results, fast `--try self-bounce` run (alone, 23 clicks):**
  - ✅ **22/22 bug-case clicks fixed on the first attempt**, with no retries. The bounce lands 78–118ms after mouse up (typically about 82ms), and focus is verified on Firefox by about 165ms. This confirms `self-bounce` works on its own, without the ladder's other steps.
  - Close (`AXButton#xmark "Close"`) and clicks in the empty list area also left NC holding focus. Bouncing back to the app that owned the top window was the correct result there too.
  - ❌ **New bug found (the first click of the run).** Claude was frontmost and Ant clicked a *Firefox* notification. That's the normal "first click works" case, where NC activates Firefox itself. Our bounce fired before Firefox came forward, so it targeted Claude and interfered. It retried 3× and ended with **no focused app at all**. Lesson: never bounce blindly.
  - Design for Phase 3:
    - Notification `AXDescription` starts with the app name ("Firefox, …"), which identifies the target app.
    - **Fast path:** the notification's app is already the top window owner at mouse down (the bug case), or the click hit a button (Close etc.). Bounce right away to the top window owner from mouse down.
    - **Otherwise** NC is opening a different app. Do nothing, but keep a safety net: about 400ms later, if NC still has focus and isn't the top window owner, bounce to the top window owner.
    - Watch out: the app name comes from a localized label, so match it against `NSRunningApplication.localizedName` with care, and keep the safety net as the fallback.

### 2026-12-05 — Phase 1 skeleton
- Accepted the Xcode license with `sudo xcodebuild -license accept`. The interactive `-license` pager doesn't work from Claude's `!` prompt.
- The Xcode project (`FocusFix.xcodeproj`) is hand-written and uses a synchronized folder group (objectVersion 77). Any `.swift` file dropped into `FocusFix/` is picked up automatically, with no project-file edits.
  - Menu bar only: `LSUIElement = YES` via `INFOPLIST_KEY_LSUIElement`, generated Info.plist.
  - App Sandbox off, Hardened Runtime on (needed for notarization later), deployment target macOS 14.
  - Placeholder bundle ID `com.focusfix.FocusFix`.
- App: a SwiftUI `MenuBarExtra` whose icon shows a warning triangle when access is missing. `PermissionManager` polls `AXIsProcessTrusted()` every second. The first-run window is AppKit-hosted (`NSHostingController`) because a SwiftUI `Window` scene can't reliably open at launch in a menu-bar-only app on macOS 14.
- Only Accessibility is requested. Phase 0 showed the listen-only *mouse* tap works without Input Monitoring.
- Blocker: `xcodebuild` failed to load `IDESimulatorFoundation` (symbol missing from `/Library/Developer/PrivateFrameworks/DVTDownloads`). Xcode's first-launch system packages are stale. Fix: `sudo xcodebuild -runFirstLaunch`. The sources compile cleanly with `swiftc` in the meantime.
- Known future issue: no code-signing identity exists yet, so builds are ad-hoc signed. macOS ties the Accessibility grant to the code signature, so with ad-hoc signing every rebuild may need access re-granted. Fix: a free Apple Development certificate (Xcode → Settings → Accounts) now, then a Developer ID for release (Phase 5).
- `sudo xcodebuild -runFirstLaunch` fixed the plug-in error. **The first `xcodebuild` build succeeded.**
  - Output: `build/Debug/FocusFix.app`, universal (arm64 + x86_64).
  - Bundle checks: `LSUIElement=true`, ad-hoc signed with Hardened Runtime (`flags=adhoc,runtime`), no sandbox entitlement.
  - Launched and running, with no errors in the log.

### 2026-12-05 — Phase 2 detection
- New files:
  - `EventMonitor` is a listen-only tap on mouse down/up. It ignores events tagged with `syntheticTag` and turns itself back on if macOS disables it.
  - `NotificationClickDetector` hit-tests at mouse down, walks up to the `AXNotificationCenterAlert`/`Stack`, sorts the click into body / stack / button / list area, parses the app name from the label, and records the top window owner.
  - `FocusFixController` runs the monitor only while Enabled && trusted, and turns the click into a decision when the mouse comes back up.
- Decision rules (logged only, nothing acts yet):
  - **restore now:** the notification's app is already in front, the click hit Close, or it hit empty list space
  - **watch:** the notification opens a different app (macOS should switch by itself)
  - **ignore:** other NC controls like Options or Show Less, where the user is still inside NC
- Logging goes to unified logging, subsystem `com.focusfix.FocusFix`. Only the app name is logged (`privacy: .public`), never the notification's text. The menu shows the last click and its decision.
- The menu has an Enabled toggle (stored in UserDefaults) that starts and stops the tap.
- Rebuilt app: clean build. The ad-hoc signature changed, so the existing Accessibility grant is expected to stop applying. This is the re-grant problem noted in Phase 1.
- **Phase 2 results (22 notification clicks):** detection works.
  - 1× Claude in front + Firefox notification → `watch (opening Firefox)` ✅ (the first-click case the probe got wrong)
  - 21× Firefox in front + Firefox notification → `restore Firefox now` ✅
  - App name parsing works ("Firefox"). Mouse held 73–140ms.
  - Close / Options / stack clicks weren't exercised yet.
- Gotcha: in zsh, `log` is a **shell builtin**, so `log show …` silently printed nothing. Use `/usr/bin/log show --predicate 'subsystem == "com.focusfix.FocusFix"'`.
- "It's not working" from Ant = typing still breaks. Expected: Phase 2 only decides and logs, and the fix lands in Phase 3.

### 2026-12-05 — Phase 3 fix
- `FocusFixer` brings the probe's proven self-bounce into the app:
  - **restore now** → 50ms after mouse up: skip if focus is already right; otherwise AX-activate FocusFix, wait 20ms, activate the target, verify at +80ms, retry up to 3×.
  - **watch** → at +400ms, only if NC still has focus, restore to the top window owner.
  - Each new notification click bumps a generation counter, so stale retries and watches stand down (the debounce).
- The menu shows the last click's decision and the fixer's outcome. Outcomes are logged under category `fix`.
- Gotcha: `OSLogType` has no `.notice`; the equivalent is `.default`.
- Relaunched. As predicted, the rebuild invalidated the ad-hoc Accessibility grant (the monitor didn't start), so Ant has to re-grant.
- **Phase 3 results (18 clicks, Firefox in front):** **18/18 focus restored on the first attempt**, including one Close click.
  - Verified 165–253ms after mouse up. That figure includes the 80ms verify wait, so the bounce itself completes in roughly 85–170ms.
  - `held=0ms` on some clicks: a trackpad tap sends down and up almost together, which is harmless.
  - Not exercised yet: the first-click case (another app in front → `watch`), Options, and a collapsed stack.
- Ant confirmed: typing feels instant, and the first-click case (another app in front) works normally with no interference. **Phase 3 done.**

### 2026-12-05 — Free distribution + stable signing
- Decision: ship free on GitHub (MIT), no paid Developer Program for now. Without notarization, users get a one-time Gatekeeper block and use System Settings → Privacy & Security → **Open Anyway**. Right-click → Open no longer bypasses it on recent macOS.
- Published https://github.com/Ant1-dev/FocusFix. The probe logs (which contain notification text) and build output are gitignored.
- Created a self-signed code-signing identity, **"FocusFix Signing"**:
  - RSA 3072, codeSigning EKU, valid until 2036.
  - Imported into the login keychain and trusted for code signing.
  - Backup at `signing/FocusFix-Signing.p12` (gitignored). The `.p12` password is stored in the login keychain as "FocusFix signing backup password".
- Why it matters: TCC keys the Accessibility grant to the code signature's designated requirement. Ad-hoc → `cdhash`, which changes every build. Now → `identifier "com.focusfix.FocusFix" and certificate root = H"883a72…"`, which is stable across rebuilds *and across released updates*.
- Project wiring: `Config/Signing.xcconfig` (committed) defaults to ad-hoc and `#include?`s the gitignored `Config/Signing.local.xcconfig`, which selects "FocusFix Signing". Clones without the cert still build. Verified both ways.

### 2026-12-05 — Phase 4 polish
- ✅ **Stable signing confirmed.** The first rebuild after switching to "FocusFix Signing" changed most source files, and Accessibility access survived (`monitor start → running`, no re-grant).
- `AppSettings` (UserDefaults): restore delay (default 50ms) and app-switch wait (default 400ms), both live-read by `FocusFixer`, plus excluded bundle IDs. Launch at login uses `SMAppService.mainApp` and is re-read from the system each time Settings opens, because the user can change it in System Settings → Login Items.
- Settings window (AppKit-hosted SwiftUI `Form`, grouped style): enable toggle, launch at login (shows a "requires approval" hint), excluded apps with icons via `NSOpenPanel`, timing sliders with reset, version, and a GitHub link. Opened from the menu with ⌘,.
- Exclusions are checked in `FocusFixer.restore`, so they apply to both the fast path and the watch path.
- App icon: generated by `Scripts/make-icon.swift`, reproducible and committed. Blue→indigo macOS-grid squircle, white SF Symbol keyboard, orange notification dot. Wired in with `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`.
- Dropped from the original plan: per-app *safe click spots*. The no-click bounce made them unnecessary.

### 2026-12-05 — Phase 5 release v0.1.0
- `Scripts/release.sh`: builds Release, then refuses to ship unless the app is signed by "FocusFix Signing" with Hardened Runtime. Packages a zip (`ditto`, which keeps the signature) and a DMG with an Applications symlink (signed too), and writes SHA256SUMS.
- Gotcha: `cmd | grep -q` under `set -o pipefail` fails falsely. `grep -q` exits on the first match, `codesign` gets SIGPIPE, and pipefail reports it. Fix: capture the output into a variable, then match.
- Verified the packages: mounted the DMG and unzipped the zip; the app signature is valid in both. The designated requirement matches the dev build, so the same Accessibility grant applies. `spctl` → rejected, expected for an un-notarized app (users click Open Anyway once).
- README: Install section (DMG → Open Anyway → Accessibility), why the warning appears, an `xattr` shortcut, and the note that updates keep the permission.
