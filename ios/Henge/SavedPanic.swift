// SavedPanic.swift - fork doctoralvarez/Henge
// Version: 1.0.0 - 2026-12-30 15:15 (America/Mazatlan)
// CHANGELOG
// 1.0.0 (2026-12-30 15:15) - First version: find and blank a kernel panic kept in auxiliary.bin, with a copy to undo.

import Foundation

/// fork 0.6.14: a crash report (kernel panic) that macOS keeps showing at every start.
///
/// Henge gives the Mac fresh RAM at every boot, so a panic that comes back boot after boot has been kept in the
/// Mac's auxiliary storage (auxiliary.bin, where the firmware keeps NVRAM and the panic region), and macOS never
/// managed to clear it there. This looks for the panic text in that file and, if it is there, blanks that one
/// region, after copying the whole file aside so it can be put back. Nothing else in the file is touched.
/// Needs proper testing with more than one Mac (only tested against the report seen on 2026-12-30).
enum SavedPanic {
    struct Outcome {
        let found: Int          // panic logs found
        let cleared: Int        // bytes blanked
        let backup: URL?        // copy of auxiliary.bin before the change
    }

    struct Failure: Error, CustomStringConvertible { let description: String }

    /// The copy kept before the last clearing, if any.
    static func backup(for aux: URL) -> URL {
        aux.deletingLastPathComponent().appendingPathComponent("auxiliary.before-clearing-panic.bin")
    }

    static func hasBackup(for aux: URL) -> Bool { FileManager.default.fileExists(atPath: backup(for: aux).path) }

    /// Where each panic log starts, as ranges to blank. Header magics from xnu: embedded panic header
    /// "KNUF" (0x46554E4B, little endian) and macOS panic header "DEED" (0x44454544).
    static func regions(in data: Data) -> [Range<Int>] {
        let key = Array("panic(cpu ".utf8)
        let magics: [[UInt8]] = [[0x4B, 0x4E, 0x55, 0x46], [0x44, 0x45, 0x45, 0x44]]
        var found: [Range<Int>] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = raw.count
            var i = 0
            while i + key.count <= count {
                if base[i] == key[0] && memcmp(base + i, key, key.count) == 0 {
                    // The header sits a little before the text (a few KB at most): look back up to 64 KB.
                    var start = i
                    var j = i - 4
                    let limit = max(0, i - 65536)
                    search: while j >= limit {
                        for m in magics where memcmp(base + j, m, 4) == 0 { start = j; break search }
                        j -= 1
                    }
                    // The log ends where 4 KB of zeros start (at most 2 MB after the text).
                    var end = i
                    var zeros = 0
                    let cap = min(count, i + 2 << 20)
                    while end < cap {
                        zeros = base[end] == 0 ? zeros + 1 : 0
                        end += 1
                        if zeros >= 4096 { end -= zeros; break }
                    }
                    if let last = found.last, last.upperBound >= start {
                        found[found.count - 1] = last.lowerBound..<max(last.upperBound, end)
                    } else {
                        found.append(start..<end)
                    }
                    i = end
                } else {
                    i += 1
                }
            }
        }
        return found
    }

    /// Looks for a kept panic and blanks it. The Mac must be stopped. Throws if the file cannot be read or written.
    static func clear(aux: URL) throws -> Outcome {
        let fm = FileManager.default
        let size = ((try? fm.attributesOfItem(atPath: aux.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw Failure(description: "This Mac has no auxiliary storage file.") }
        guard size < 1 << 30 else { throw Failure(description: "The auxiliary storage file is larger than expected; it was left as it is.") }
        let data = try Data(contentsOf: aux, options: .alwaysMapped)
        let found = regions(in: data)
        guard !found.isEmpty else { return Outcome(found: 0, cleared: 0, backup: nil) }
        let copy = backup(for: aux)
        try? fm.removeItem(at: copy)
        try fm.copyItem(at: aux, to: copy)
        let handle = try FileHandle(forWritingTo: aux)
        defer { try? handle.close() }
        var cleared = 0
        for r in found {
            try handle.seek(toOffset: UInt64(r.lowerBound))
            try handle.write(contentsOf: Data(count: r.count))
            cleared += r.count
        }
        try handle.synchronize()
        return Outcome(found: found.count, cleared: cleared, backup: copy)
    }

    /// Puts back the copy made before the last clearing.
    static func restore(aux: URL) throws {
        let fm = FileManager.default
        let copy = backup(for: aux)
        guard fm.fileExists(atPath: copy.path) else { throw Failure(description: "There is no copy to put back.") }
        try? fm.removeItem(at: aux)
        try fm.copyItem(at: copy, to: aux)
    }
}
