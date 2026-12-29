import Foundation
import UIKit

/// Instant resume: when Henge leaves the foreground the running Mac is stopped where it is and written to storage,
/// so opening it again picks up there in a few seconds, even if iOS closed Henge in between. Coming straight back
/// just lets it run on. With "Keep the Mac running" on, it runs on in the background instead, and is saved there only once
/// it has nothing to do or memory runs short (restIfIdle). Suspend, in a session, saves it and closes it. The engine keeps a saved Mac only for its disk exactly as it was (host/snapshot.c) and uses a
/// file once; this side decides when to save, and says which build and settings a file belongs to.
enum InstantResume {
    static let key = "henge.instantResume"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: key) }

    /// Saving and running on take turns on one queue, never on the main thread: a save takes a few seconds.
    /// BackgroundKeeper's stops take turns on it too.
    static let queue = DispatchQueue(label: "henge.instant-resume", qos: .userInitiated)

    static func file(for mac: VirtualMac) -> URL { mac.directory.appendingPathComponent("resume.hsnap") }

    /// What a saved Mac is for: this build of Henge (a restored machine must meet the code that saved it), the Mac,
    /// and what it was started with. The engine adds the disk's own identity.
    static func ident(for mac: VirtualMac, ramMB: UInt64, cpus: Int) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let commit = info["HengeBuildCommit"] as? String ?? "unstamped"
        let stamp = info["HengeBuildDate"] as? String ?? "?"
        return "Henge \(version) (\(build)) \(commit) \(stamp) mac \(mac.id.uuidString) ram \(ramMB) cpus \(cpus) "
            + "screen \(mac.screen.width)x\(mac.screen.height) retina \(mac.isRetina)"
    }

    /// A whole saved Mac for these settings, and when it was saved.
    static func saved(for mac: VirtualMac, ramMB: UInt64, cpus: Int) -> Date? {
        var at: Int64 = 0
        guard henge_vm_saved_ok(file(for: mac).path, ident(for: mac, ramMB: ramMB, cpus: cpus), nil, &at) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(at))
    }

    /// What a saved Mac was running with. A start has to use the same, whatever the settings say by then, or it would not be
    /// picked up and what was open in it would be lost.
    private static func launchKey(_ mac: VirtualMac) -> String { "henge.resume.launch.\(mac.id)" }
    static func noteLaunch(of mac: VirtualMac, ramMB: UInt64, cpus: Int) {
        UserDefaults.standard.set([Int(ramMB), cpus], forKey: launchKey(mac))
    }
    static func savedLaunch(of mac: VirtualMac) -> (ramMB: UInt64, cpus: Int)? {
        guard hasSave(for: mac), let values = UserDefaults.standard.array(forKey: launchKey(mac)) as? [Int], values.count == 2,
              values[0] > 0, values[1] > 0, saved(for: mac, ramMB: UInt64(values[0]), cpus: values[1]) != nil else { return nil }
        return (UInt64(values[0]), values[1])
    }

    /// Whether a file is there at all (the Home screen's hint; the start checks it properly).
    static func hasSave(for mac: VirtualMac) -> Bool { FileManager.default.fileExists(atPath: file(for: mac).path) }

    /// The file, and a half-written one from a save iOS cut short (the engine writes beside it, then renames).
    static func discard(for mac: VirtualMac) {
        try? FileManager.default.removeItem(at: file(for: mac))
        try? FileManager.default.removeItem(at: mac.directory.appendingPathComponent("resume.hsnap.part"))
    }

    /// Henge stopped being active (the app switcher, a call, Control Center, going home): stop the Mac where it is
    /// while the GPU is still Henge's, so what only the GPU holds goes back into the Mac's memory.
    static func pause() {
        guard enabled, henge_vm_state() == 1 else { return }
        queue.async {
            var buffer = [CChar](repeating: 0, count: 256)
            if henge_vm_pause(&buffer, buffer.count) != 0 { HengeLog.log("resume", "not paused: \(String(cString: buffer))") }
        }
    }

    /// Henge is in the background: write the paused Mac out, in case iOS closes Henge. It stays paused.
    static func suspend(_ mac: VirtualMac, ramMB: UInt64, cpus: Int) {
        guard enabled, henge_vm_state() == 1 || henge_vm_state() == 4 else { return }
        let path = file(for: mac).path, id = ident(for: mac, ramMB: ramMB, cpus: cpus)
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "Henge save") {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        queue.async {
            let t0 = Date()
            var buffer = [CChar](repeating: 0, count: 256)
            /* Paused already, unless Henge went straight to the background. */
            var rc = henge_vm_state() == 4 ? 0 : henge_vm_pause(&buffer, buffer.count)
            if rc == 0 { rc = henge_vm_save(path, id, &buffer, buffer.count) }
            let took = String(format: "%.1f", Date().timeIntervalSince(t0))
            if rc == 0 {
                noteLaunch(of: mac, ramMB: ramMB, cpus: cpus)
                let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
                HengeLog.log("resume", "saved the Mac in \(took) s (\(ByteText.string(UInt64(max(bytes, 0)))))")
            } else {
                HengeLog.log("resume", "not saved after \(took) s: \(String(cString: buffer))")
            }
            DispatchQueue.main.async {
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
                task = .invalid
            }
        }
    }

    /// Back in the foreground before iOS closed Henge (or active again after a moment inactive): the saved file, if
    /// any, is out of date the moment the Mac runs on.
    static func cameBack(_ mac: VirtualMac) {
        queue.async {
            guard henge_vm_state() == 4 else { return }
            discard(for: mac)
            HengeLog.log("resume", henge_vm_continue() == 0 ? "back: the Mac runs on" : "back: the Mac could not run on")
        }
    }

    // MARK: Suspend, and resting in the background

    /// Pauses the Mac and writes it out, in order. Nil if that worked, or why not; the Mac is then as it was before.
    /// `close`: turns it off here once it is saved, so the next start picks it up.
    static func save(_ mac: VirtualMac, ramMB: UInt64, cpus: Int, close: Bool) async -> String? {
        let path = file(for: mac).path, id = ident(for: mac, ramMB: ramMB, cpus: cpus)
        return await withCheckedContinuation { done in
            queue.async {
                var buffer = [CChar](repeating: 0, count: 256)
                let t0 = Date(), wasPaused = henge_vm_state() == 4
                var rc = wasPaused ? 0 : henge_vm_pause(&buffer, buffer.count)
                if rc == 0 {
                    rc = henge_vm_save(path, id, &buffer, buffer.count)
                    if rc != 0, !wasPaused { _ = henge_vm_continue() }
                }
                let took = String(format: "%.1f", Date().timeIntervalSince(t0))
                guard rc == 0 else {
                    let why = String(cString: buffer)
                    HengeLog.log("resume", "not saved after \(took) s: \(why)")
                    done.resume(returning: why)
                    return
                }
                noteLaunch(of: mac, ramMB: ramMB, cpus: cpus)
                HengeLog.log("resume", "saved the Mac in \(took) s\(close ? ", and closed it" : "")")
                if close { henge_vm_stop() }
                done.resume(returning: nil)
            }
        }
    }
}

