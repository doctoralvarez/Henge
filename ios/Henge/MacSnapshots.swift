import Foundation

/// A stopped Mac as it was at one moment, to go back to. Its disk is an APFS clone: made at once, taking no room until
/// the Mac's disk changes, and then only for what changed. It lives beside the Mac, so it is no backup.
struct MacSnapshot: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var date = Date()
    var diskBytes: Int64
    /// Taken by Henge before going back to another one. Only the newest of these is kept.
    var automatic = false
}

/// The files. Nothing here looks at whether the Mac is running: Machines does.
enum MacSnapshots {
    private static let files = ["disk.img", "auxiliary.bin"]
    private static let marker = "going-back"

    private static func folder(_ mac: URL) -> URL { mac.appendingPathComponent("snapshots", isDirectory: true) }
    private static func folder(_ id: UUID, _ mac: URL) -> URL { folder(mac).appendingPathComponent(id.uuidString, isDirectory: true) }

    private static func clone(_ from: URL, _ to: URL) throws {
        guard clonefile(from.path, to.path, 0) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))]) }
    }

    /// Newest first.
    static func all(of mac: URL) -> [MacSnapshot] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(mac).path)) ?? []
        return names.compactMap { name in
            guard let data = try? Data(contentsOf: folder(mac).appendingPathComponent(name).appendingPathComponent("snapshot.json")) else { return nil }
            return try? JSONDecoder().decode(MacSnapshot.self, from: data)
        }.sorted { $0.date > $1.date }
    }

    @discardableResult
    static func take(of mac: URL, name: String, automatic: Bool = false) throws -> MacSnapshot {
        let size = (try FileManager.default.attributesOfItem(atPath: mac.appendingPathComponent(files[0]).path)[.size] as? Int64) ?? 0
        let snapshot = MacSnapshot(name: name, diskBytes: size, automatic: automatic), to = folder(snapshot.id, mac)
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        do {
            for file in files { try clone(mac.appendingPathComponent(file), to.appendingPathComponent(file)) }
            // Last: one without it was cut short and isn't listed.
            try JSONEncoder().encode(snapshot).write(to: to.appendingPathComponent("snapshot.json"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: to)
            throw error
        }
        return snapshot
    }

    /// What deleting it would free: the blocks no other file shares with it. Nil if the volume can't say.
    static func room(_ id: UUID, of mac: URL) -> Int64? {
        var sum: Int64 = 0
        for file in files {
            var want = attrlist()
            want.bitmapcount = 5     // ATTR_BIT_MAP_COUNT
            want.forkattr = 0x8      // ATTR_CMNEXT_PRIVATESIZE, with FSOPT_ATTR_CMN_EXTENDED below
            var out = [UInt8](repeating: 0, count: 16) // its own length, then the size
            guard getattrlist(folder(id, mac).appendingPathComponent(file).path, &want, &out, out.count, 0x20) == 0 else { return nil }
            sum += out.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
        }
        return sum
    }

    static func delete(_ id: UUID, of mac: URL) throws { try FileManager.default.removeItem(at: folder(id, mac)) }

    /// Puts the Mac's files back as they were. The snapshot stays. Both files change or neither does: once the marker is
    /// there, a go back that was cut short is finished by `settle`.
    static func goBack(to id: UUID, of mac: URL) throws {
        settle(mac)
        do {
            for file in files { try clone(folder(id, mac).appendingPathComponent(file), mac.appendingPathComponent(file + ".back")) }
            try Data().write(to: mac.appendingPathComponent(marker))
        } catch {
            settle(mac)
            throw error
        }
        settle(mac)
    }

    /// Ends a go back cut short, or clears what one left before it could be done. Before anything else uses the Mac.
    /// True if it did end one.
    @discardableResult
    static func settle(_ mac: URL) -> Bool {
        let mark = mac.appendingPathComponent(marker), ready = FileManager.default.fileExists(atPath: mark.path)
        for file in files {
            let back = mac.appendingPathComponent(file + ".back").path
            guard FileManager.default.fileExists(atPath: back) else { continue }
            if ready {
                guard rename(back, mac.appendingPathComponent(file).path) == 0 else { return false } // and try again next time
            } else {
                unlink(back)
            }
        }
        if ready { try? FileManager.default.removeItem(at: mark) }
        // Snapshots that were cut short.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder(mac).path)) ?? [] {
            let one = folder(mac).appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: one.appendingPathComponent("snapshot.json").path) { try? FileManager.default.removeItem(at: one) }
        }
        return ready
    }
}
