# FocusFix

A tiny macOS menu bar app that fixes a long-standing macOS bug: **after you click a notification, your typing goes nowhere.**

> Status: early release (v0.1.0). Tested on macOS 27; requires macOS 14 or later. **[Download the latest release](https://github.com/Ant1-dev/FocusFix/releases/latest)**

## The bug

1. Click a notification from an app. The app comes forward and typing works.
2. Click a *second* notification from the same app while it's already in front.
3. The window looks focused, but **keystrokes go nowhere** until you click inside it with the mouse.

It happens with any app (reproduced with Discord in Firefox and others). Other people have reported it on Apple's forums:

- [Clicking notifications breaks keyboard focus](https://discussions.apple.com/thread/255995404)
- ["Phantom focus" on Sonoma, Sequoia and Tahoe](https://discussions.apple.com/thread/256232766)

## What's actually going on

Measured with the Accessibility API (see [`Phase0-Probe/`](Phase0-Probe/)):

- After the click, **two apps both claim the foreground**. The app on screen (say Firefox) reports itself frontmost, with its window main and focused.
- At the same time, the system-wide focused app is **Notification Center**, and its focused window is an invisible panel. That's where your keystrokes go.

Normally, the target app *activating* takes focus back from Notification Center. When the app is already active, activating it again does nothing, so nothing takes focus back.

## How FocusFix fixes it

1. **Listens** for mouse clicks. It uses a listen-only event tap, so it can't block or change your clicks, and it never sees the keyboard.
2. **Checks** whether the click landed on Notification Center, and on what (notification, Close button, Options…), plus which app is in front.
3. **Bounces focus**, but only in the bug case: FocusFix, which has no windows, activates itself for about 20ms. That makes Notification Center let go. Then it activates your app again. That second activation is real, so focus comes back.
   - Takes about 0.1s after you release the mouse.
   - No synthetic clicks, nothing visible.
4. **Stays out of the way** when a notification opens a *different* app. macOS handles that case correctly. FocusFix only steps in if Notification Center still has focus about 0.4s later.

## Install

1. Download **FocusFix-x.y.z.dmg** from [Releases](https://github.com/Ant1-dev/FocusFix/releases/latest). Open it and drag **FocusFix** into **Applications**.
2. Open FocusFix from Applications. macOS will block it the first time: *"Apple could not verify FocusFix is free of malware…"*. Click **Done**.
3. Go to **System Settings → Privacy & Security**, scroll down to the FocusFix message, click **Open Anyway**, and confirm.
4. FocusFix's setup window opens. Follow it to turn on **Accessibility** access.

You only need to do this once. The menu bar shows a keyboard icon when FocusFix is running.

**Why the warning?** FocusFix is free and isn't notarized by Apple, which needs a paid developer membership. It's open source, so you can read every line or build it yourself (below). Terminal users can skip steps 2–3 with:

```bash
xattr -dr com.apple.quarantine /Applications/FocusFix.app
```

Updates are signed with the same certificate, so the Accessibility permission carries over.

## Settings

Open from the menu bar icon → **Settings…** (⌘,):

- **Launch at login**
- **Excluded apps:** FocusFix never moves focus to these
- **Timing:** how soon FocusFix steps in after a click (default 50ms), and how long it waits when a notification opens a different app (default 400ms)

## Build from source

Requires macOS 14+ and Xcode.

```bash
git clone https://github.com/Ant1-dev/FocusFix.git
cd FocusFix
xcodebuild -project FocusFix.xcodeproj -target FocusFix -configuration Release SYMROOT="$PWD/build"
open build/Release/FocusFix.app
```

Or open `FocusFix.xcodeproj` in Xcode and press Run.

## Permissions

FocusFix needs **Accessibility** access to see what you clicked and to switch app focus. On first launch it shows a setup window that takes you to System Settings → Privacy & Security → Accessibility.

It doesn't need Input Monitoring and never reads what you type. It isn't sandboxed because sandboxed apps can't observe other apps' input. That's also why it can't be on the Mac App Store.

## Roadmap

- [x] Verify the root cause and the fix (probe)
- [x] Menu bar app + permission setup
- [x] Notification click detection
- [x] Focus restore
- [x] Settings: timing, per-app exclusions, launch at login, icon
- [x] Signed release download

## License

[MIT](LICENSE)
