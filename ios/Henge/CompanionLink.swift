// Fork doctoralvarez/Henge - CompanionLink version 1.0.0
// Changelog:
//  - 1.0.0 (2026-12-28 22:00 America/Mazatlan): My Henge. Each Mac gets its own code (XXXXX-XXXXX) and a key that
//    never leaves Henge. While the Mac runs, Henge sends what it is doing (runners, job, step, CPU, in front or away)
//    every 30 s, and at once when a build starts or ends, to la-push-relay (api/henge). The My Henge app reads it
//    with the code alone and shows it in its widgets, Live Activity and notifications. Mac tools shows the code.
//    Needs proper testing.
import Foundation
import SwiftUI
import UIKit

@MainActor
final class CompanionLink: ObservableObject {
    static let shared = CompanionLink()
    nonisolated static let enabledKey = "henge.companion.enabled"
    nonisolated static let codesKey = "henge.companion.codes"
    nonisolated static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static let endpoint = URL(string: "https://la-push-relay.vercel.app/api/henge?op=report")!

    struct Pair: Codable { var code: String; var key: String }

    @Published private(set) var lastSent: Date?
    @Published private(set) var lastProblem: String?
    private var lastKey = ""
    private var sending = false
    private var started = Date()

    // MARK: the Mac's code

    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    private static func random(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return String(bytes.map { alphabet[Int($0) % alphabet.count] })
    }

    private static func allPairs() -> [String: Pair] {
        guard let data = UserDefaults.standard.data(forKey: codesKey),
              let all = try? JSONDecoder().decode([String: Pair].self, from: data) else { return [:] }
        return all
    }

    private static func save(_ all: [String: Pair]) {
        if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: codesKey) }
    }

    /// The code of this Mac, made the first time it is asked for
    static func pair(for mac: VirtualMac) -> Pair {
        var all = allPairs()
        if let p = all[mac.id.uuidString] { return p }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, 32, &bytes)
        let key = bytes.map { String(format: "%02x", $0) }.joined()
        let raw = random(10)
        let p = Pair(code: String(raw.prefix(5)) + "-" + String(raw.suffix(5)), key: key)
        all[mac.id.uuidString] = p
        save(all)
        return p
    }

    /// A new code: the app must be given it again (the old one stops getting news)
    static func renew(for mac: VirtualMac) -> Pair {
        var all = allPairs()
        all[mac.id.uuidString] = nil
        save(all)
        return pair(for: mac)
    }

    // MARK: sending

    func begin() { started = Date(); lastKey = "" }

    /// Once a second while the Mac runs (MacMonitor): sends every 30 s, or at once when a build starts, ends or moves on
    func tick(mac: VirtualMac, away: Bool, heat: ProcessInfo.ThermalState) {
        guard Self.enabled, !sending else { return }
        let helper = MacHelper.shared
        let change = helper.runners.map { "\($0.name)|\($0.busy)|\($0.job ?? "")|\($0.step ?? "")|\($0.result ?? "")" }.joined(separator: ";")
        let due = lastSent.map { Date().timeIntervalSince($0) >= 30 } ?? true
        guard due || change != lastKey else { return }
        lastKey = change
        send(mac: mac, state: henge_vm_state() == 4 ? "paused" : "running", away: away, heat: heat)
    }

    /// The Mac shut down: said once, so the app shows it off at once instead of waiting to call it quiet
    func stopped(mac: VirtualMac?) {
        guard Self.enabled, let mac else { return }
        send(mac: mac, state: "stopped", away: UIApplication.shared.applicationState == .background, heat: ProcessInfo.processInfo.thermalState)
    }

    private func send(mac: VirtualMac, state: String, away: Bool, heat: ProcessInfo.ThermalState) {
        let pair = Self.pair(for: mac)
        let helper = MacHelper.shared
        let info = Bundle.main.infoDictionary ?? [:]
        let thermal: String = {
            switch heat {
            case .nominal: return "nominal"
            case .fair: return "fair"
            case .serious: return "serious"
            case .critical: return "critical"
            @unknown default: return "unknown"
            }
        }()
        var runners: [[String: Any]] = []
        for r in helper.runners {
            var one: [String: Any] = ["name": r.name, "busy": r.busy]
            if let v = r.job { one["job"] = v }
            if let v = r.step { one["step"] = v }
            if let v = r.result { one["result"] = v }
            if let v = r.steps { one["steps"] = v }
            if let v = r.jobSeconds { one["jobSeconds"] = v }
            if let v = r.stepSeconds { one["stepSeconds"] = v }
            runners.append(one)
        }
        var work: [[String: Any]] = []
        for w in helper.work {
            var one: [String: Any] = ["phase": w.phase, "from": w.from, "seconds": w.seconds]
            if let v = w.runner { one["runner"] = v }
            if let v = w.target { one["target"] = v }
            if let v = w.activity { one["activity"] = v }
            if let v = w.files { one["files"] = v }
            work.append(one)
        }
        let body: [String: Any] = [
            "code": pair.code, "key": pair.key,
            "mac": ["id": mac.id.uuidString, "name": mac.name, "ramMB": mac.ramMB, "os": mac.osName ?? ""],
            "henge": ["version": info["CFBundleShortVersionString"] as? String ?? "?", "build": info["CFBundleVersion"] as? String ?? "?",
                      "away": away, "thermal": thermal, "device": UIDevice.current.model, "helper": helper.reachable],
            "vm": ["state": state, "cpu": helper.cpu ?? -1, "cpusOn": Int(henge_vm_cpus_on()), "upSeconds": Int(Date().timeIntervalSince(started))],
            "runners": runners, "work": work,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        sending = true
        lastSent = Date()
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            Task { @MainActor in
                self.sending = false
                if let error {
                    self.lastProblem = error.localizedDescription
                } else if status != 200 {
                    self.lastProblem = "HTTP \(status) \(text.prefix(120))"
                    HengeLog.log("companion", "not sent: HTTP \(status) \(text.prefix(160))")
                } else {
                    self.lastProblem = nil
                }
            }
        }.resume()
    }
}

