import ActivityKit
import Foundation
import UIKit
import UserNotifications

/// Watches the running Mac for the person: a notification when it needs them while Henge isn't in front, a Live Activity
/// with its state, and build mode, which trades the screen for a cooler device.
@MainActor
final class MacMonitor: ObservableObject {
    static let shared = MacMonitor()
    nonisolated static let noticesKey = "henge.notices"
    nonisolated static let activityKey = "henge.liveActivity"
    nonisolated static let buildKey = "henge.buildMode"
    nonisolated static var notices: Bool { UserDefaults.standard.object(forKey: noticesKey) as? Bool ?? true }
    nonisolated static var wantsActivity: Bool { UserDefaults.standard.object(forKey: activityKey) as? Bool ?? true }
    nonisolated static var buildMode: Bool { UserDefaults.standard.bool(forKey: buildKey) }

    private var activity: Activity<HengeActivityAttributes>?
    private var mac: VirtualMac?
    private var started = Date()
    private var phase = HengeActivityAttributes.ContentState.Phase.running
    private var free: Int64?
    private var lastUpdate = Date.distantPast
    private var warned: Set<String> = []
    private var ended = true
    /// Drawing less until the device has cooled.
    private var cooling = false
    nonisolated static let coolKey = "henge.autoCool"
    nonisolated static var coolsDown: Bool { UserDefaults.standard.object(forKey: coolKey) as? Bool ?? true }
    /// How many CPUs a Mac starts with on a hot device, at most. A running one's can't be taken away.
    nonisolated static let hotCPUs = 3
    nonisolated static func isHot(_ heat: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) -> Bool { heat == .serious || heat == .critical }

    /// The Mac is on.
    func begin(_ mac: VirtualMac, started: Date, cpus: Int, ramMB: Int) {
        self.mac = mac
        self.started = started
        CompanionLink.shared.begin() // fork 0.6.13: My Henge
        phase = .running
        free = nil
        warned = []
        ended = false
        lastUpdate = .distantPast
        cooling = false
        CrashReports.sessionBegan(mac, cpus: cpus, ramMB: ramMB)
        applyBuildMode()
        MacHelper.shared.begin(mac)
        if Self.notices {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        startActivity()
    }

    /// Once a second while it runs.
    func tick(heat: ProcessInfo.ThermalState) {
        guard let mac, !ended else { return }
        let away = UIApplication.shared.applicationState == .background
        let hot = Self.isHot(heat)
        let now: HengeActivityAttributes.ContentState.Phase = hot ? .hot : away ? .background : .running
        if hot {
            warn("heat", L("%@ is getting hot", Device.name), L("The Mac may slow down. Let it cool, or turn on build mode."))
        } else if heat == .nominal {
            warned.remove("heat")
        }
        let cool = Self.coolsDown && (hot || (cooling && heat != .nominal)) // until it is back to normal, not to and fro
        if cool != cooling {
            cooling = cool
            HengeLog.log("monitor", cool ? "hot: the screen draws less" : "cool again: the screen draws as usual")
            applyBuildMode()
        }
        let memory = henge_available_memory()
        BackgroundRest.shared.tick(away: away, memory: Int(memory))
        MacHelper.shared.tick(away: away)
        CompanionLink.shared.tick(mac: mac, away: away, heat: heat) // fork 0.6.13: My Henge, every 30 s or on a change
        if memory > 0, memory < 300 << 20 {
            warn("memory", L("Henge is short of memory"), L("iOS may close it, which turns the Mac off at once. Save your work."))
        }
        // Said again every minute, so the Live Activity can tell when Henge is gone.
        if now != phase || Date().timeIntervalSince(lastUpdate) >= 60 {
            phase = now
            lastUpdate = Date()
            let path = mac.disk.path
            Task {
                free = await Task.detached(priority: .utility) { MacDiskSpace.freeBytes(path: path) }.value ?? free
                let room = await Task.detached(priority: .utility) { () -> Int64 in
                    (try? Machines.inbox.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
                }.value
                guard !ended else { return }
                if room > 0, room < 5 << 30 {
                    warn("storage", L("%@ is almost full", Device.name), L("The Mac's disk needs room here to grow: with none left, macOS can fail or lose data. Free some, or shut the Mac down."))
                } else if room > 8 << 30 {
                    warned.remove("storage")
                }
                await push()
            }
        }
    }

    /// The Mac is off. `unexpected`: not because someone asked.
    func stopped(unexpected: Bool) {
        guard !ended else { return }
        ended = true
        CompanionLink.shared.stopped(mac: mac) // fork 0.6.13: My Henge shows it off at once
        if unexpected { CrashReports.stopped(why: "The Mac stopped by itself: \(String(cString: henge_vm_exit_reason()))") } else { CrashReports.sessionEnded() }
        BackgroundRest.shared.end()
        MacHelper.shared.end()
        henge_vm_set_frame_cap(0)
        if UIApplication.shared.applicationState != .active {
            notify("stopped", unexpected ? L("The Mac stopped unexpectedly") : L("The Mac shut down"), mac?.name ?? "")
        }
        phase = .stopped
        let last = activity, final = content()
        activity = nil
        Task { await last?.end(final, dismissalPolicy: .after(Date().addingTimeInterval(300))) }
    }

    // MARK: Build mode

    func setBuildMode(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.buildKey)
        objectWillChange.send()
        applyBuildMode()
        MacHelper.shared.buildModeChanged()
        PasteToMac.shared.show(on ? L("Build mode on: the screen draws less, to leave the device cooler.") : L("Build mode off."))
        Task { await push() }
    }

    private func applyBuildMode() { henge_vm_set_frame_cap(Self.buildMode ? 8 : cooling ? 15 : 0) }

    // MARK: Notifications

    /// Once until it is over, not once a second.
    private func warn(_ id: String, _ title: String, _ body: String) {
        guard warned.insert(id).inserted else { return }
        HengeLog.log("monitor", "\(id): available \(henge_available_memory() >> 20) MB")
        if UIApplication.shared.applicationState == .active { PasteToMac.shared.show(title + ". " + body) } else { notify(id, title, body) }
    }

    func notify(_ id: String, _ title: String, _ body: String) {
        guard Self.notices else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "henge." + id, content: content, trigger: nil))
    }

    /// In front, a few words over the Mac; otherwise a notification.
    func say(_ id: String, _ title: String, _ body: String) {
        if UIApplication.shared.applicationState == .active { PasteToMac.shared.show(title) } else { notify(id, title, body) }
    }

    // MARK: Live Activity

    /// Left by a Henge that iOS closed.
    nonisolated static func endLeftovers() {
        Task { for old in Activity<HengeActivityAttributes>.activities { await old.end(nil, dismissalPolicy: .immediate) } }
    }

    /// Some sideloaders leave extensions out; without this one there is nothing to draw the activity.
    private static let hasExtension: Bool = {
        guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
        return FileManager.default.fileExists(atPath: plugins.appendingPathComponent("HengeActivity.appex").path)
    }()

    private func content() -> ActivityContent<HengeActivityAttributes.ContentState> {
        ActivityContent(state: .init(phase: phase, freeBytes: free, buildMode: Self.buildMode), staleDate: Date().addingTimeInterval(180))
    }

    private func startActivity() {
        guard Self.wantsActivity, Self.hasExtension, let mac, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activity = try Activity.request(attributes: HengeActivityAttributes(name: mac.name, started: started), content: content())
        } catch {
            HengeLog.log("monitor", "no Live Activity: \(error.localizedDescription)")
        }
    }

    private func push() async { await activity?.update(content()) }
}
