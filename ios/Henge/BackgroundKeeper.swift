// Fork doctoralvarez/Henge - version 1.2.0
// Changelog:
//  - 1.2.0 (2026-12-28 20:05 America/Mazatlan): iOS killed Henge 0.6.11 two minutes into the background while the Mac
//    compiled (cpu_resource_fatal: 48 s of CPU in 59 s, the limit is 80 % of ONE core over 60 s). In the background the
//    Mac now runs in turns (BackgroundCPUBudget): it is paused whenever Henge has used its share (60 % of one core,
//    measured from the process's own CPU time) and runs on once a second of CPU has been earned back. Slower while
//    away, but iOS no longer closes it. Back in front it runs at full speed again. Needs proper testing.
//  - 1.1.0 (2026-12-24 15:59 America/Mazatlan): the GPU is let go as soon as Henge stops being active (Notification
//    Center, Control Center, an alert), not only in the background. Henge 0.6.6 closed while the iPad's Notification
//    Center came down: Metal was building a pipeline for the Mac's screen (os_unfair_lock corrupt). Needs proper testing.
import AVFAudio
import CoreLocation
import UIKit

/// Keeps the Mac running while another app is in front. iOS suspends an app in the background unless it is doing
/// something iOS lets go on there: Henge plays silence, mixed with whatever else plays, and can also follow the device's
/// rough location as a second reason (the location is thrown away). The GPU is off limits in the background, so the Mac
/// runs on without it until Henge is back (henge_vm_set_away).
@MainActor
final class BackgroundKeeper: NSObject, CLLocationManagerDelegate {
    static let shared = BackgroundKeeper()
    nonisolated static let key = "henge.keepRunning"
    nonisolated static let locationKey = "henge.keepRunning.location"
    nonisolated static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    private var player: AVAudioPlayer?
    private var location: CLLocationManager?
    private var observers: [NSObjectProtocol] = []
    private var watching: Task<Void, Never>?
    private var away = false
    private var leftAt = Date()

    /// A session is on screen.
    func begin() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in MainActor.assumeIsolated { act(note) } })
        }
        on(UIApplication.didEnterBackgroundNotification) { [weak self] _ in self?.left() }
        // Notification Center or Control Center over Henge: no GPU work until it is active again
        on(UIApplication.willResignActiveNotification) { [weak self] _ in self?.left() }
        on(UIApplication.willEnterForegroundNotification) { [weak self] _ in
            // The GPU is Henge's again once it is really in front.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if UIApplication.shared.applicationState != .background { self?.back() }
            }
        }
        on(UIApplication.didBecomeActiveNotification) { [weak self] _ in self?.back() }
        on(AVAudioSession.interruptionNotification) { [weak self] note in
            // A call or another app's sound stopped ours: start again as soon as it is over.
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            if AVAudioSession.InterruptionType(rawValue: raw) == .ended { self?.play() }
        }
        on(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in
            self?.player = nil
            self?.play()
        }
        guard Self.enabled else { return }
        play()
        followLocation()
    }

    func end() {
        BackgroundCPUBudget.shared.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        watching?.cancel()
        watching = nil
        player?.stop()
        player = nil
        location?.stopUpdatingLocation()
        location = nil
        away = false
    }

    // MARK: Leaving and coming back

    private func left() {
        guard Self.enabled, !away, henge_vm_state() == 1 else { return }
        play()
        away = true
        leftAt = Date()
        // iOS lets the GPU finish until this returns, so wait for it here, but never for long.
        let done = DispatchSemaphore(value: 0)
        InstantResume.queue.async {
            Self.setAway(true)
            done.signal()
        }
        if done.wait(timeout: .now() + 4) == .timedOut { HengeLog.log("background", "the Mac took long to let go of the GPU") }
        BackgroundCPUBudget.shared.start()
        watching = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if Task.isCancelled { return }
                if self?.player?.isPlaying != true { self?.play() }
            }
        }
    }

    private func back() {
        guard away else { return }
        away = false
        watching?.cancel()
        watching = nil
        HengeLog.log("background", "back after \(Int(Date().timeIntervalSince(leftAt))) s")
        BackgroundCPUBudget.shared.stop()
        play()
        InstantResume.queue.async { Self.setAway(false) } // runs it on too, if it was resting
    }

    /// Keeps Henge awake for a long job with no Mac running, in the same way.
    func hold() { play() }
    func letGo() {
        guard observers.isEmpty else { return } // a session needs it
        player?.stop()
        player = nil
    }

    /// The Mac was saved and paused in the background: nothing keeps Henge awake any more.
    func rest() {
        BackgroundCPUBudget.shared.stop()
        guard away else { return }
        watching?.cancel()
        watching = nil
        player?.pause()
    }

    nonisolated private static func setAway(_ away: Bool) {
        var buffer = [CChar](repeating: 0, count: 256)
        let t0 = Date()
        let ok = henge_vm_set_away(away ? 1 : 0, &buffer, buffer.count) == 0
        let took = String(format: "%.2f", Date().timeIntervalSince(t0))
        HengeLog.log("background", ok ? "the Mac runs on \(away ? "without" : "with") the GPU (\(took) s)" : "not done: \(String(cString: buffer))")
    }

    // MARK: What iOS lets go on

    private func play() {
        guard Self.enabled else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            if player == nil {
                player = try AVAudioPlayer(data: Self.silence)
                player?.numberOfLoops = -1
            }
            if player?.play() != true { HengeLog.log("background", "iOS did not start the silent sound") }
        } catch {
            HengeLog.log("background", "no silent sound: \(error.localizedDescription)")
        }
    }

    /// Two seconds of silence, as a WAV file: 8 kHz, 16 bits, one channel.
    private static let silence: Data = {
        let rate: UInt32 = 8000, bytes: UInt32 = rate * 2 * 2
        var d = Data()
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put32(36 + bytes); d.append(contentsOf: Array("WAVEfmt ".utf8))
        put32(16); put16(1); put16(1); put32(rate); put32(rate * 2); put16(2); put16(16)
        d.append(contentsOf: Array("data".utf8)); put32(bytes)
        d.append(Data(count: Int(bytes)))
        return d
    }()

    /// Asked for while Henge is in front, which is when iOS lets it start.
    private func followLocation() {
        guard UserDefaults.standard.bool(forKey: Self.locationKey) else { return }
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        guard modes.contains("location") else { return } // allowsBackgroundLocationUpdates would crash without it
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        location = manager
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways { manager.startUpdatingLocation() }
    }
}


