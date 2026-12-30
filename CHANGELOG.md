# Changelog

Henge collects the fixes from the community forks of [Leviidev/Henge](https://github.com/Leviidev/Henge)
into one build, with a few additions, aimed above all at iPad (tested hardware: iPad Pro M4).
Every change keeps its original author in the git history.

## 0.6.14 (126)

- A Mac that says "Your computer was restarted because of a problem" at every start, always for the same old crash
  (same process, same addresses): Henge gives the Mac fresh RAM at each boot, so that report is kept in the Mac's
  auxiliary storage and macOS never clears it there. A Mac's settings now have "Clear Saved Crash Report": with the
  Mac shut down, Henge looks for the panic text in auxiliary.bin and blanks that region only, after copying the
  whole file aside; "Put Back Auxiliary Storage" restores the copy. If no report is found, nothing is changed.

## 0.6.13 (125)

- My Henge: every Mac has its own code (Mac tools › My Henge). While the Mac runs, Henge sends what it is doing
  (runners, the job and step each one is at, CPU, in front or away) every 30 s and at once when a build starts or
  ends, to la-push-relay; the My Henge app reads it with the code and shows it in widgets, a Live Activity and
  notifications. The key that proves a report comes from this Mac never leaves Henge. It can be turned off there.

## 0.6.12 (124)

- iOS closed Henge two minutes after it went to the background while the Mac compiled: its limit is 80 % of
  ONE core over 60 s (cpu_resource_fatal), and the Mac uses several. In the background the Mac now runs in
  turns, at most 60 % of one core (paused when that share is used, run on when a second of CPU is earned back),
  so iOS leaves it alone; it is slower while away and at full speed again once Henge is in front. The log says
  every 30 s how much it ran.

## 0.6.11 (123)

- Mac tools has a Trackpad and mouse section with two sliders: Pointer speed (now down to 0.1×, for when a
  small move on the iPad's trackpad sends the Mac's pointer too far) and Scroll speed. Both apply at once,
  while the Mac runs; Pointer speed used to wait for the next start. Settings uses the same range.

## 0.6.10 (122)

- The installed version shows in Settings (New versions) and in a session's Details (About).

## 0.6.9 (121)

- Scroll speed (session Details and Settings) goes down to 0.01x. Even at 0.1x a trackpad scrolled fast: every
  scroll event sent at least one whole wheel unit. Fractions of a unit are now kept and add up, so slow speeds
  really are slow.

## 0.6.8 (120)

- Henge closed when the iPad's Notification Center came down over a running Mac (0.6.6, Dec 24): Metal was building a
  pipeline for the Mac's screen right then and failed inside ("os_unfair_lock is corrupt"). The GPU is now let go as
  soon as Henge stops being active, not only in the background, and taken back when it is active again.
- While the Mac is on screen, the gestures from the screen's edges wait for a second swipe (the first goes to the Mac).

## 0.6.7 (119)

- Turn On JIT no longer takes the port of another device on the same Wi-Fi: since iOS 26 each device advertises the
  port it picked at boot, and the helper took the first that answered (an iPhone nearby: "Timed out connecting to
  10.7.0.1:58971" on the iPad, with LocalDevVPN connected). Now only this device's own service counts (registered on
  it, or on the network under its own name); without it, the helper scans this device's ports as before.

## Builds (no new version)

- What was compiled before comes back instead of being compiled again: ccache for the engine and the installer, and
  Xcode's compilation cache for the app (`HENGE_XCODE_CACHE=0` turns it off; a build that fails with it is tried once
  without). The own Mac keeps them in ~/Library/Caches/henge-build; GitHub keeps them between runs.
