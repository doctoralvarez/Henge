import SwiftUI

/// What is kept when a Mac goes down by itself: macOS panicked, the engine stopped, or Henge was closed with the Mac running.
/// The log starts over every time Henge opens, so without a copy the one that tells why is gone after the second time.
enum CrashReports {
    private static let openKey = "henge.session.open"
    private static let most = 10

    struct Report: Identifiable {
        let url: URL, date: Date
        var id: String { url.lastPathComponent }
        var title: String { url.deletingPathExtension().lastPathComponent }
    }

    static var folder: URL { HengeLog.logFileURL.deletingLastPathComponent().appendingPathComponent("Crash reports", isDirectory: true) }

    static func sessionBegan(_ mac: VirtualMac, cpus: Int, ramMB: Int) {
        UserDefaults.standard.set(["name": mac.name, "id": mac.id.uuidString, "cpus": cpus, "ram": ramMB, "at": Date()] as [String: Any], forKey: openKey)
    }

    static func sessionEnded() { UserDefaults.standard.removeObject(forKey: openKey) }

    /// The running Mac went down. A moment later, for the log's last lines to be in the file.
    static func stopped(why: String) {
        guard let open = UserDefaults.standard.dictionary(forKey: openKey) else { return }
        sessionEnded()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) { write(open, why: why, log: HengeLog.logFileURL) }
    }

    /// Once, when Henge opens: the last one ended with a Mac still running. One that was saved for instant resume is no loss.
    static func afterLaunch() {
        guard let open = UserDefaults.standard.dictionary(forKey: openKey) else { return }
        sessionEnded()
        guard let id = (open["id"] as? String).flatMap(UUID.init(uuidString:)),
              !FileManager.default.fileExists(atPath: Machines.directory(for: id).appendingPathComponent("resume.hsnap").path) else { return }
        let last = HengeLog.logFileURL.deletingLastPathComponent().appendingPathComponent("henge-prev.log")
        write(open, why: "Henge was closed while the Mac was running (by iOS, by a crash, or from the app switcher)", log: last)
    }

    private static func write(_ open: [String: Any], why: String, log: URL) {
        let fm = FileManager.default, name = open["name"] as? String ?? "Mac"
        let info = Bundle.main.infoDictionary ?? [:]
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        var text = """
        \(why)
        Mac: \(name), \(open["cpus"] ?? "?") CPUs, \(open["ram"] ?? "?") MB
        Started: \((open["at"] as? Date).map(format.string(from:)) ?? "?"), written: \(format.string(from: Date()))
        Henge \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?")), \(HengeLog.deviceModel), \(ProcessInfo.processInfo.operatingSystemVersionString)

        """
        if let file = try? FileHandle(forReadingFrom: log) {
            let end = (try? file.seekToEnd()) ?? 0
            try? file.seek(toOffset: end > 1 << 20 ? end - (1 << 20) : 0)
            text += String(decoding: (try? file.readToEnd()) ?? Data(), as: UTF8.self)
            try? file.close()
        }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        do {
            try Data(text.utf8).write(to: folder.appendingPathComponent("\(format.string(from: Date())) \(safe).txt"), options: .atomic)
            HengeLog.log("crash", "kept a report: \(why)")
        } catch { HengeLog.log("crash", "no report: \(error.localizedDescription)") }
        for old in all().dropFirst(most) { try? fm.removeItem(at: old.url) }
    }

    /// Newest first.
    static func all() -> [Report] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { $0.pathExtension == "txt" }.map {
            Report(url: $0, date: (try? $0.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast)
        }.sorted { $0.title > $1.title }
    }
}

/// Settings, Log, Crash reports.
struct CrashReportsView: View {
    @State private var all = CrashReports.all()

    var body: some View {
        List {
            Section {
                ForEach(all) { one in
                    ShareLink(item: one.url) { Label(one.title, systemImage: "doc.text") }
                }
                .onDelete { gone in
                    for i in gone { try? FileManager.default.removeItem(at: all[i].url) }
                    all = CrashReports.all()
                }
            } footer: {
                Text("One is kept when macOS panics, the Mac stops by itself, or Henge is closed with the Mac running: the last part of the log, with what the Mac was started with. The newest 10 stay. They are in Files too, Henge, Crash reports, and go nowhere unless you share them.")
            }
        }
        .overlay { if all.isEmpty { ContentUnavailableView("No crash reports", systemImage: "checkmark.circle") } }
        .navigationTitle("Crash reports")
        .navigationBarTitleDisplayMode(.inline)
    }
}
