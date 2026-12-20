import Foundation
import SwiftUI

/// What the helper inside macOS (tools/henge-agent.m) says about the Mac and does when asked: GitHub's runners, shutting
/// down, cleaning up after Xcode, pausing Spotlight. It knows a few fixed requests; Henge can't run anything else there.
@MainActor
final class MacHelper: ObservableObject {
    static let shared = MacHelper()

    struct Runner: Codable, Equatable, Identifiable {
        var name: String
        var busy: Bool
        var job: String?
        var step: String?
        var result: String?
        var id: String { name }
    }

    private struct Report: Codable {
        struct Item: Codable { var id: String; var bytes: Int64 }
        var kind: String
        var cpu: Int?
        var runners: [Runner]?
        var spotlight: String?
        var state: String?
        var code: Int?
        var items: [Item]?
        var freed: Int64?
    }

    enum ShutdownAnswer { case waiting, consent, asked, failed }

    /// What Xcode leaves behind, as the helper names it. The order on screen.
    struct Leftover: Identifiable { let id: String, title: String, note: String }
    static let leftovers: [Leftover] = [
        ("derived", "Build products (DerivedData)", "Made again by the next build, which takes longer."),
        ("support", "Device support files", "Made again when you connect a device."),
        ("caches", "Xcode's caches", ""),
        ("simcaches", "Simulator caches", ""),
        ("simulators", "Simulators without their iOS", "The ones whose iOS version is no longer installed."),
    ].map { Leftover(id: $0.0, title: $0.1, note: $0.2) }

    @Published private(set) var runners: [Runner] = []
    @Published private(set) var cpu: Int?
    @Published private(set) var spotlight: String?
    @Published private(set) var sizes: [String: Int64]?
    @Published private(set) var freed: Int64?
    @Published private(set) var cleaning = false
    @Published private(set) var reachable = false // as seen a moment ago, for the screen
    private(set) var shutdown = ShutdownAnswer.waiting

    static let spotlightKey = "henge.buildMode.spotlight"
    static let spotlightCommand = "curl -s http://10.0.2.4/.henge/spotlight | sh"
    private static var pausesSpotlight: Bool { UserDefaults.standard.object(forKey: spotlightKey) as? Bool ?? true }

    private var mac: VirtualMac?
    private var spotlightAskedAt = Date.distantPast
    private var toldDenied = false
    private var toldGraphics: Set<String> = []
    private var wasAway = false
    private var beganAt = Date()
    private static func knownKey(_ mac: UUID) -> String { "henge.helper.known.\(mac)" }

    /// The helper has been set up on this Mac, but nothing has been heard of it since the Mac was started: it comes up some
    /// time after the desktop does. Not for ever, in case it was removed.
    @Published private(set) var starting = false
    private var isStarting: Bool {
        guard let mac, henge_share_agent_seen() < 0, henge_share_ask_seen() < 0, Date().timeIntervalSince(beganAt) < 600 else { return false }
        return UserDefaults.standard.bool(forKey: Self.knownKey(mac.id)) || UserDefaults.standard.bool(forKey: PasteToMac.helperKnownKey)
    }
    private var terminalReady: Bool?
    private var cleanAskedAt = Date.distantPast

    /// Whether the Mac is doing something worth keeping the device awake for.
    var isWorking: Bool { runners.contains(where: \.busy) || (cpu ?? 100) >= 20 }

    func begin(_ mac: VirtualMac) {
        self.mac = mac
        beganAt = Date()
        runners = []
        cpu = nil
        spotlight = nil
        sizes = nil
        freed = nil
        cleaning = false
        toldDenied = false
        spotlightAskedAt = .distantPast
        while let old = henge_share_take_report() { free(old) }
    }

    func end() {
        mac = nil
        runners = []
        reachable = false
        cleaning = false
    }

    // MARK: Asking

    func ask(_ what: String) { henge_share_ask(what) }

    func askToShutDown() {
        shutdown = .waiting
        ask("shutdown")
    }

    /// Brings the Mac's Terminal to the front, in a new window if asked. True once what is typed goes there.
    func terminal(new: Bool) async -> Bool {
        if isStarting {
            PasteToMac.shared.show(L("The Mac is still starting. Terminal will open as soon as it is ready."))
            while isStarting, henge_vm_state() == 1, !Task.isCancelled { try? await Task.sleep(nanoseconds: 500_000_000) }
        }
        guard henge_share_ask_seen() >= 0, henge_share_ask_seen() < 40 else { return false }
        terminalReady = nil
        ask(new ? "terminal new" : "terminal front")
        for _ in 0..<300 { // a slow Mac takes a while to open it the first time
            listen(away: false)
            if let terminalReady { return terminalReady }
            try? await Task.sleep(nanoseconds: 100_000_000)
            if henge_vm_state() != 1 { return false }
        }
        return false
    }

    func scanXcode() {
        sizes = nil
        freed = nil
        ask("xcode scan")
    }

