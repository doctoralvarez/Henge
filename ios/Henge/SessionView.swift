// Fork doctoralvarez/Henge - version 1.1.0
// Changelog:
//  - 1.1.0 (2026-12-25 20:38 America/Mazatlan): Details shows the installed Henge version (About).
//  - 1.0.0 (2026-12-24 17:11 America/Mazatlan): scroll speed slider from 0.01x (was 0.1x).
import SwiftUI
import GameController

/// A running Mac. Upright, its screen sits above a trackpad; on its side the screen fills the device
/// and is its own trackpad. Zoomed in, the screen fills the device either way and follows the pointer.
/// A keyboard, trackpad or mouse attached to an iPad works throughout.
struct SessionView: View {
    let mac: VirtualMac
    let close: () -> Void

    @StateObject private var display = DisplayRouter()
    @State private var error: String?
    @State private var state: Int32 = 0
    @State private var bootAttempt = 0
    @State private var cpusOn: Int32 = 0
    @State private var userCode = false
    @State private var blocksPerSecond: Double = 0
    @State private var framesOut: UInt64 = 0
    @State private var framesIn: UInt64 = 0
    @State private var log: [String] = []
    @State private var started = Date()
    @State private var thermalState = ProcessInfo.processInfo.thermalState
    @State private var bootRAM: UInt64 = 0 /* what the Mac was started with, which a save is for */
    @AppStorage("henge.cpus") private var cpus = 4
    @AppStorage("henge.matchScreenColors") private var matchScreenColors = true
    @AppStorage("henge.display.brightness") private var screenBrightness = 1.0
    @AppStorage("henge.cursor.scale") private var cursorScale = Device.isPad ? 1 : 3
    @AppStorage("henge.cursor.sharp") private var sharpCursor = true
    @AppStorage(HardwareMouse.scrollSpeedKey) private var scrollSpeed = 0.3