- `tools/kit_sin_internet.sh` makes a .zip to build on that Mac without internet: `zsh compilar.sh` uses what the runner
  already has (Husk's libraries, the icon, the caches) and leaves the IPA on the Desktop.

## 0.6.6 (118)

- Mac tools shows the device's temperature level below the runners (iOS gives four levels, not degrees), since when, and
  what to do at each one.
- Xcode, in Mac tools, starts with what it is doing now: one row for each runner and one for each other build or upload
  (from Xcode itself, Terminal or a script). Build, archive, export, upload to App Store Connect, validating, notarizing,
  tests, resolving packages and more, with what it is at (compiling so many files, linking, signing), the job's step, the
  time it has taken and, from the second time on, an estimate of its progress from how long the same one took last time.
  The helper inside the Mac reads this from its processes and the runners' logs, and updates itself.
- A test of bringing in a Mac no longer fails on Macs whose volume allocates more for a copy written in pieces.

## 0.6.5 (117)

- Memory with several CPUs, which can end in a macOS kernel panic:
  - When macOS takes a page away from a program (a TLBI), Henge now waits for any other CPU that may be in the middle of an
    access to it. Before, if iOS paused that CPU right there, its store landed in the page later, when it was already
    something else's. `HV_TLBI_WAIT=0` in henge-env.txt goes back to the old way, to measure what it costs.
  - Accesses that take the engine's slow path are whole in every size and keep the order that atomic, acquire and release
    instructions ask for.
  - `make test-mp` runs several CPUs at once and finds these in 0.6.4. Builds run it.
- Bringing in a Mac: checks the free space first, shows how far it is, doesn't freeze the app meanwhile, and leaves nothing
  behind if it is cut short. The folder it comes from stays whole until it is done. A Mac with more memory than the device
  can give starts with what suits it.
- Crash reports (Settings, Log): the log is kept when macOS panics, the Mac stops by itself or Henge is closed with it on.
- Snapshots show what deleting each would free.
- Slow down when hot (Settings): 15 frames a second until the device has cooled, and 3 CPUs at most for a Mac started then.
- A warning when the device is almost full while a Mac runs.

## 0.6.4 (116)

- While a Mac is set to update macOS it starts with 3 CPUs at most, and with its usual number again after it is shut down.
  macOS 27.2 panicked with 6 while it prepared 27.3, and updated with 3.

## 0.6.3 (115)

- Get Ready to Update macOS, in a Mac's settings: takes a snapshot and starts the Mac as the virtual model it was installed
  as until it is shut down. Reporting another model is the likely cause of "Failed to personalize the software update".

## 0.6.2 (114)

- Right after a Mac starts, My commands and Mac tools wait for the helper inside it instead of asking for the set up
  command again, and the helper starts sooner.

## 0.6.1 (113)

- The helper inside the Mac keeps itself up to date from now on: the set up command is needed this once, and no more.
- My commands opens a new Terminal window on the Mac and stays on screen: a tap types a command there and presses Return.

## 0.6.0 (112)

- Snapshots, in a Mac's settings: the Mac as it is at one moment, made at once and taking room only for what changes after.
  Going back keeps the Mac as it was in a snapshot too.
- Backups are compressed as far as iOS can (LZMA, on all processors), checked piece by piece, and go on while another app
  is in front. One tap does it once a place is chosen, also from Home. Older backups can still be brought in; the new ones
  need this version or a newer one.

## 0.5.0 (111)

- Shut Down macOS goes through the helper inside the Mac, which asks macOS as the Apple menu does: no window to wait for.
  It needs the set up command run again. Without it, the power key is now held long enough for a slow Mac to see it.
- Backups: a Mac's settings have Back Up Now, to a USB-C drive or any folder. Each is read back and compared, the last two
  are kept, and Home says when a week has gone by.
- Give Back Free Space, in a Mac's settings: files deleted in macOS stop taking room on the device.
- Mac tools, a new button: GitHub's runners on the Mac with their job and step, deleting what Xcode leaves behind, and
  pausing Spotlight in build mode. A notification says when a job is over, and when one goes on without graphics.
- My commands: saved commands, put at the Mac's cursor with a tap.
- Files dragged onto the Mac's screen go to its Henge folder.
- Shortcuts and Siri: Start a Mac, which turns JIT on first, and Set build mode.
- Suspend, beside Shut Down: the Mac is saved as it is and goes on from there. With Instant Resume and Keep the Mac running
  both on, it is also saved in the background after 10 idle minutes, or when memory runs short.

## 0.4.1 (110)

- Shut Down macOS, when macOS isn't listening to the Mac's power button, presses Control and the keyboard's power key
  instead, which opens macOS's own Shut Down window.

## 0.4.0 (109)

- Keyboard: ⌥ Tab switches apps on the Mac, as ⌘ Tab would; ⌘Q, ⌘W, ⌘M, ⌘N and ⌘, are offered to the Mac before iPadOS,
  and ⌃⌥Q is always the Mac's ⌘Q.
- The session's controls can be chosen, ordered and moved (Settings, Session controls), with new buttons for build mode,
  Spotlight, Mission Control, screenshots and Force Quit.
- Files can be sent to the Mac's Henge folder from any app's Share sheet.
- Pictures can be copied and pasted both ways. The Mac needs the set up command again for it.
- Build mode, for long work: the screen draws less, so the device stays cooler.
- A Live Activity with the Mac's state, and notifications when it turns off, the device gets hot or memory is short.
- Henge is in Spanish, apart from the JIT setup screens and some errors.
- A SideStore source, and a daily check for new builds and for changes in the official Henge.

## 0.3.7 (108)

- The Mac keeps running while another app is in front (Settings, In the background). Henge plays silence so iOS doesn't
  suspend it, and can follow the location as a second reason. iOS gives no GPU to an app in the background, so macOS
  works on without drawing, and its screen comes back with Henge.

## 0.3.6 (107)

- The Macs tab shows how much room macOS has left on its disk, next to what the disk takes on this device.

## 0.3.5 (106)

- A button in the session's controls quits the app in front on the Mac (⌘-Q, which on a keyboard quits Henge). Hold it to
  close only the window or tab (⌘-W).

## 0.3.4 (105)

- The power button in the session's controls offers Shut Down macOS, which presses the Mac's own power button so macOS
  closes its apps and saves first. Turning the Mac off at once is still there, as Turn Off Now.

## 0.3.3 (104)

- A click of a physical trackpad or mouse no longer presses the session's controls as well as the Mac: with iPadOS's
  hidden pointer left over the keyboard button, each click opened the row of keys and made the Mac's screen smaller.

## 0.3.2 (103)

- A button in the session's controls switches apps on the Mac (⌘-Tab, which iPadOS keeps for itself). Tap again to go
  further; hold it for the previous app, the app's next window (⌘-`) or the next tab (⌃-Tab).

## 0.3.1 (102)

- The paste button is always in the session's controls, and above the on-screen keyboard (Leviidev/Henge#226).
- Pasting waits until the Mac has the text, so a busy Mac no longer pastes what it had copied before. Text pasted just
  after login, or into a resumed Mac, is no longer lost. If something stops it, Henge says what.
- Notices at the top no longer cover the controls.
- A stopped Mac's disk can be made larger (from Leviidev/Henge#139 by oliverames).

## Unreleased

### The screen is a Magic Trackpad 2
- The session's trackpad is no longer a relative mouse: the engine presents it to the Mac as
  a Magic Trackpad 2 (Apple's vendor multitouch format) on the xHCI USB bus, so the guest's
  own multitouch engine does the pointing and gestures: two-finger scroll, three-finger
  swipes for Spaces, Mission Control and App Exposé, two-finger taps for right-click, and so
  on. Settings > Trackpad picks the input mode: the touchscreen itself, or the volume buttons.
- **Touchscreen mode**: a quick tap is a left click, a quick two-finger tap is a right click,
  and touching then holding presses the button down so moving drags.
- **Volume-button mode** (iPhone): up is left click, down is right click (or swap them), and
  the surface only points and gestures. Settings offers three ways to read the buttons:
  *delay hold* (wait to detect a hold, so the click lags), *tap then drag* (click at once,
  then press down if still held), and *camera intercept* (true press/release via the camera;
  it always runs a frame stream, which the capture interaction needs, so the camera stays on).
- The session controls are now shown with a four-finger tap, leaving three fingers free for
  the Mac's own gestures.
- `devices/xhci.c` generalises the xHCI host to two USB devices (the keyboard and the
  trackpad). The report format follows the Linux kernel's `hid-magicmouse` MT2 support and
  VoodooInput's Magic Trackpad II emulation.

## 0.2.0 (100)

Based on upstream `main` at b744a78.

### Display colour
- macOS no longer looks pale: the half-float display surface is shown as WindowServer wrote it
  instead of being sRGB-encoded a second time. Colour probe for diagnosis (`HV_COLOR_PROBE`).
  — [hungbenjamin402](https://github.com/hungbenjamin402/Henge)
- Colour matching for the iPad's P3 panel (the Mac's frames are tagged sRGB), with live
  *Color matching*, *Linear color conversion* and *Brightness* controls in the session's Details.
  — [sonnx0868](https://github.com/sonnx0868/Henge)

### iPad, Magic Keyboard and trackpad
- Magic Keyboard scrolling calibrated, smoother input, and the device's thermal state in Details.
- Smaller, sharper pointer on iPad, with a size and a sharp-edges setting.
- Video planes copied through the IOSurface's real layout.
  — all three: [sonnx0868](https://github.com/sonnx0868/Henge)
- iPadOS's own hide-keyboard key ends typing, so the Mac takes the full screen again.
  — [gavinnolan](https://github.com/gavinnolan/Henge)
- Screen modes for a Mac on iPad: *Retina* (every pixel of the panel, at 2x), *Performance*
  (about 30% fewer pixels), *Fit this iPad* and *16:9*. Retina is opt-in: it costs a lot of
  emulated GPU work.
  — Retina from [AdamLovattDevOps](https://github.com/AdamLovattDevOps/Henge), Performance from sonnx0868
- 120 Hz ProMotion support, 4 GB default memory on 8 GB iPads, sampling profiler and GPU
  trace/shader dump tools. — [AdamLovattDevOps](https://github.com/AdamLovattDevOps/Henge)

### External display
- A Mac on an external display before iOS 27 too (iOS 17–26), the picture coming back to the
  device when the monitor is unplugged, and unplugging one display no longer freezes the others.
  — [hungbenjamin402](https://github.com/hungbenjamin402/Henge)

### JIT
- At launch, LocalDevVPN is connected first when it is off.
  — [braedonsaunders](https://github.com/braedonsaunders/Henge) (upstream PR #3)
- JIT on cellular: explains the failure and retries instead of blaming LocalDevVPN.
- Personal (free) teams can sign the app: `HENGE_ENTITLEMENTS`.
  — both: [hungbenjamin402](https://github.com/hungbenjamin402/Henge)

### Additions
- **About This Mac can report the device Henge runs on**: a per-Mac *About This Mac*
  setting makes the Mac say it is this iPhone/iPad, with its chip (the config region's
  SoC name) and its name (a boot-time fixup of the firmware's Apple ADT device tree,
  `host/dt_fixup.c`; nothing on disk is patched). A second toggle also reports a model
  identifier so the guest shows a matching icon: the real one when the guest macOS
  knows it, else the newest equivalent it recognises — an iPhone 18 Pro Max on Sequoia
  reports iPhone17,2 (the 16 Pro Max) while the name stays "iPhone 18 Pro Max"
  (`DeviceIdentity.swift`, `make test-identity`).
  CLI: `--soc-name`, `--product-name`, `--model-id`, `--serial`, `--model`.
- **Performance settings** (Settings → Performance), applied each time a Mac starts:
  - *Mac refresh rate*: 60 Hz by default. Every frame is emulated and replayed, so 120 Hz
    halves the CPU left to apps; 120 Hz stays available.
  - *Faster disk writes* (on): `F_BARRIERFSYNC` instead of a full `fsync`.
  - *Quicker wake from idle* (off): an idle CPU watches for work for 50 µs before sleeping.
  - *Superblocks (experimental)* (off): translated code runs on past conditional branches.
  - `Documents/henge-env.txt` still overrides everything.
- **Hide the session controls**: a button left of Keyboard hides the bar over the Mac; a
  four-finger tap brings it back (a hint says so the first three times). iPadOS's own
  three-finger undo/copy/paste bar is turned off inside the session so it doesn't interfere.
- Merges kept the Xcode 27 build: the built-in StikJIT helper and the Liquid Glass icon stay
  (the m4 fork's Xcode 16 changes, which remove them, are left out).
- Display name back to *Henge*; version 0.2.0 (100) so sideloading stores treat it as an update.

### Not included
- `HV_GROUPS` (grouped memory accesses): upstream measured it no faster and it fills the JIT
  region sooner.

## Building

As upstream (see README): Xcode 27, `xcodegen`, `meson`, `rustup` with `aarch64-apple-ios`,
and a built [Husk](https://github.com/Leviidev/Husk) at `~/Documents/Coding/Husk`. Only Husk's
`build_ios.sh libffi glib libslirp` and `build_rppairing_ios.sh` are needed for Henge.