/// While Henge is in the background with the Mac running on: saves and pauses it once it has had nothing to do for a while,
/// or before iOS closes Henge for want of memory. Only with Instant Resume on.
@MainActor
final class BackgroundRest {
    static let shared = BackgroundRest()
    private static let idleFor: TimeInterval = 600
    private var session: (mac: VirtualMac, ramMB: UInt64, cpus: Int)?
    private var busyAt = Date()
    private var saving = false
    private var failed = false
    private var rested: VirtualMac?

    func begin(_ mac: VirtualMac, ramMB: UInt64, cpus: Int) {
        session = (mac, ramMB, cpus)
        busyAt = Date()
        saving = false
        failed = false
    }

    func end() { session = nil }

    /// Once a second while the Mac runs.
    func tick(away: Bool, memory: Int) {
        guard away else {
            busyAt = Date()
            failed = false
            if let mac = rested { // it runs on, so what was saved is out of date
                rested = nil
                InstantResume.queue.async { InstantResume.discard(for: mac) }
            }
            return
        }
        guard InstantResume.enabled, let session, !saving, !failed, rested == nil else { return }
        let helper = MacHelper.shared
        // Without the helper there is no telling what it is doing, so only memory counts.
        if !helper.reachable || helper.isWorking || MacMonitor.buildMode { busyAt = Date() }
        let short = memory > 0 && memory < 200 << 20
        guard short || Date().timeIntervalSince(busyAt) >= Self.idleFor else { return }
        saving = true
        BackgroundCPUBudget.shared.stop() // the save pauses the Mac itself; no turns under it (fork 0.6.12)
        HengeLog.log("resume", short ? "memory is short in the background: saving the Mac" : "the Mac is idle in the background: saving it")
        Task {
            let problem = await InstantResume.save(session.mac, ramMB: session.ramMB, cpus: session.cpus, close: false)
            saving = false
            if problem != nil { failed = true; return } // it runs on; try again after the next time Henge is in front
            rested = session.mac
            BackgroundKeeper.shared.rest()
            MacMonitor.shared.notify("rest", L("The Mac is saved and paused"), L("It goes on where it was when you open Henge."))
        }
    }
}