    @State private var typing = false
    @State private var zoomed = false
    @State private var showDetails = false
    @State private var controlsHidden = false
    @State private var showRevealHint = false
    @State private var pointerRefused = false
    @AppStorage("henge.controls.hintsShown") private var revealHintsShown = 0
    @AppStorage(VolumeClicks.inputModeKey) private var inputMode = VolumeClicks.InputMode.touchscreen
    @AppStorage(VolumeClicks.modeKey) private var volumeMode = VolumeClicks.Mode.delayHold
    /// Once per install: macOS's moving wallpapers and aerial screen saver are video, decoded by the emulated
    /// CPUs (a phone ran about 30% faster with a still one).
    @AppStorage("henge.tips.stillWallpaperShown") private var stillWallpaperTipShown = false
    @State private var showWallpaperTip = false
    @State private var confirmStop = false
    @State private var showTools = false
    @State private var showCommands = false
    @State private var showPanel = false
    @State private var suspending = false
    @State private var bootCPUs = 0
    @State private var zoomCentre = CGPoint(x: 0.5, y: 0.5) // where the zoomed view is, 0...1 of the Mac's screen
    @State private var map: UIImage?
    @State private var zoomFollowing: Task<Void, Never>?
    @State private var helperRunning = false
    @ObservedObject private var paster = PasteToMac.shared
    @ObservedObject private var switcher = AppSwitcher.shared
    @ObservedObject private var toolbar = SessionToolbar.shared
    @ObservedObject private var monitor = MacMonitor.shared
    @State private var shown = CGSize(width: 0.5, height: 0.5) // how much of the Mac's screen the zoomed view shows
    @Environment(\.scenePhase) private var scenePhase


    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let full = CGSize(width: geo.size.width + insets.leading + insets.trailing,
                              height: geo.size.height + insets.top + insets.bottom)
            let landscape = full.width > full.height
            let layout = Layout(full: full, insets: insets, landscape: landscape, zoomed: zoomed, typing: typing, centre: zoomCentre, aspect: mac.aspect)
            ZStack(alignment: .topLeading) {
                (landscape || zoomed ? Color.black : Desk.page)
                // One view in every layout: it holds the layer the engine draws into.
                BootDisplay(display: display, role: .device)
                    .opacity(display.isExternal ? 0 : 1)
                    .overlay {
                        if display.isExternal && state != 2 {
                            VStack(spacing: 8) {
                                Image(systemName: "display").font(.largeTitle)
                                Text("Mac on external display").font(.headline)
                                Text("Use the trackpad, keyboard or a connected mouse.")
                                    .font(.subheadline)
                            }
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding()
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(width: layout.screen.width, height: layout.screen.height)
                    .clipShape(RoundedRectangle(cornerRadius: layout.fillsPhone ? 0 : 15, style: .continuous))
                    .overlay {
                        if !layout.fillsPhone {
                            RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.5)
                        }
                    }
                    .position(x: layout.screen.midX, y: layout.screen.midY)
                if state != 2 {
                    Trackpad()
                        .frame(width: layout.touch.width, height: layout.touch.height)
                        .position(x: layout.touch.midX, y: layout.touch.midY)
                    if inputMode == .volumeButtons && volumeMode == .intercept {
                        // The capture interaction must live in the SwiftUI hierarchy to receive
                        // the volume-button events; it passes touches through to the trackpad.
                        CaptureInteractionView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                    if !layout.fillsPhone {
                        uprightControls(layout)
                    } else {
                        floatingControls(layout)
                    }
                    if showPanel { commandPanel(full, insets) }
                    if let note = paster.note {
                        Text(note)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(maxWidth: min(full.width - 40, 520))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .deskGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .position(x: full.width / 2, y: noticeY(layout, top: insets.top) + 60)
                            .allowsHitTesting(false)
                    }
                    if pointerRefused && !showRevealHint {
                        Label("Make Henge full screen to use the trackpad or mouse as the Mac's", systemImage: "cursorarrow.rays")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .deskGlass(in: Capsule())
                            .position(x: full.width / 2, y: noticeY(layout, top: insets.top))
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                    if showRevealHint {
                        Label("Tap with four fingers to show the controls", systemImage: "hand.tap")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .deskGlass(in: Capsule())
                            .position(x: full.width / 2, y: noticeY(layout, top: insets.top))
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                    if showWallpaperTip && !showRevealHint && !pointerRefused {
                        Label("For more speed, give this Mac a still wallpaper and set its screen saver to Never in System Settings.", systemImage: "speedometer")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: min(full.width - 40, 520))
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .deskGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .position(x: full.width / 2, y: noticeY(layout, top: insets.top) + 16)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
                if state == 2 {
                    StoppedMacView(outcome: henge_vm_exit_outcome(), reason: String(cString: henge_vm_exit_reason()),
                                   start: { bootAttempt += 1 }, close: close)
                        .frame(width: min(layout.touch.width - 32, 360))
                        .position(x: layout.touch.midX, y: layout.fillsPhone ? layout.touch.midY : layout.pad.midY)
                }
                if let error { errorCard(error, layout) }
                KeyboardCatcher(active: $typing).frame(width: 0, height: 0)
            }
            .frame(width: full.width, height: full.height)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.25), value: zoomed)
            .animation(.easeInOut(duration: 0.25), value: typing)
            .animation(.easeInOut(duration: 0.25), value: controlsHidden)
            .animation(.easeInOut(duration: 0.25), value: showRevealHint)
            .animation(.easeInOut(duration: 0.25), value: showWallpaperTip)
            .onReceive(NotificationCenter.default.publisher(for: UIPointerLockState.didChangeNotification)) { _ in
                pointerRefused = PointerLock.refused
            }
            .onReceive(NotificationCenter.default.publisher(for: .GCMouseDidConnect)) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { pointerRefused = PointerLock.refused }
            }
            .onReceive(NotificationCenter.default.publisher(for: Trackpad.revealTap)) { _ in
                controlsHidden = false
                showRevealHint = false
            }
            .onAppear { shown = layout.shown }
            .onChange(of: layout.shown) { shown = $0 }
        }
        .statusBarHidden(zoomed || Device.isPad)
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showDetails) { details }
        .modifier(MacFileDrop(allowed: state == 1))
        .modifier(SessionSheets(tools: $showTools, commands: $showCommands, typeOnMac: typeAfterClosing))
        .confirmationDialog("Shut down \(mac.name)?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Shut Down macOS") { askToShutDown() }
            Button("Suspend") { suspend() }
            Button("Turn Off Now", role: .destructive) { finish() }
        } message: {
            Text("Shut Down macOS lets the Mac close its apps and save first. Suspend saves it as it is, to go on from there next time. Turn Off Now is like pulling its plug: anything not saved is lost, and apps you had closed may open again.")
        }
        .onChange(of: zoomed) { on in
            zoomFollowing?.cancel()
            zoomFollowing = on ? Task { await followPointer() } : nil
        }
        .onChange(of: pointerNeeded) { PointerLock.set(!$0) }
        .onChange(of: scenePhase) { phase in
            guard phase != .active else {
                display.refresh()
                InstantResume.cameBack(mac)
                return
            }
            AppSwitcher.shared.finish()
            HardwareKeys.releaseAll()
            HardwareMouse.shared.releaseButtons()
            VolumeClicks.shared.releaseButtons()
            if BackgroundKeeper.enabled { return } // the Mac keeps running
            if phase == .inactive { InstantResume.pause() }
            if phase == .background && bootRAM > 0 { InstantResume.suspend(mac, ramMB: bootRAM, cpus: bootCPUs) }
        }
        .onChange(of: showDetails) { showing in
            if showing { AppSwitcher.shared.finish(); HardwareKeys.releaseAll(); StickyKeys.shared.releaseAll() }
        }
        .onChange(of: showTools || showCommands) { showing in
            if showing { AppSwitcher.shared.finish(); HardwareKeys.releaseAll(); StickyKeys.shared.releaseAll() }
        }
        .onChange(of: confirmStop) { showing in
            if showing { AppSwitcher.shared.finish(); HardwareKeys.releaseAll(); StickyKeys.shared.releaseAll() }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            HardwareMouse.shared.start()
            BackgroundKeeper.shared.begin()
            VolumeClicks.shared.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            zoomFollowing?.cancel()
            AppSwitcher.shared.finish()
            StickyKeys.shared.releaseAll()
            HardwareKeys.releaseAll()
            HardwareMouse.shared.stop()
            BackgroundKeeper.shared.end()
            MacMonitor.shared.stopped(unexpected: false)
            VolumeClicks.shared.stop()
        }
        .modifier(ExternalMacDisplayModifier(presentation: MacPresentation(display: display, aspect: mac.aspect)))
        .task(id: bootAttempt) { await run() }
        .task { await Sharing.followMacClipboard() }
    }

    /// When there is something of the app's to point at, iPadOS gets its own pointer back.
    private var pointerNeeded: Bool { state == 2 || showDetails || showTools || showCommands || showPanel || confirmStop || error != nil }

    // MARK: Layout

    /// Where everything goes, in points from the device's top left corner.
    private struct Layout {
        let screen: CGRect
        let touch: CGRect     // what is a trackpad besides the pad itself
        let fillsPhone: Bool
        let toolsY: CGFloat
        let pad: CGRect
        let insets: EdgeInsets
        var barY: CGFloat?    // where the controls go in the space beside the screen, if it has room for them

        var shown: CGSize {
            CGSize(width: min(touch.width / max(screen.width, 1), 1), height: min(touch.height / max(screen.height, 1), 1))
        }

        init(full: CGSize, insets: EdgeInsets, landscape: Bool, zoomed: Bool, typing: Bool, centre: CGPoint, aspect: CGFloat) {
            self.insets = insets
            let big = full.height >= 600 // an iPad on its side, or a window on one
            if zoomed {
                // Upright, as tall as the device. On its side, bigger than it fits: a big screen needs less.
                let height = landscape ? full.height * (big ? 1.5 : 2) : max(full.height - insets.bottom, full.width / aspect)
                let width = height * aspect
                let x = min(0, max(full.width - width, full.width / 2 - centre.x * width))
                let y = min(0, max(full.height - height, full.height / 2 - centre.y * height))
                screen = CGRect(x: x, y: y, width: width, height: height)
                touch = CGRect(origin: .zero, size: full)
                fillsPhone = true
                toolsY = 0
                pad = .zero
            } else if landscape, big {
                // Room to keep the controls off the Mac's menu bar, and the Mac above the on-screen keyboard.
                let bar: CGFloat = 62
                let room = typing ? full.height - insets.bottom - insets.top - bar - 8 : full.height
                // An iPad keeps clear of its side insets; a big iPhone (iPhone Duo) fills edge to edge.
                let side = Device.isPad ? 2 * max(insets.leading, insets.trailing) : 0
                let height = max(min(room, (full.width - side) / aspect), 200)
                let width = height * aspect
                let y = typing ? insets.top + bar : (full.height - height) / 2
                screen = CGRect(x: (full.width - width) / 2, y: y, width: width, height: height)
                touch = CGRect(origin: .zero, size: full)
                fillsPhone = true
                toolsY = 0
                pad = .zero
                if y - insets.top >= 54 { barY = insets.top + (y - insets.top) / 2 }
            } else if landscape {
                // Edge to edge. Phones wider than the Mac fill the height with room to spare beside the
                // Dynamic Island; a squarer phone (iPhone Duo) fills all of it, island and corners included.
                let height = min(full.height, full.width / aspect)
                let width = height * aspect
                screen = CGRect(x: (full.width - width) / 2, y: (full.height - height) / 2, width: width, height: height)
                touch = CGRect(origin: .zero, size: full)
                fillsPhone = true
                toolsY = 0
                pad = .zero
            } else {
                let width = full.width - 16
                let height = width / aspect
                screen = CGRect(x: 8, y: insets.top + 6, width: width, height: height)
                touch = screen
                fillsPhone = false
                toolsY = screen.maxY + 10
                let top = typing ? screen.maxY + 8 : toolsY + 54 + 10
                let bottom = full.height - insets.bottom - (typing ? 8 : 0)
                pad = CGRect(x: 8, y: top, width: width, height: max(bottom - top, 60))
            }
        }
    }

    // MARK: Upright

    @ViewBuilder private func uprightControls(_ layout: Layout) -> some View {
        if !typing && !controlsHidden {
            barButtons(width: layout.pad.width - 24, upright: true)
            .padding(.horizontal, 12)
            .frame(width: layout.pad.width, height: 54)
            .background(Desk.card, in: Capsule())
            .overlay(Capsule().stroke(Desk.hairline, lineWidth: 0.5))
            .position(x: layout.pad.midX, y: layout.toolsY + 27)
            .transition(.opacity)
        }
        trackpadPanel(layout)
    }

    private func trackpadPanel(_ layout: Layout) -> some View {
        let compact = layout.pad.height < 260
        return VStack(spacing: 0) {
            ZStack {
                Trackpad()
                if compact {
                    Text("Trackpad").font(.system(size: 14)).foregroundStyle(Desk.faint).allowsHitTesting(false)
                } else {
                    VStack(spacing: 6) {
                        hint("Drag", "to move")
                        hint("Tap", "to click")
                        hint("Hold, then drag", "to grab")
                        hint("Two fingers", "to scroll")
                    }
                    .allowsHitTesting(false)
                }
            }
            Rectangle().fill(Desk.hairline).frame(height: 0.5)
            HStack(spacing: 0) {
                MouseButton(title: "Click", button: 0)
                Rectangle().fill(Desk.hairline).frame(width: 0.5)
                MouseButton(title: "Right-click", button: 1)
            }
            .frame(height: compact ? 50 : 70)
        }
        .background(Desk.card)
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(Desk.hairline, lineWidth: 0.5))
        .frame(width: layout.pad.width, height: layout.pad.height)
        .position(x: layout.pad.midX, y: layout.pad.midY)
    }

    private func hint(_ strong: String, _ rest: String) -> some View {
        (Text(L(strong)).foregroundColor(Desk.dim).fontWeight(.semibold) + Text(" " + L(rest)).foregroundColor(Desk.faint))
            .font(.system(size: 15))
    }

    private func barX(_ layout: Layout, width: CGFloat) -> CGFloat {
        switch toolbar.place {
        case .top, .bottom: return layout.touch.midX
        case .topLeading: return layout.insets.leading + 16 + width / 2
        case .topTrailing: return layout.touch.width - layout.insets.trailing - 16 - width / 2
        }
    }

    /// The buttons chosen in Settings. More of them than fit scroll.
    @ViewBuilder private func barButtons(width: CGFloat, upright: Bool) -> some View {
        let tint: Color = upright ? Desk.text : .white
        if CGFloat(toolbar.tools.count) * 44 <= width + 1 {
            HStack(spacing: 0) {
                ForEach(toolbar.tools) { barButton($0, tint: tint).frame(maxWidth: .infinity) }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) { ForEach(toolbar.tools) { barButton($0, tint: tint).frame(width: 44) } }
            }
        }
    }

    @ViewBuilder private func barButton(_ kind: SessionTool, tint: Color) -> some View {
        switch kind {
        case .hide: tool(kind.symbol, kind.title, tint: tint) { hideControls() }
        case .keyboard: tool(kind.symbol, kind.title, tint: tint) { typing.toggle() }
        case .paste: pasteTool(tint: tint)
        case .apps: switchTool(tint: tint)
        case .quit: quitTool(tint: tint)
        case .zoom: tool(zoomed ? "minus.magnifyingglass" : kind.symbol, zoomed ? L("Zoom out") : L("Zoom in"), tint: zoomed ? Desk.accentLight : tint) { zoomed.toggle() }
        case .build: tool(MacMonitor.buildMode ? "hammer.fill" : kind.symbol, kind.title, tint: MacMonitor.buildMode ? Desk.accentLight : tint) { monitor.setBuildMode(!MacMonitor.buildMode) }
        case .spotlight: tool(kind.symbol, kind.title, tint: tint) { switcher.shortcut([Keys.command], Keys.space) }
        case .missionControl: tool(kind.symbol, kind.title, tint: tint) { switcher.shortcut([Keys.control], Keys.up) }
        case .screenshot: tool(kind.symbol, kind.title, tint: tint) { switcher.shortcut([Keys.shift, Keys.command], Keys.five) }
        case .forceQuit: tool(kind.symbol, kind.title, tint: tint) { switcher.shortcut([Keys.option, Keys.command], Keys.escape) }
        case .commands: tool(kind.symbol, kind.title, tint: showPanel ? Desk.accentLight : tint) { toggleCommands() }
        case .tools: tool(kind.symbol, kind.title, tint: MacHelper.shared.runners.contains(where: \.busy) ? Desk.accentLight : tint) { showTools = true }
        case .details: tool(kind.symbol, kind.title, tint: tint) { showDetails = true }
        case .power: tool(kind.symbol, kind.title, tint: Desk.bad) { stopTapped() }
        }
    }

    private func pasteTool(tint: Color) -> some View {
        tool(paster.busy ? "ellipsis" : "doc.on.clipboard", L("Paste into the Mac"), tint: tint) { paster.paste() }
    }

    /// A tap is ⌘-Tab; holding the button offers the other ways to move around.
    private func switchTool(tint: Color) -> some View {
        Menu {
            Button("Previous App (⇧⌘⇥)") { switcher.next(back: true) }
            Button("Next Window of This App (⌘`)") { switcher.nextWindow() }
            Button("Next Tab (⌃⇥)") { switcher.nextTab() }
        } label: {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(switcher.open ? Desk.accentLight : tint)
                .frame(minWidth: 32, maxWidth: 44, minHeight: 44, maxHeight: 44)
                .contentShape(Rectangle())
        } primaryAction: {
            if !HardwareMouse.shared.ownsTap(on: "Switch apps") { switcher.next() }
        }
        .accessibilityLabel("Switch apps on the Mac")
    }

    /// A tap is ⌘-Q; holding the button offers closing only the window.
    private func quitTool(tint: Color) -> some View {
        Menu {
            Button("Close Window or Tab (⌘W)") { switcher.command("w") }
            Button("Quit App (⌘Q)") { switcher.command("q") }
        } label: {
            Image(systemName: "xmark.square")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(tint)
                .frame(minWidth: 32, maxWidth: 44, minHeight: 44, maxHeight: 44)
                .contentShape(Rectangle())
        } primaryAction: {
            if !HardwareMouse.shared.ownsTap(on: "Quit app") { switcher.command("q") }
        }
        .accessibilityLabel("Quit the app in front on the Mac")
    }

    /// Shows the saved commands, with a new Terminal window in front on the Mac to run them in.
    private func toggleCommands() {
        showPanel.toggle()
        if showPanel { Task { await CommandLibrary.shared.openTerminal() } }
    }

    /// Beside the right edge, under the controls; the Mac stays in use around it.
    private func commandPanel(_ full: CGSize, _ insets: EdgeInsets) -> some View {
        let width = min(full.width - 32, 300), height = min(full.height * 0.6, 84 + CGFloat(max(CommandLibrary.shared.all.count, 1)) * 62)
        return CommandPanel(edit: { showCommands = true }, close: { showPanel = false })
            .frame(width: width, height: height)
            .position(x: full.width - insets.trailing - 16 - width / 2, y: insets.top + 84 + height / 2)
            .transition(.opacity)
    }

    /// Where a notice goes at the top: under the controls when they are there, so it never covers them.
    private func noticeY(_ layout: Layout, top: CGFloat) -> CGFloat {
        guard layout.fillsPhone, !controlsHidden, toolbar.place != .bottom || typing else { return top + 40 }
        if let barY = layout.barY { return barY < layout.touch.midY ? max(barY + 60, top + 40) : top + 40 }
        return layout.touch.width > layout.touch.height || typing ? top + 94 : top + 40
    }

    /// Hides the session's controls; four fingers on the screen bring them back. The first few times say so.
    private func hideControls() {
        controlsHidden = true
        typing = false
        guard revealHintsShown < 3 else { return }
        revealHintsShown += 1
        showRevealHint = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { showRevealHint = false }
    }

    private func tool(_ symbol: String, _ label: String, tint: Color = Desk.text, action: @escaping () -> Void) -> some View {
        Button {
            // The controls are for fingers: a physical trackpad's click goes only to the Mac.
            if !HardwareMouse.shared.ownsTap(on: label) { action() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(tint)
                .frame(minWidth: 32, maxWidth: 44, minHeight: 44, maxHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    // MARK: Filling the phone

    @ViewBuilder private func floatingControls(_ layout: Layout) -> some View {
        let landscape = layout.touch.width > layout.touch.height
        let top = layout.insets.top + (landscape ? 8 : 6)
        let room = layout.touch.width - layout.insets.leading - layout.insets.trailing - 32
        // About what the buttons take; a bar that doesn't fit scrolls.
        let width = min(CGFloat(toolbar.tools.count) * 48 + 16, room)
        let x = barX(layout, width: width)
        let pill = barButtons(width: width - 16, upright: false)
            .padding(.horizontal, 8)
            .frame(width: width, height: 50)
            .deskGlass(in: Capsule())
        if controlsHidden {
            EmptyView()
        } else if toolbar.place == .bottom && !typing {
            pill.position(x: x, y: layout.touch.height - layout.insets.bottom - 34)
        } else if let barY = layout.barY {
            pill.position(x: x, y: barY)
        } else if landscape || typing {
            pill.position(x: x, y: top + 25)
        } else {
            pill.position(x: x, y: layout.touch.height - layout.insets.bottom - 34)
        }
        if zoomed { zoomMap(layout) }
    }

    /// The whole screen, small, with where the zoomed view is on it.
    private func zoomMap(_ layout: Layout) -> some View {
        let width: CGFloat = 112, height = width / mac.aspect
        let viewW = min(layout.touch.width / layout.screen.width, 1) * width
        let viewH = min(layout.touch.height / layout.screen.height, 1) * height
        let left = (-layout.screen.minX / layout.screen.width) * width
        let top = (-layout.screen.minY / layout.screen.height) * height
        return ZStack(alignment: .topLeading) {
            Color.black
            if let map { Image(uiImage: map).resizable() }
            RoundedRectangle(cornerRadius: 3).stroke(Color.white, lineWidth: 1.5)
                .frame(width: viewW, height: viewH)
                .offset(x: left, y: top)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(3)
        .deskGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .position(x: layout.touch.width - width / 2 - 15, y: layout.insets.top + height / 2 + 20)
        .allowsHitTesting(false)
    }

    /// Keeps the pointer in view: the view moves when the pointer nears its edge.
    private func followPointer() async {
        var tick = 0
        while !Task.isCancelled {
            var x: Int32 = 0, y: Int32 = 0
            if henge_vm_pointer(&x, &y) == 0 {
                moveZoom(toward: CGPoint(x: CGFloat(x) / CGFloat(mac.screen.width), y: CGFloat(y) / CGFloat(mac.screen.height)))
            }
            if tick % 60 == 0, let image = MacPreview.capture(width: 224, height: Int(224 / mac.aspect)) { map = UIImage(cgImage: image) }
            tick += 1
            try? await Task.sleep(nanoseconds: 33_000_000)
        }
    }

    private func moveZoom(toward p: CGPoint) {
        // How much of the screen the view shows, and a margin inside that.
        let shownX = shown.width, shownY = shown.height
        let reachX = shownX * 0.3, reachY = shownY * 0.3
        var c = zoomCentre
        if p.x < c.x - reachX { c.x = p.x + reachX } else if p.x > c.x + reachX { c.x = p.x - reachX }
        if p.y < c.y - reachY { c.y = p.y + reachY } else if p.y > c.y + reachY { c.y = p.y - reachY }
        c.x = min(max(c.x, shownX / 2), 1 - shownX / 2)
        c.y = min(max(c.y, shownY / 2), 1 - shownY / 2)
        guard c != zoomCentre else { return }
        withAnimation(.linear(duration: 0.08)) { zoomCentre = c }
    }

    // MARK: Status

    private func errorCard(_ text: String, _ layout: Layout) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("This Mac could not start").font(.system(size: 17, weight: .semibold))
            Text(text).font(.system(size: 14)).foregroundStyle(Desk.dim)
            Button("Close") { close() }.font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.accentLight)
        }
        .padding(18)
        .frame(width: min(layout.touch.width, 390) - 32, alignment: .leading)
        .background(Desk.raised, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .position(x: (layout.fillsPhone ? layout.touch.midX : layout.pad.midX), y: layout.fillsPhone ? layout.touch.midY : layout.pad.midY)
    }

    private var phase: String {
        switch state {
        case 0: return error == nil ? L("Starting…") : L("Not started")
        case 1: return userCode ? L("macOS is running") : L("Booting")
        case 3: return L("Finishing shutdown…")
        default: return L("Stopped (%@)", String(cString: henge_vm_exit_reason()))
        }
    }

    private var details: some View {
        NavigationStack {
            List {
                Section(phase) {
                    LabeledContent("CPUs on", value: "\(cpusOn)/\(bootCPUs > 0 ? bootCPUs : cpus)")
                    LabeledContent("Temperature", value: L(Self.thermalLabel(thermalState)))
                    LabeledContent("Translated blocks", value: String(format: "%.1f M/s", blocksPerSecond / 1e6))
                    LabeledContent("Network frames", value: L("%lld out, %lld in", Int(framesOut), Int(framesIn)))
                    LabeledContent("Up", value: "\(Int(Date().timeIntervalSince(started))) s")
                }
                Section("Display") {
                    Toggle("Color matching", isOn: $matchScreenColors)
                    LabeledContent("Brightness", value: "\(Int(screenBrightness * 100))%")
                    Slider(value: $screenBrightness, in: 0.4...1)
                    Text("Brightness dims only the Mac's screen.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Pointer") {
                    Picker("Size", selection: $cursorScale) {
                        Text("1×").tag(1)
                        Text("2×").tag(2)
                        Text("3×").tag(3)
                    }
                    .pickerStyle(.segmented)
                    Toggle("Sharp edges", isOn: $sharpCursor)
                    LabeledContent("Scroll speed", value: String(format: scrollSpeed < 0.1 ? "%.2f×" : "%.1f×", scrollSpeed))
                    Slider(value: $scrollSpeed, in: 0.01...1.5)
                    Text("The Mac supplies a small pointer image. Enlarging it can look blurry; 1× is the sharpest on an iPad. Scroll speed changes apply immediately.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("About") {
                    LabeledContent("Henge", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))")   // 1.1.0
                }
                Section("Build mode") {
                    Toggle("Build mode", isOn: Binding(get: { MacMonitor.buildMode }, set: { monitor.setBuildMode($0) }))
                    Text("For long work such as compiling: the Mac's screen is shown at 8 frames a second, and macOS draws at 30 Hz from its next start. The device stays cooler, and the processors are left to the work.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Sharing") {
                    LabeledContent("Clipboard and folder", value: helperRunning ? L("On") : L("Not set up"))
                    if !helperRunning {
                        Button("Type the Set Up Command") {
                            showDetails = false
                            Task {
                                try? await Task.sleep(nanoseconds: 600_000_000)
                                await Sharing.typeSetUpCommand()
                            }
                        }
                    }
                    if helperRunning {
                        LabeledContent("Pictures", value: henge_share_image_seen() >= 0 ? L("On") : L("Set up again to turn on"))
                        if henge_share_image_seen() < 0 {
                            Button("Type the Set Up Command") {
                                showDetails = false
                                Task {
                                    try? await Task.sleep(nanoseconds: 600_000_000)
                                    await Sharing.typeSetUpCommand()
                                }
                            }
                        }
                    }
                    Text(helperRunning
                         ? "Put files in Files, Henge, Shared to see them in the Henge folder in this Mac's home folder. What you copy on the Mac is copied here too, and the paste button pastes from here into the Mac."
                         : "Once for each Mac: open Terminal on the Mac, tap this, then press Return. When macOS asks about henge-agent and local networks, choose Allow. It types \(Sharing.setUpCommand) and needs the Mac's keyboard layout to be U.S.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Lighter macOS") {
                    Button("Type the Lighter macOS Command") {
                        showDetails = false
                        Task {
                            try? await Task.sleep(nanoseconds: 600_000_000)
                            await Keys.typeSlowly(Sharing.lightenCommand)
                        }
                    }
                    Button("Type the Undo Command") {
                        showDetails = false
                        Task {
                            try? await Task.sleep(nanoseconds: 600_000_000)
                            await Keys.typeSlowly(Sharing.unlightenCommand)
                        }
                    }
                    Text("Less drawing for the emulated CPUs: window and Dock animations, desktop widgets, the screen saver and a moving wallpaper go. Open Terminal on the Mac, tap the button and press Return, then log out and back in. Also turn on Reduce Motion and Reduce Transparency in the Mac's System Settings, Accessibility. Undo puts it back, apart from the wallpaper. Needs the Mac's keyboard layout to be U.S.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Log") {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(log.suffix(30).enumerated()), id: \.offset) { _, line in
                            Text(line).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: Running

    private static func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Hot — performance reduced"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    private func run() async {
        error = nil
        state = 0
        userCode = false
        cpusOn = 0
        blocksPerSecond = 0
        framesOut = 0
        framesIn = 0
        zoomed = false
        controlsHidden = false
        showRevealHint = false
        zoomCentre = CGPoint(x: 0.5, y: 0.5)
        map = nil
        showWallpaperTip = false
        while henge_vm_state() == 3 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard !Task.isCancelled else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        HardwareMouse.shared.start()
        let ram = GuestMemory.prepare(mac)
        HengeLog.log("session", "available memory \(henge_available_memory() >> 20) MB")
        guard ram >= 1024 else {
            error = L("There is not room for this Mac's memory: it needs a few GB of free storage.")
            return
        }
        var buffer = [CChar](repeating: 0, count: 256)
        JITBootstrap.releaseLingeringDebugger()
        Sharing.prepare()
        EngineTuning.apply()
        henge_vm_set_display(UInt32(mac.screen.width), UInt32(mac.screen.height))
        if mac.isRetina {
            henge_vm_set_display_mm(UInt32(Device.retinaMM.width), UInt32(Device.retinaMM.height))
        } else {
            henge_vm_set_display_mm(0, 0)
        }
        HengeLog.log("session", "screen \(mac.screen.width)x\(mac.screen.height) retina \(mac.isRetina)")
        // Read again, not from `mac`: it may have been turned off when this session's Mac last shut down.
        let updatingOS = Machines.shared.all.first { $0.id == mac.id }?.updatingOS
        henge_vm_set_as_installed(updatingOS == true ? 1 : 0)
        henge_vm_set_account_compat(AccountCompatibility.engineFlag)
        if mac.reportHostIdentity != true {
            henge_vm_set_hardware_identity(mac.resolvedChipName, mac.resolvedProductName, mac.resolvedModelID,
                                           mac.resolvedBoardID, mac.resolvedSerial, mac.resolvedMacAddress,
                                           mac.resolvedMLB)
        }
        if mac.reportHostIdentity == true {
            let modelID = Device.snappedModelIdentifier(forOS: mac.osName)
            henge_vm_set_identity(Device.chipName, Device.marketingName,
                                  mac.reportHostModelID == true ? modelID : nil)
            HengeLog.log("session", "About This Mac reports \(Device.marketingName) (model \(modelID))")
        } else {
            henge_vm_set_identity(nil, nil, nil)
        }
        var rc: Int32 = -1
        // A saved Mac goes on with what it was saved with.
        let saved = InstantResume.savedLaunch(of: mac)
        // Fewer CPUs while macOS updates: 27.2 panicked preparing 27.3 with six (a corrupt kernel list), and updated with three.
        var startCPUs = updatingOS == true ? min(cpus, VirtualMac.updatingCPUs) : cpus
        let heldBack = MacMonitor.coolsDown && MacMonitor.isHot() && startCPUs > MacMonitor.hotCPUs
        if heldBack { startCPUs = MacMonitor.hotCPUs }
        var launch = saved ?? (ramMB: ram, cpus: startCPUs)
        if let at = InstantResume.saved(for: mac, ramMB: launch.ramMB, cpus: launch.cpus) {
            HengeLog.log("resume", "picking up the Mac saved \(Int(Date().timeIntervalSince(at))) s ago")
            let t0 = Date()
            rc = henge_vm_resume(mac.rom.path, mac.disk.path, mac.aux.path, mac.ecid, mac.seed, launch.ramMB, Int32(launch.cpus),
                                 InstantResume.file(for: mac).path, InstantResume.ident(for: mac, ramMB: launch.ramMB, cpus: launch.cpus), &buffer, buffer.count)
            if rc == 0 {
                HengeLog.log("resume", String(format: "resumed in %.1f s", Date().timeIntervalSince(t0)))
            } else {
                HengeLog.log("resume", "could not resume (\(String(cString: buffer))); starting it from cold")
                buffer = [CChar](repeating: 0, count: 256)
            }
        }
        InstantResume.discard(for: mac) /* used or out of date: the disk moves on from here */
        if rc != 0 {
            launch = (ramMB: ram, cpus: startCPUs)
            rc = henge_vm_boot(mac.rom.path, mac.disk.path, mac.aux.path, mac.ecid, mac.seed, ram, Int32(startCPUs), &buffer, buffer.count)
        }
        if rc != 0 {
            error = String(cString: buffer)
            return
        }
        bootRAM = launch.ramMB
        bootCPUs = launch.cpus
        BackgroundRest.shared.begin(mac, ramMB: launch.ramMB, cpus: launch.cpus)
        started = Date()
        var used = mac
        used.lastUsed = started
        used.updatingOS = updatingOS
        Machines.shared.update(used)
        MacMonitor.shared.begin(used, started: started, cpus: launch.cpus, ramMB: Int(launch.ramMB))
        if updatingOS == true {
            HengeLog.log("session", "started to update macOS, as the model it was installed with, on \(launch.cpus) CPUs")
            paster.show(L("Ready to update macOS: System Settings, General, Software Update. Keep Henge open."))
        }
        if heldBack, launch.cpus == startCPUs {
            HengeLog.log("session", "hot: started on \(startCPUs) CPUs")
            if updatingOS != true { paster.show(L("The device is hot: this Mac started with %lld CPUs. The next start uses the usual number if it has cooled.", startCPUs)) }
        }
        var lastBlocks = henge_vm_blocks()
        var lastTime = Date()
        var lastGPUFrames = henge_vm_gpu_frames()
        var tick = 0
        while !Task.isCancelled {
            state = henge_vm_state()
            if state == 3 || state == 4 { /* starting, stopping, or paused while Henge is in the background */
                try? await Task.sleep(nanoseconds: 100_000_000)
                continue
            }
            cpusOn = henge_vm_cpus_on()
            userCode = userCode || henge_vm_guest_el0() != 0
            let now = Date(), blocks = henge_vm_blocks()
            blocksPerSecond = Double(blocks &- lastBlocks) / max(now.timeIntervalSince(lastTime), 0.001)
            lastBlocks = blocks
            lastTime = now
            framesOut = henge_vm_net_frames(1)
            framesIn = henge_vm_net_frames(0)
            helperRunning = Sharing.helperRunning
            log = Array(HengeLog.recentLines(200))
            let heat = ProcessInfo.processInfo.thermalState
            if heat.rawValue != thermalState.rawValue {
                thermalState = heat
                HengeLog.log("session", "thermal state: \(Self.thermalLabel(heat))")
            }
            if state == 2 {
                typing = false
                showDetails = false
                showTools = false
                showCommands = false
                showPanel = false
                confirmStop = false
                zoomFollowing?.cancel()
                AppSwitcher.shared.finish()
                StickyKeys.shared.releaseAll()
                HardwareKeys.releaseAll()
                HardwareMouse.shared.stop()
                UIApplication.shared.isIdleTimerDisabled = false
                let outcome = henge_vm_exit_outcome()
                if outcome == Int32(HENGE_VM_OUTCOME_SHUTDOWN.rawValue),
                   var now = Machines.shared.all.first(where: { $0.id == mac.id }), now.updatingOS == true {
                    now.updatingOS = nil
                    Machines.shared.update(now)
                    HengeLog.log("session", "shut down: no longer set to update macOS")
                }
                MacMonitor.shared.stopped(unexpected: ![HENGE_VM_OUTCOME_SHUTDOWN, HENGE_VM_OUTCOME_RESTART, HENGE_VM_OUTCOME_HOST_STOP].contains { Int32($0.rawValue) == outcome })
                HengeLog.log("session", "showing stopped Mac: \(String(cString: henge_vm_exit_reason()))")
                if henge_vm_exit_outcome() == Int32(HENGE_VM_OUTCOME_RESTART.rawValue) && henge_vm_can_start() != 0 {
                    bootAttempt += 1
                }
                break
            }
            MacMonitor.shared.tick(heat: heat)
            tick += 1
            if tick % 10 == 0 {
                let gpuFrames = henge_vm_gpu_frames()
                HengeLog.log("perf", "blocks/s \(String(format: "%.0f", blocksPerSecond)), GPU frames/10s \(gpuFrames &- lastGPUFrames), "
                             + "network tx \(framesOut), rx \(framesIn), dns \(henge_vm_dns(0)) answered \(henge_vm_dns(2)) unanswered, "
                             + "thermal \(Self.thermalLabel(heat))")
                lastGPUFrames = gpuFrames
                JITBootstrap.releaseLingeringDebugger()
            }
            if tick == 60 && !stillWallpaperTipShown { // about when the desktop is up after a login
                stillWallpaperTipShown = true
                showWallpaperTip = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { showWallpaperTip = false }
            }
            if tick % 30 == 0 { HengeLog.logFootprint("session") } // how close to the limit, for a memory kill leaves no crash report
            if tick % 60 == 0 { MacPreview.save(for: mac) }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func stopTapped() {
        if state == 1 { confirmStop = true } else { close() }
    }

    /// Asks the helper in macOS, which does what the Apple menu's Shut Down does; without it, or if it can't, the power key.
    private func askToShutDown() {
        AppSwitcher.shared.finish()
        StickyKeys.shared.releaseAll()
        let attempt = bootAttempt, helper = MacHelper.shared
        guard henge_share_ask_seen() >= 0, henge_share_ask_seen() < 40 else {
            Task { await pressPower() }
            return
        }
        helper.askToShutDown()
        paster.show(L("Asked macOS to shut down."))
        Task {
            var told = false
            let sent = Date()
            while henge_vm_state() == 1, bootAttempt == attempt {
                switch helper.shutdown {
                case .asked:
                    paster.show(L("macOS is closing its apps. If one asks to save, answer it there."))
                    return
                case .consent:
                    if !told {
                        told = true
                        paster.show(L("On the Mac, let henge-agent control loginwindow. It asks only once."))
                    }
                    if Date().timeIntervalSince(sent) > 90 { return }
                case .failed:
                    await pressPower()
                    return
                case .waiting:
                    if Date().timeIntervalSince(sent) > 10 { // it was heard from a moment ago, but doesn't answer
                        await pressPower()
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    /// The Mac's power button, which macOS doesn't always listen to, then Control and the keyboard's power key, which opens
    /// macOS's own Shut Down window. The keys are held for longer than a person would: an emulated Mac can be slow to look.
    private func pressPower() async {
        paster.show(L("Choose Shut Down in the Mac's window. If none opens, use the Apple menu, Shut Down."))
        henge_vm_mouse_move(1, 0) // a display that is off takes the first key for itself
        henge_vm_mouse_move(-1, 0)
        let heard = henge_vm_power_button(1) != 0
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = henge_vm_power_button(0)
        if heard {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard henge_vm_state() == 1 else { return }
        }
        henge_vm_key(Keys.control, 1)
        try? await Task.sleep(nanoseconds: 250_000_000)
        henge_vm_key(Keys.power, 1)
        try? await Task.sleep(nanoseconds: 500_000_000)
        henge_vm_key(Keys.power, 0)
        try? await Task.sleep(nanoseconds: 150_000_000)
        henge_vm_key(Keys.control, 0)
    }

    /// Writes the Mac out as it is and closes it; Resume on the Home screen goes on from there.
    private func suspend() {
        guard !suspending, state == 1, bootRAM > 0 else { return }
        suspending = true
        AppSwitcher.shared.finish()
        StickyKeys.shared.releaseAll()
        MacPreview.saveNow(for: mac)
        paster.show(L("Saving the Mac… keep Henge open."))
        Task {
            let problem = await InstantResume.save(mac, ramMB: bootRAM, cpus: bootCPUs, close: true)
            suspending = false
            if let problem { paster.show(L("The Mac could not be saved: %@", problem)) } else { close() }
        }
    }

    /// Text for the Mac's cursor from a sheet, which has to be out of the way first.
    private func typeAfterClosing(_ text: String) {
        showTools = false
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            await Keys.typeSlowly(text)
        }
    }

    private func finish() {
        if state == 1 || state == 4 {
            MacPreview.saveNow(for: mac)
            henge_vm_stop()
        }
        InstantResume.discard(for: mac) /* turned off: nothing to pick up */
        close()
    }
}

/// The session's smaller sheets, apart for the compiler's sake.
private struct SessionSheets: ViewModifier {
    @Binding var tools: Bool
    @Binding var commands: Bool
    let typeOnMac: (String) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $tools) { MacToolsView(typeOnMac: typeOnMac) }
            .sheet(isPresented: $commands) {
                NavigationStack { CommandLibraryView() }
            }
    }
}