/// Mac tools › My Henge: the code to type in the app
struct CompanionSection: View {
    let mac: VirtualMac?
    @ObservedObject private var link = CompanionLink.shared
    @AppStorage(CompanionLink.enabledKey) private var enabled = true
    @State private var code = ""
    @State private var confirmRenew = false

    var body: some View {
        Section {
            Toggle(L("Send this Mac's status"), isOn: $enabled)
            if let mac {
                HStack {
                    Text(code.isEmpty ? CompanionLink.pair(for: mac).code : code)
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = code.isEmpty ? CompanionLink.pair(for: mac).code : code
                    } label: { Image(systemName: "doc.on.doc") }
                    .accessibilityLabel(L("Copy"))
                }
                if let sent = link.lastSent {
                    Text(link.lastProblem.map { L("Not sent: %@", $0) } ?? L("Sent at %@", sent.formatted(date: .omitted, time: .standard)))
                        .font(.footnote).foregroundStyle(link.lastProblem == nil ? Color.secondary : Color.orange)
                }
                Button(L("New Code"), role: .destructive) { confirmRenew = true }
                    .confirmationDialog(L("Make a new code?"), isPresented: $confirmRenew, titleVisibility: .visible) {
                        Button(L("New Code"), role: .destructive) { code = CompanionLink.renew(for: mac).code }
                    } message: {
                        Text(L("The My Henge app stops seeing this Mac until you type the new code in it."))
                    }
            }
        } header: {
            Text("My Henge")
        } footer: {
            Text(L("Type this code in the My Henge app on your iPhone or iPad to see this Mac's runners, builds and steps live, with widgets, a Live Activity and notifications. Every Mac has its own code."))
        }
    }
}