    func cleanXcode(_ ids: [String]) {
        guard !ids.isEmpty, !cleaning else { return }
        cleaning = true
        cleanAskedAt = Date()
        freed = nil
        ask("xcode clean " + ids.joined(separator: ","))
    }

    // MARK: Listening

    /// Once a second while the Mac runs.
    func tick(away: Bool) {
        let seen = henge_share_ask_seen(), now = seen >= 0 && seen < 40
        if reachable != now {
            reachable = now
            if now, let mac { UserDefaults.standard.set(true, forKey: Self.knownKey(mac.id)) }
        }
        if starting != isStarting { starting = isStarting }
        listen(away: away)
        if cleaning, Date().timeIntervalSince(cleanAskedAt) > 1800 { cleaning = false } // the helper went away in the middle
        if away, !wasAway { warnAboutGraphics() }
        wasAway = away
        if reachable { keepSpotlightInStep() }
    }

    private func listen(away: Bool) {
        while let text = henge_share_take_report() {
            let data = Data(bytes: text, count: strlen(text))
            free(text)
            if let report = try? JSONDecoder().decode(Report.self, from: data) { take(report, away: away) }
        }
    }

    private func take(_ report: Report, away: Bool) {
        switch report.kind {
        case "status":
            cpu = report.cpu.flatMap { $0 >= 0 ? min($0, 100) : nil }
            let new = report.runners ?? []
            for runner in new where !runner.busy {
                if let before = runners.first(where: { $0.name == runner.name }), before.busy { finished(before, result: runner.result) }
            }
            if new != runners { runners = new }
            if let state = report.spotlight { spotlightIs(state) }
        case "shutdown":
            shutdown = report.state == "asked" ? .asked : report.state == "consent" ? .consent : .failed
            HengeLog.log("helper", "shutdown: \(report.state ?? "?") (\(report.code ?? 0))")
        case "terminal": terminalReady = report.state == "ready"
        case "xcode":
            sizes = Dictionary((report.items ?? []).map { ($0.id, $0.bytes) }, uniquingKeysWith: { $1 })
            if report.freed != nil { cleaning = false }
            freed = report.freed
        default: break
        }
    }

    // MARK: Runners

    private func finished(_ runner: Runner, result: String?) {
        let job = runner.job ?? runner.name
        let title: String
        switch result?.lowercased() {
        case "succeeded": title = L("“%@” finished", job)
        case "failed": title = L("“%@” failed", job)
        case "canceled", "cancelled": title = L("“%@” was cancelled", job)
        default: title = L("“%@” is over", job)
        }
        HengeLog.log("helper", "\(runner.name): \(job): \(result ?? "no result")")
        MacMonitor.shared.say("runner." + runner.name, title, runner.name)
    }

    /// Henge left the foreground with a job going. The Mac has no GPU until it is back, and Xcode then draws an app's icon
    /// blank without an error (seen with Henge's own, 2026-12-18).
    private func warnAboutGraphics() {
        guard let runner = runners.first(where: \.busy), toldGraphics.insert(runner.name + (runner.job ?? "")).inserted else { return }
        MacMonitor.shared.notify("graphics", L("The Mac is still working on “%@”", runner.job ?? runner.name),
                                 L("It has no graphics while Henge is in the background, so an app's icon can come out blank. Open Henge again for the last steps."))
    }

    // MARK: Spotlight

    private var pausedKey: String { "henge.spotlight.paused.\(mac?.id.uuidString ?? "")" }
    /// Henge turned it off on this Mac, so Henge turns it on again.
    private var pausedByHenge: Bool {
        get { UserDefaults.standard.bool(forKey: pausedKey) }
        set { UserDefaults.standard.set(newValue, forKey: pausedKey) }
    }

    private func keepSpotlightInStep() {
        guard mac != nil, Date().timeIntervalSince(spotlightAskedAt) > 60 else { return }
        let wanted = MacMonitor.buildMode && Self.pausesSpotlight
        if wanted, spotlight != "off", spotlight != "already", spotlight != "denied" {
            spotlightAskedAt = Date()
            ask("spotlight off")
        } else if !wanted, pausedByHenge {
            spotlightAskedAt = Date()
            ask("spotlight on")
        }
    }

    /// Build mode was just changed: don't wait for the next turn.
    func buildModeChanged() {
        spotlightAskedAt = .distantPast
        if spotlight != "denied" { spotlight = nil }
    }

    /// Spotlight was set up on the Mac since: try again.
    func retrySpotlight() {
        spotlight = nil
        spotlightAskedAt = .distantPast
    }

    private func spotlightIs(_ state: String) {
        guard state != spotlight else { return }
        // The helper repeats its last answer: one from before build mode changed is not news.
        let wanted = MacMonitor.buildMode && Self.pausesSpotlight
        if (state == "off" || state == "already") && !wanted || state == "on" && wanted {
            if state == "off" { pausedByHenge = true }
            return
        }
        spotlight = state
        switch state {
        case "off": pausedByHenge = true
        case "on": pausedByHenge = false
        case "denied" where wanted && !toldDenied:
            toldDenied = true
            PasteToMac.shared.show(L("To pause Spotlight in build mode, set it up once: Mac tools, Spotlight."))
        default: break
        }
    }
}

