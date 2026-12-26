// Fork doctoralvarez/Henge - version 1.1.0
// Changelog:
//  - 1.1.0 (2026-12-25 20:38 America/Mazatlan): the installed version shows in New versions.
//  - 1.0.0 (2026-12-24 17:11 America/Mazatlan): scroll speed slider from 0.01x (was 0.1x).
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var jit = JITCoordinator.shared
    @AppStorage(JITCoordinator.autoEnableKey) private var jitAtLaunch = false
    @AppStorage(HardwareMouse.speedKey) private var mouseSpeed = 1.0
    @AppStorage(HardwareMouse.reverseKey) private var reverseScrolling = false
    @AppStorage(HardwareMouse.scrollSpeedKey) private var scrollSpeed = 0.3
    @AppStorage(VolumeClicks.inputModeKey) private var inputMode = VolumeClicks.InputMode.touchscreen
    @AppStorage(VolumeClicks.modeKey) private var volumeMode = VolumeClicks.Mode.delayHold
    @AppStorage(VolumeClicks.swapKey) private var swapButtons = false
    @AppStorage(PhysicalMouseButtons.swapKey) private var swapMouseButtons = false
    @AppStorage(EngineTuning.refreshKey) private var refreshRate = 60
    @AppStorage(EngineTuning.fastFlushKey) private var fastFlush = true
    @AppStorage(EngineTuning.wfiSpinKey) private var wfiSpin = false
    @AppStorage(EngineTuning.superblocksKey) private var superblocks = false
    @AppStorage(JITBootstrap.codeCacheKey) private var codeCacheMB = JITBootstrap.defaultCodeCacheMB
    @AppStorage(DeskAppearance.key) private var appearance = DeskAppearance.system
    @AppStorage(InstantResume.key) private var instantResume = false
    @AppStorage(BackgroundKeeper.key) private var keepRunning = true
    @AppStorage(MacMonitor.noticesKey) private var notices = true
    @AppStorage(MacMonitor.activityKey) private var liveActivity = true
    @AppStorage(MacMonitor.buildKey) private var buildMode = false
    @AppStorage(MacMonitor.coolKey) private var autoCool = true
    @AppStorage(HardwareKeys.switchKey) private var optionTab = true
    @AppStorage(UpdateCheck.key) private var updateCheck = true
    @ObservedObject private var updates = UpdateCheck.shared
    @AppStorage(BackgroundKeeper.locationKey) private var keepRunningLocation = false
    @AppStorage(MacAppsFeature.key) private var macApps = false

    /// The second footer paragraph: how you click, given the selected input mode.
    private var inputDescription: String {
        if inputMode == .touchscreen {
            return L("Tap to click once. Tap then hold to begin dragging. Quickly tap with two fingers to right-click.")
        }
        switch volumeMode {
        case .delayHold:
            return L("Delay hold waits to see if you're holding or just clicking the volume button, which results in all clicks being ~0.5s long.")
        case .tapThenDrag:
            return L("Tap then drag waits to see if you're holding or just clicking the volume button, but it unconditionally sends a single click regardless of whether you tap or hold, which results in shorter clicks at the cost of sending a click before holding.")
        case .intercept:
            return L("Activates the camera in order to intercept volume keys properly. This causes the volume keys to behave in the same way a mouse's buttons do, but it causes higher temperatures, as the camera is always on.")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("JIT") {
                    LabeledContent("Status", value: JITBootstrap.ready ? L("On") : L("Off"))
                    Picker("Method", selection: $jit.method) {
                        ForEach(JITMethod.allCases) { Text($0.title).tag($0) }
                    }
                    Text(jit.method == .automatic ? jit.automaticDescription : L("Henge uses %@.", jit.method.title))
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Set up JIT") { jit.showSetup = true }
                    Toggle("Turn on JIT when Henge opens", isOn: $jitAtLaunch)
                    if jitAtLaunch {
                        Text("Henge connects LocalDevVPN first when it is off, and comes back.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    LabeledContent("Code region", value: L("%lld MB, claimed once per launch", Int(JITBootstrap.jitBytes >> 20)))
                }
                .listRowBackground(Desk.card)
                Section("Memory") {
                    LabeledContent("Extra memory", value: Entitlements.increasedMemory ? L("On") : L("Off"))
                    LabeledContent("Henge's limit", value: ByteText.string(UInt64(Entitlements.memoryLimitAtLaunch)))
                    LabeledContent("Free for Henge", value: ByteText.string(UInt64(henge_available_memory())))
                    Text(Entitlements.increasedMemory
                         ? "A Mac's memory is kept out of this limit once JIT is on. If iOS refuses that, it uses free storage instead."
                         : "This install isn't signed with the increased memory limit entitlement. Reinstall Henge with a certificate that has it. Export your Mac first if the reinstall replaces the app's data.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("Session controls") {
                    NavigationLink("Choose and arrange the buttons") { SessionToolbarEditor() }
                    NavigationLink("My commands") { CommandLibraryView() }
                    Toggle("⌥ Tab switches apps on the Mac", isOn: $optionTab)
                    Text("With a keyboard attached. iPadOS keeps ⌘ Tab for itself, so ⌥ Tab stands in for it: hold ⌥ and press Tab as you would with ⌘. ⌃⌥Q is ⌘Q on the Mac.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                if Device.isPad {
                    Section("Mouse and Trackpad") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Pointer speed")
                            Slider(value: $mouseSpeed, in: 0.5...3)
                        }
                        Toggle("Reverse scrolling", isOn: $reverseScrolling)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Scroll speed")
                            Slider(value: $scrollSpeed, in: 0.01...1.5)
                        }
                        Toggle("Swap physical right and middle buttons", isOn: $swapMouseButtons)
                        Text("Only enable this if your physical mouse's right and middle buttons are reversed in the Mac. Touch controls stay unchanged. Restart the Mac session to apply.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text("A Magic Keyboard or a Bluetooth mouse moves the Mac's pointer. Pointer speed changes apply the next time a Mac starts; scroll speed changes apply immediately.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Desk.card)
                }
                if !Device.isPad {
                    Section("Trackpad") {
                        Picker("Input mode", selection: $inputMode) {
                            Text("Touchscreen").tag(VolumeClicks.InputMode.touchscreen)
                            Text("Volume buttons").tag(VolumeClicks.InputMode.volumeButtons)
                        }
                        .pickerStyle(.menu)
                        if inputMode == .volumeButtons {
                            Picker("Button mode", selection: $volumeMode) {
                                Text("Delay hold").tag(VolumeClicks.Mode.delayHold)
                                Text("Tap then drag").tag(VolumeClicks.Mode.tapThenDrag)
                                Text("Camera intercept").tag(VolumeClicks.Mode.intercept)
                            }
                            .pickerStyle(.menu)
                            Toggle("Swap buttons", isOn: $swapButtons)
                        }
                        Text("Henge is able to emulate a Magic Trackpad, allowing you to perform native macOS gestures using your device's touchscreen.\n\n\(inputDescription)")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Desk.card)
                }
                Section("Performance") {
                    Picker("Mac refresh rate", selection: $refreshRate) {
                        Text("30 Hz").tag(30)
                        Text("60 Hz").tag(60)
                        Text("120 Hz").tag(120)
                    }
                    .pickerStyle(.segmented)
                    Toggle("Faster disk writes", isOn: $fastFlush)
                    Toggle("Quicker wake from idle", isOn: $wfiSpin)
                    Toggle("Superblocks (experimental)", isOn: $superblocks)
                    Picker("Code cache", selection: $codeCacheMB) {
                        Text("512 MB").tag(512)
                        Text("1 GB").tag(1024)
                        Text("1.5 GB").tag(1536)
                    }
                    Text("A bigger code cache empties less often and takes more memory (about 1.75 times its size); Henge picks one by its memory limit: 1.5 GB where there is plenty, 512 MB where there is little. Applies the next time Henge opens. If JIT stops turning on, or a Mac closes Henge during setup, choose a smaller one.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("macOS draws a frame for every refresh: 30 Hz leaves the most of the emulated CPU to apps, at the cost of choppier animation; 60 Hz is smoother. Faster disk writes order them without waiting for a full sync; a sudden power loss could lose the last ones. Quicker wake keeps an idle CPU watching for work for 50 µs, at some battery cost. Superblocks let translated code run past conditional branches. Changes apply the next time a Mac starts.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("In the background") {
                    Toggle("Keep the Mac running", isOn: $keepRunning)
                    if keepRunning { Toggle("Also use location", isOn: $keepRunningLocation) }
                    Text("The Mac goes on working while you use another app: Henge plays silence so iOS doesn't pause it. Its screen isn't drawn until you are back. This uses more battery, and iOS can still close Henge when memory is short, which turns the Mac off at once. If that happens, location is a second way to stay open; Henge doesn't keep or send it. Applies the next time a Mac starts.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("While a Mac runs") {
                    Toggle("Build mode", isOn: $buildMode)
                    Toggle("Slow down when hot", isOn: $autoCool)
                    Text("When the device is hot, the Mac's screen draws at 15 frames a second until it has cooled, and a Mac started then uses 3 CPUs at most. The CPUs of one that is already running stay as they are: macOS can't lose them safely.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("Live Activity", isOn: $liveActivity)
                    Toggle("Notifications", isOn: $notices)
                    Text("Build mode shows the Mac's screen at 8 frames a second and has macOS draw at 30 Hz, for long work such as compiling. The Live Activity needs Henge installed with its app extensions. Notifications come when the Mac turns off, the device gets hot or is almost full, or Henge is short of memory, if Henge isn't in front. Applies the next time a Mac starts; build mode can also be changed from the session's controls.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("Instant Resume") {
                    Toggle("Resume where you left off", isOn: $instantResume)
                    Text("When you leave Henge, the running Mac is saved to storage, and opening it again picks up where it was in a few seconds, even after iOS closes Henge. The save is about the size of the Mac's memory in use, compressed. With Keep the Mac running on, it goes on working instead, and is saved and paused once it has had nothing to do for 10 minutes, or before iOS closes Henge for want of memory. Update Henge only with the Mac shut down: a new version can't pick up an old save. Experimental.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("Mac Apps") {
                    Toggle("Mac apps without macOS", isOn: $macApps)
                    Text("Bring in a .dmg or an .app (the + button on Home) and run it inside Henge through its own translation layer, without starting a Mac. Programs without windows run today; apps with windows don't yet. Experimental.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(DeskAppearance.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text("System follows the \(Device.name)'s Light or Dark setting. Henge stays dark while a Mac is running.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("New versions") {
                    LabeledContent("Henge", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))")   // 1.1.0: the version that is installed
                    Toggle("Check once a day", isOn: $updateCheck)
                    Button(updates.checking ? "Checking…" : "Check now") { updates.check() }.disabled(updates.checking)
                    if let found = updates.build { Link(found.text, destination: found.url) }
                    if let found = updates.upstream { Link(found.text, destination: found.url) }
                    if let error = updates.lastError { Text(error).font(.footnote).foregroundStyle(.secondary) }
                    Button("Copy the SideStore source") { UIPasteboard.general.string = UpdateCheck.source }
                    Text("Asks GitHub about this build and the official Henge. Add the source in SideStore, Sources, to get new builds there.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("Log") {
                    ShareLink(item: HengeLog.logFileURL) { Label("Share henge.log", systemImage: "square.and.arrow.up") }
                    NavigationLink("Crash reports") { CrashReportsView() }
                }
                .listRowBackground(Desk.card)
            }
            .scrollContentBackground(.hidden)
            .background(Desk.page)
            .navigationTitle("Settings")
        }
    }
}