/// iOS kills an app in the background that uses more than 80 % of one core over 60 s (cpu_resource_fatal). The Mac,
/// on several cores, uses that up in seconds, so while Henge is away it runs in turns: a token bucket fills at `rate`
/// (cores) and the process's own CPU time empties it; the Mac is paused when it is empty and runs on once `burst`
/// seconds of CPU are back. Over any 60 s that is at most rate x 60 + capacity seconds of CPU (39 s of the 48 allowed).
final class BackgroundCPUBudget {
    static let shared = BackgroundCPUBudget()
    private let rate = 0.6        // cores, under iOS's 0.8
    private let capacity = 3.0    // seconds of CPU at most saved up
    private let burst = 1.0       // seconds of CPU earned back before it runs on
    private let queue = DispatchQueue(label: "henge.background-cpu")
    private var timer: DispatchSourceTimer?
    private var tokens = 0.0
    private var lastCPU = 0.0
    private var lastWall = 0.0
    private var pausedByUs = false
    private var reportAt = 0.0
    private var ranFor = 0.0, pausedFor = 0.0, cpuSinceReport = 0.0

    private static func processCPU() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
    }

    func start() {
        guard BackgroundKeeper.enabled else { return }
        queue.async { [self] in
            guard timer == nil else { return }
            tokens = 0
            lastCPU = Self.processCPU()
            lastWall = CACurrentMediaTime()
            reportAt = lastWall + 30
            ranFor = 0; pausedFor = 0; cpuSinceReport = 0
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(10))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
            HengeLog.log("background", "CPU budget on: the Mac runs in turns, at most \(Int(rate * 100)) % of one core")
        }
    }

    /// Synchronous, so a save that follows never finds the Mac being run on under it
    func stop() {
        queue.sync { [self] in
            guard let t = timer else { return }
            t.cancel()
            timer = nil
            if pausedByUs { resume() }
            HengeLog.log("background", "CPU budget off: the Mac runs at full speed")
        }
    }

    private func tick() {
        let now = CACurrentMediaTime(), cpu = Self.processCPU()
        let dt = now - lastWall, used = cpu - lastCPU
        lastWall = now; lastCPU = cpu
        tokens = min(capacity, tokens + rate * dt - used)
        cpuSinceReport += used
        if pausedByUs { pausedFor += dt } else { ranFor += dt }
        if henge_vm_state() == 1, !pausedByUs, tokens <= 0 {
            pause()
        } else if pausedByUs, tokens >= burst {
            resume()
        } else if pausedByUs, henge_vm_state() != 4 {
            pausedByUs = false // someone else ran it on, or it stopped
        }
        if now >= reportAt {
            let span = max(0.001, ranFor + pausedFor)
            HengeLog.log("background", String(format: "CPU budget: %.0f %% of one core, the Mac ran %.0f %% of the time", cpuSinceReport / span * 100, ranFor / span * 100))
            reportAt = now + 30; ranFor = 0; pausedFor = 0; cpuSinceReport = 0
        }
    }

    private func pause() {
        var buffer = [CChar](repeating: 0, count: 128)
        if henge_vm_pause(&buffer, buffer.count) == 0 { pausedByUs = true }
    }

    private func resume() {
        pausedByUs = false
        if henge_vm_state() == 4 { _ = henge_vm_continue() }
    }
}