/// The running Mac's runners, what Xcode takes, and Spotlight.
struct MacToolsView: View {
    @ObservedObject private var helper = MacHelper.shared
    @AppStorage(MacHelper.spotlightKey) private var pauseSpotlight = true
    @State private var chosen: Set<String> = ["derived", "caches", "simcaches", "simulators"]
    @State private var confirming = false
    /// Closes this, then types at the Mac's cursor.
    let typeOnMac: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                if helper.reachable {
                    runnersSection
                    xcodeSection
                    spotlightSection
                } else if helper.starting {
                    Section {
                        HStack { ProgressView(); Text("The Mac is still starting…") }
                    } footer: {
                        Text("These show up by themselves, some time after the desktop does. There is nothing to set up again.")
                    }
                } else {
                    Section {
                        Button("Type the Set Up Command") { typeOnMac(Sharing.setUpCommand) }
                    } footer: {
                        Text("These need the newest helper on the Mac. Open Terminal there, tap this, then press Return. It is the same command as in Details, Sharing.")
                    }
                }
            }
            .navigationTitle("Mac tools")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Delete what is selected?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { helper.cleanXcode(MacHelper.leftovers.map(\.id).filter(chosen.contains)) }
            } message: {
                Text("It is deleted inside the Mac and can't be undone. Close Xcode and let running builds finish first.")
            }
        }
    }

    private var runnersSection: some View {
        Section {
            if helper.runners.isEmpty { Text("No runner is on.").foregroundStyle(.secondary) }
            ForEach(helper.runners) { runner in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Circle().fill(runner.busy ? Color.orange : Color.green).frame(width: 9, height: 9)
                        Text(runner.name)
                        Spacer()
                        Text(runner.busy ? "Working" : "Waiting for work").foregroundStyle(.secondary)
                    }
                    if runner.busy, let job = runner.job {
                        Text([job, runner.step].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                    } else if let result = runner.result {
                        Text("Last job: \(Self.resultText(result))").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if let cpu = helper.cpu { LabeledContent("Processors in use", value: "\(cpu)%") }
        } header: {
            Text("GitHub runners")
        } footer: {
            Text("Looked at every 10 seconds. A notification says when a job is over, if Henge isn't in front.")
        }
    }

    private static func resultText(_ result: String) -> String {
        switch result.lowercased() {
        case "succeeded": return L("succeeded")
        case "failed": return L("failed")
        case "canceled", "cancelled": return L("cancelled")
        default: return result
        }
    }

    private var xcodeSection: some View {
        Section {
            if helper.cleaning {
                HStack { ProgressView(); Text("Deleting… this can take minutes.") }
            } else if let sizes = helper.sizes {
                ForEach(MacHelper.leftovers) { item in
                    Toggle(isOn: Binding(get: { chosen.contains(item.id) }, set: { on in if on { chosen.insert(item.id) } else { chosen.remove(item.id) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(L(item.title))
                                Spacer()
                                if let bytes = sizes[item.id] { Text(ByteText.string(bytes)).foregroundStyle(.secondary) }
                            }
                            if !item.note.isEmpty { Text(L(item.note)).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                Button("Delete \(ByteText.string(sizes.filter { chosen.contains($0.key) }.values.reduce(0, +)))", role: .destructive) { confirming = true }
                    .disabled(chosen.isEmpty || helper.runners.contains(where: \.busy))
                if helper.runners.contains(where: \.busy) {
                    Text("A runner is working. Wait until it is done.").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Button("See how much Xcode takes") { helper.scanXcode() }
            }
            if let freed = helper.freed {
                Text("\(ByteText.string(freed)) deleted.")
            }
        } header: {
            Text("Xcode")
        } footer: {
            Text("Archives and your projects are never touched. This makes room inside the Mac; to have it back on this device too, shut the Mac down and use Give Back Free Space in its settings.")
        }
    }

    private var spotlightSection: some View {
        Section {
            Toggle("Pause Spotlight in build mode", isOn: $pauseSpotlight)
                .onChange(of: pauseSpotlight) { _ in helper.buildModeChanged() }
            if helper.spotlight == "off" { Text("Paused now.").foregroundStyle(.secondary) }
            Button("Type the Spotlight Command") {
                helper.retrySpotlight()
                typeOnMac(MacHelper.spotlightCommand)
            }
        } header: {
            Text("Spotlight")
        } footer: {
            Text("Indexing takes the processors from a build. Pausing it needs an administrator's permission, given once on the Mac: open Terminal there, tap the button, press Return and type the Mac's password. It allows only turning indexing off and on. Searches find less meanwhile; it comes back when build mode is turned off.")
        }
    }
}
