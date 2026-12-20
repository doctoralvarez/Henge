import Foundation
import UIKit

/// How much RAM a Mac gets. The engine first asks the kernel to leave it out of Henge's footprint,
/// which is allowed once a debugger has attached (how JIT is turned on). If that is refused it uses
/// a file beside the disk: iOS's memory limit does not count a mapped file's pages either.
enum GuestMemory {
    /// Points the engine at the file (it is unlinked as soon as it is open) and returns the size that fits.
    static func prepare(_ mac: VirtualMac) -> UInt64 {
        let file = mac.directory.appendingPathComponent("ram.tmp")
        setenv("HV_RAM_FILE", file.path, 1)
        let free = (try? mac.directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let room = free > 0 ? UInt64(max(free - (2 << 30), 0)) >> 20 : UInt64.max
        // The address space held for Mac apps since JIT came on would otherwise leave only ~2.5 GB in one piece.
        henge_ios_release_high_hold()
        let reach = henge_largest_mapping_mb()
        let ram = min(UInt64(mac.ramMB), room, reach > 512 ? reach - 512 : 0) / 512 * 512
        HengeLog.log("session", "guest RAM \(ram) MB (asked \(mac.ramMB), disk room \(room), largest mapping \(reach))")
        return ram
    }
}

/// Carries a C callback's progress to the screen, a thousand steps at most.
final class ProgressBox: @unchecked Sendable {
    private let report: @MainActor (Double) -> Void
    private let weights: [Double]
    private var last = -1
    var part = 0

    init(report: @escaping @MainActor (Double) -> Void, weights: [Double]) {
        self.report = report
        self.weights = weights
    }

    func at(_ fraction: Double) {
        let now = weights[..<part].reduce(0, +) + min(fraction, 1) * weights[part], step = Int(now * 1000)
        guard step != last else { return }
        last = step
        let report = report
        Task { @MainActor in report(now) }
    }
}

/// Where each Mac's backups go, and which ones Henge has made there.
enum Backups {
    private static let folderKey = "henge.backup.folder", madeKey = "henge.backup.made", dateKey = "henge.backup.date"
    static let remindKey = "henge.backup.remind"
    static let interval: TimeInterval = 7 * 86400
    private static let keep = 2

    static func choose(_ folder: URL) throws {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        UserDefaults.standard.set(try folder.bookmarkData(), forKey: folderKey)
    }

    static var chosen: Bool { UserDefaults.standard.data(forKey: folderKey) != nil }

    /// Nil when none was chosen, or the drive isn't connected.
    static var folder: URL? {
        guard let data = UserDefaults.standard.data(forKey: folderKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        if stale { try? choose(url) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func last(for mac: UUID) -> Date? { UserDefaults.standard.object(forKey: "\(dateKey).\(mac)") as? Date }

    static func isDue(_ mac: VirtualMac) -> Bool {
        guard UserDefaults.standard.object(forKey: remindKey) as? Bool ?? true, mac.lastUsed != nil else { return false }
        return Date().timeIntervalSince(last(for: mac.id) ?? .distantPast) > interval
    }

    /// Notes a finished backup. Returns the names of the ones in the same folder that are now too many.
    static func record(_ name: String, for mac: UUID, in folder: URL) -> [String] {
        let defaults = UserDefaults.standard, key = "\(madeKey).\(mac)"
        // As "folder\tname": a backup on another drive is not this one's to remove.
        let prefix = folder.path + "\t"
        var made = defaults.stringArray(forKey: key) ?? []
        made.removeAll { $0 == prefix + name }
        made.append(prefix + name)
        let here = made.filter { $0.hasPrefix(prefix) }
        let old = Array(here.dropLast(keep))
        made.removeAll { old.contains($0) }
        defaults.set(made, forKey: key)
        defaults.set(Date(), forKey: "\(dateKey).\(mac)")
        return old.map { String($0.dropFirst(prefix.count)) }
    }
}

/// machine.json in an exported folder (tools/export_ios.sh writes it).
private struct MachineFile: Codable {
    var name: String?
    var ecid: UInt64
    var seed: UInt64?
    var ramMB: Int?
}

@MainActor
final class Machines: ObservableObject {
    static let shared = Machines()

    @Published private(set) var all: [VirtualMac] = []
    @Published private(set) var importing: String?
    @Published var lastError: String?

    /// The files an exported machine folder holds; its disk is disk.img, or disk.img.hvsparse (tools/export_ios.sh packs it).
    static let required = ["AVPBooter.vmapple2.bin", "auxiliary.bin", "machine.json"]
    static let packedDisk = "disk.img.hvsparse"

    nonisolated static func hasDisk(_ folder: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: folder.appendingPathComponent("disk.img").path)
            || fm.fileExists(atPath: folder.appendingPathComponent(packedDisk).path)
    }

    /// While one is brought in: how far its disk is, and what the person should know afterwards.
    @Published private(set) var brought: Double = 0
    @Published var importNote: String?
    /// While a Mac is being exported: its name and how far along.
    @Published private(set) var exporting: String?
    @Published private(set) var exported: Double = 0
    /// What is being done to a stopped Mac's disk (a backup, compacting), for the screen, and how far along. No Mac
    /// starts meanwhile.
    @Published private(set) var working: String?
    @Published private(set) var worked: Double = 0
    private(set) var workStarted = Date()
    private(set) var canLeave = false // it goes on in the background
    /// "About 12 min left", once there is enough to tell by.
    var workLeft: String? {
        let spent = Date().timeIntervalSince(workStarted)
        guard working != nil, worked > 0.02, worked < 1, spent > 20 else { return nil }
        return L("About %d min left", max(1, Int((spent / worked * (1 - worked) / 60).rounded(.up))))
    }
    var busy: Bool { working != nil || exporting != nil || importing != nil }
    /// The last finished export, ready to be moved out of Henge.
    @Published var lastExport: URL?

    private init() {
        load()
        for mac in all where MacSnapshots.settle(mac.directory) { // going back to a snapshot was cut short
            var changed = mac
            changed.diskBytes = (try? FileManager.default.attributesOfItem(atPath: mac.disk.path)[.size] as? Int64) ?? mac.diskBytes
            update(changed)
        }
        removeLeftovers()
    }

    /// The file the installer puts in a machine's folder once macOS is on its disk (it holds the release's name).
    nonisolated static let installedMarker = "installed"

    /// Machine folders nothing refers to (an install cut short by a crash or by quitting): their disks take real space.
    /// A folder whose install finished (Henge stopped before it was listed) is listed again instead, and nothing is
    /// removed when the list itself could not be read: every Mac would look unreferenced.
    /// Downloads by builds before 0.3 kept a stopped download in the system's temporary files, where nothing could resume
    /// or delete it (#58): those go. Downloads now stay in Restore images as .part files and go on from there.
    private func removeOldTemporaryDownloads() {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: tmp.path) else { return }
        for name in names where name.hasPrefix("CFNetworkDownload_") && name.hasSuffix(".tmp") {
            try? FileManager.default.removeItem(at: tmp.appendingPathComponent(name))
        }
    }

    private func removeLeftovers() {
        removeOldTemporaryDownloads()
        if listUnreadable {
            HengeLog.log("machines", "the list of Macs could not be read: no machine folder is removed")
            return
        }
        let known = Set(all.map(\.id))
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        for item in items {
            guard let id = UUID(uuidString: item.lastPathComponent), !known.contains(id) else { continue }
            let marker = item.appendingPathComponent(Self.installedMarker)
            if fm.fileExists(atPath: marker.path), let data = try? Data(contentsOf: item.appendingPathComponent("machine.json")),
               let info = try? JSONDecoder().decode(MachineFile.self, from: data),
               fm.fileExists(atPath: item.appendingPathComponent("disk.img").path) {
                var mac = VirtualMac(id: id, name: info.name ?? "Mac", ecid: info.ecid, seed: info.seed ?? 0,
                                     ramMB: info.ramMB ?? Device.suggestedRAMGB * 1024, diskBytes: 64 << 30)
                let os = (try? String(contentsOf: marker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                mac.osName = os.isEmpty ? nil : os
                (mac.screenWidth, mac.screenHeight) = Device.fittingScreen
                all.append(mac)
                save()
                try? fm.removeItem(at: item.appendingPathComponent("restore"))
                HengeLog.log("machines", "\(mac.name) finished installing but was not listed: listed again")
                continue
            }
            HengeLog.log("machines", "removing the unfinished machine \(id)")
            try? fm.removeItem(at: item)
        }
    }

    nonisolated static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Machines", isDirectory: true)
    }
    nonisolated static func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    /// Where Finder file sharing puts what the user drops on Henge.
    nonisolated static var inbox: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// Folders dropped into Henge's Documents over Finder (or the Files app) that look like
    /// an exported machine are moved in. A move, not a copy: a disk image is tens of gigabytes.
    func collectImports() {
        Task { await collect() }
    }

    private func collect() async {
        guard !busy, let items = try? FileManager.default.contentsOfDirectory(at: Self.inbox, includingPropertiesForKeys: nil) else { return }
        for folder in items where Self.hasDisk(folder) && Self.required.allSatisfy({ FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }) {
            await adopt(folder, move: true)
        }
    }

    /// A folder chosen in the Files picker: copied (it may be on another volume).
    func importFolder(_ folder: URL) {
        Task {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            await adopt(folder, move: false)
        }
    }

    /// The disk is brought in off the main thread, with the screen kept on: tens of gigabytes take minutes, and iOS closes an
    /// app that stands still that long. Whatever cuts it short, the folder it came from is whole until the Mac is listed, and
    /// what was already written here goes.
    private func adopt(_ folder: URL, move: Bool) async {
        guard !busy else {
            if !move { lastError = L("Henge is busy with another Mac's disk. Try again when it is done.") }
            return
        }
        importing = folder.lastPathComponent
        brought = 0
        importNote = nil
        BackgroundKeeper.shared.hold()
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            importing = nil
            if ![1, 3, 4].contains(henge_vm_state()) { UIApplication.shared.isIdleTimerDisabled = false }
            BackgroundKeeper.shared.letGo()
        }
        do {
            try await bringIn(folder, move: move)
        } catch {
            lastError = error.localizedDescription
            HengeLog.log("machines", "import of \(folder.lastPathComponent) failed: \(error.localizedDescription)")
        }
    }

    private func bringIn(_ folder: URL, move: Bool) async throws {
        let fm = FileManager.default
        let data = try Data(contentsOf: folder.appendingPathComponent("machine.json"))
        let info = try JSONDecoder().decode(MachineFile.self, from: data)
        let missing = Self.required.filter { !fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
        guard missing.isEmpty, Self.hasDisk(folder) else { throw message("The folder is missing \((missing + (Self.hasDisk(folder) ? [] : ["disk.img"])).joined(separator: ", ")).") }
        var mac = VirtualMac(name: info.name ?? folder.lastPathComponent, ecid: info.ecid, seed: info.seed ?? 0,
                             ramMB: info.ramMB ?? 2048, diskBytes: 0)
        importing = mac.name
        let packed = folder.appendingPathComponent(Self.packedDisk), raw = folder.appendingPathComponent("disk.img")
        let isPacked = fm.fileExists(atPath: packed.path)
        let moving = move && !isPacked // the disk itself is only renamed
        if !moving {
            let source = isPacked ? packed.path : raw.path
            let room = await Task.detached(priority: .userInitiated) { isPacked ? hv_sparse_room(source) : hv_sparse_room_raw(source) }.value
            guard room > 0 else { throw message(L("This Mac's disk can't be read: the copy is damaged or was cut short.")) }
            // The disk, and what macOS and iOS need to go on working once it is here.
            let needed = Int64(room) + (6 << 30)
            let free = (try? Self.inbox.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            HengeLog.log("machines", "bringing in \(mac.name): its disk takes \(room >> 20) MB, \(free >> 20) MB free")
            guard free <= 0 || free >= needed else {
                throw message(L("There is not enough room: %@ needs about %@ free here, and there is %@.", mac.name, ByteText.string(needed), ByteText.string(free)))
            }
        }
        let dest = mac.directory, target = mac.disk
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        excludeFromBackup()
        do {
            for name in Self.required { try fm.copyItem(at: folder.appendingPathComponent(name), to: dest.appendingPathComponent(name)) }
            if moving {
                try fm.moveItem(at: raw, to: target) // last, with nothing after it that can fail
            } else {
                let source = isPacked ? packed.path : raw.path, disk = target.path
                let box = ProgressBox(report: { Machines.shared.brought = $0 }, weights: [1])
                let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                    let show: @convention(c) (UInt64, UInt64, UnsafeMutableRawPointer?) -> Void = { done, total, box in
                        Unmanaged<ProgressBox>.fromOpaque(box!).takeUnretainedValue().at(Double(done) / Double(max(total, 1)))
                    }
                    return (isPacked ? hv_sparse_unpack : hv_sparse_copy)(source, disk, show, Unmanaged.passUnretained(box).toOpaque()) == 0
                }.value
                withExtendedLifetime(box) {}
                guard ok else { throw message(L("The disk could not be brought in. Check the drive, its cable and the free space here, and try again.")) }
            }
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
        mac.diskBytes = (try? fm.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? 0
        let asked = mac.ramMB
        mac.ramMB = Device.fittingRAM(asked)
        all.append(mac)
        save()
        if move { try? fm.removeItem(at: folder) }
        if mac.ramMB != asked {
            importNote = L("%@ had %lld GB of memory. Here it starts with %lld GB, which suits this device; change it in its settings.", mac.name, asked / 1024, mac.ramMB / 1024)
        }
        HengeLog.log("machines", "imported \(mac.name) (ECID \(mac.ecid), \(mac.diskBytes >> 30) GB disk, \(mac.ramMB) of \(asked) MB of memory)")
    }

    /// Makes a folder "Bring in a Mac" can read back (the same files tools/export_ios.sh writes),
    /// in Documents/Exports, which the Files app can reach. Deleting Henge deletes that folder too,
    /// so it has to be moved out of Henge before a reinstall that replaces the app's data.
    func export(_ mac: VirtualMac) {
        guard !busy else { return }
        exporting = mac.name
        exported = 0
        lastExport = nil
        lastError = nil
        UIApplication.shared.isIdleTimerDisabled = true // a locked screen would suspend the app mid-way
        Task {
            defer {
                exporting = nil
                UIApplication.shared.isIdleTimerDisabled = false
            }
            do { lastExport = try await writeExport(mac) } catch {
                lastError = error.localizedDescription
                HengeLog.log("machines", "export of \(mac.name) failed: \(error.localizedDescription)")
            }
        }
    }

    /// One job on a stopped Mac's disk at a time, with the screen kept on: a locked one would suspend Henge mid-way.
    private func work<T>(_ text: String, leaving: Bool = false, _ job: () async throws -> T) async throws -> T {
        guard !busy else { throw message(L("Henge is busy with another Mac's disk. Try again when it is done.")) }
        guard ![1, 3, 4].contains(henge_vm_state()) else { throw message(L("Shut down the Mac first.")) }
        canLeave = leaving && BackgroundKeeper.enabled
        working = text
        worked = 0
        workStarted = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            working = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
        return try await job()
    }

    /// Writes a whole copy of the Mac into a folder outside Henge, reads it back to compare, and only then removes the older
    /// copies Henge made there, keeping the one before. Any of them can be brought in like an export.
    func backUp(_ mac: VirtualMac, to folder: URL) async throws -> String {
        guard !InstantResume.hasSave(for: mac) else {
            throw message(L("This Mac is suspended. Resume it and shut it down first."))
        }
        return try await work(L("Backing up %@…", mac.name), leaving: true) {
            BackgroundKeeper.shared.hold() // compressing takes a while: other apps can be used meanwhile
            defer { BackgroundKeeper.shared.letGo() }
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let used = mac.bytesUsed
            let place = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeMaximumFileSizeKey])
            if let most = place?.volumeMaximumFileSize, most > 0, Int64(most) < used / 4 {
                throw message(L("This drive can't hold files this big. Format it as APFS or exFAT."))
            }
            if let free = place?.volumeAvailableCapacity, free > 0, Int64(free) < used / 4 {
                // How small it gets isn't known before; less than a quarter isn't to be expected.
                throw message(L("There is not enough room: the Mac takes %@, and there is %@ free there.", ByteText.string(used), ByteText.string(Int64(free))))
            }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy-MM-dd HH.mm"
            let safe = mac.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let name = "Henge \(safe) \(format.string(from: Date()))"
            let final = folder.appendingPathComponent(name, isDirectory: true)
            // Left by a backup that was cut short.
            for item in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where item.hasPrefix("Henge \(safe) ") && item.hasSuffix(".partial") {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(item, isDirectory: true))
            }
            try await pack(mac, into: final, small: true) { self.worked = $0 }
            let old = Backups.record(name, for: mac.id, in: folder)
            for previous in old {
                let gone = folder.appendingPathComponent(previous, isDirectory: true)
                guard FileManager.default.fileExists(atPath: gone.appendingPathComponent("machine.json").path) else { continue }
                try? FileManager.default.removeItem(at: gone)
            }
            HengeLog.log("machines", "backed up \(mac.name) as \(name); \(old.count) older removed")
            return name
        }
    }

    // MARK: Snapshots

    /// The Mac is off, and nothing of it is waiting in a saved session.
    private func settled(_ mac: VirtualMac) throws {
        guard !InstantResume.hasSave(for: mac) else {
            throw message(L("This Mac is suspended. Resume it and shut it down first."))
        }
    }

    func takeSnapshot(of mac: VirtualMac, name: String) async throws {
        try settled(mac)
        try await work(L("Taking a snapshot…")) {
            let directory = mac.directory
            try await Task.detached(priority: .userInitiated) { () -> Void in try MacSnapshots.take(of: directory, name: name) }.value
            HengeLog.log("machines", "took a snapshot of \(mac.name)")
        }
    }

    /// Takes a snapshot, then sets the Mac to start as the model it was installed with (VirtualMac.updatingOS).
    func getReadyToUpdate(_ mac: VirtualMac) async throws -> VirtualMac {
        try await takeSnapshot(of: mac, name: L("Before updating macOS"))
        var changed = all.first { $0.id == mac.id } ?? mac
        changed.updatingOS = true
        update(changed)
        return changed
    }

    /// Returns the Mac as it is then: its disk may have had another size.
    func goBack(_ mac: VirtualMac, to snapshot: MacSnapshot) async throws -> VirtualMac {
        try settled(mac)
        return try await work(L("Going back…")) {
            let directory = mac.directory, before = L("Before going back")
            try await Task.detached(priority: .userInitiated) { () -> Void in
                let old = MacSnapshots.all(of: directory).filter { $0.automatic && $0.id != snapshot.id }
                try MacSnapshots.take(of: directory, name: before, automatic: true)
                try MacSnapshots.goBack(to: snapshot.id, of: directory)
                for one in old { try? MacSnapshots.delete(one.id, of: directory) }
            }.value
            var changed = all.first { $0.id == mac.id } ?? mac
            changed.diskBytes = snapshot.diskBytes
            changed.updatingOS = nil
            update(changed)
            HengeLog.log("machines", "\(mac.name) went back to its snapshot of \(snapshot.date)")
            return changed
        }
    }

    func deleteSnapshot(_ snapshot: MacSnapshot, of mac: VirtualMac) throws {
        guard !busy else { throw message(L("Henge is busy with another Mac's disk. Try again when it is done.")) }
        try MacSnapshots.delete(snapshot.id, of: mac.directory)
    }

    /// Gives the space of files deleted in macOS back to this device. Returns the bytes given back.
    func compact(_ mac: VirtualMac) async throws -> Int64 {
        guard !InstantResume.hasSave(for: mac) else {
            throw message(L("This Mac is suspended. Resume it and shut it down first."))
        }
        return try await work(L("Giving back free space…")) {
            let path = mac.disk.path
            do {
                let freed = try await Task.detached(priority: .userInitiated) {
                    try MacDiskSpace.compact(path: path) { done in Task { @MainActor in Machines.shared.worked = done } }
                }.value
                HengeLog.log("machines", "compacted \(mac.name)'s disk: \(freed) bytes given back")
                return freed
            } catch let failure as DiskGrowth.Failure {
                throw message(L(failure.description))
            }
        }
    }

    /// Writes the files of "Bring in a Mac" into `final`: under another name until all of them are whole. `small`: compressed
    /// as far as it goes, and read back to compare.
    private func pack(_ mac: VirtualMac, into final: URL, small: Bool, progress: @escaping @MainActor (Double) -> Void) async throws {
        let fm = FileManager.default
        let partial = final.deletingLastPathComponent().appendingPathComponent(final.lastPathComponent + ".partial", isDirectory: true)
        try? fm.removeItem(at: partial)
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        do {
            try fm.copyItem(at: mac.rom, to: partial.appendingPathComponent("AVPBooter.vmapple2.bin"))
            try fm.copyItem(at: mac.aux, to: partial.appendingPathComponent("auxiliary.bin"))
            let info: [String: Any] = ["name": mac.name, "ecid": mac.ecid, "seed": mac.seed, "ramMB": mac.ramMB]
            try JSONSerialization.data(withJSONObject: info).write(to: partial.appendingPathComponent("machine.json"))
            let source = mac.disk.path, target = partial.appendingPathComponent(Self.packedDisk).path
            let box = ProgressBox(report: progress, weights: small ? [0.85, 0.15] : [1])
            let ok = await Task.detached(priority: .userInitiated) { () -> Int32 in
                let pointer = Unmanaged.passUnretained(box).toOpaque()
                let show: @convention(c) (UInt64, UInt64, UnsafeMutableRawPointer?) -> Void = { done, total, box in
                    Unmanaged<ProgressBox>.fromOpaque(box!).takeUnretainedValue().at(Double(done) / Double(max(total, 1)))
                }
                guard (small ? hv_sparse_pack_small : hv_sparse_pack_progress)(source, target, show, pointer) == 0 else { return 1 }
                guard small else { return 0 }
                box.part = 1
                return hv_sparse_verify(source, target, show, pointer) == 0 ? 0 : 2
            }.value
            withExtendedLifetime(box) {}
            guard ok != 1 else { throw message(L("The disk could not be written (not enough space?).")) }
            guard ok == 0 else { throw message(L("The copy doesn't match the Mac's disk, so it was not kept. Check the drive and try again.")) }
            try? fm.removeItem(at: final)
            try fm.moveItem(at: partial, to: final)
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
    }

    private func writeExport(_ mac: VirtualMac) async throws -> URL {
        let fm = FileManager.default
        let exports = Self.inbox.appendingPathComponent("Exports", isDirectory: true)
        let safeName = mac.name.replacingOccurrences(of: "/", with: "-")
        let final = exports.appendingPathComponent(safeName, isDirectory: true)
        try? fm.removeItem(at: final)
        let used = (try? mac.disk.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0
        let free = (try? Self.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
        let needed = Int64(used) + (256 << 20)
        if free > 0 && free < needed {
            throw message("Exporting \(mac.name) needs about \(ByteText.string(UInt64(needed))) free; this \(Device.name) has \(ByteText.string(UInt64(free))). Deleting a downloaded macOS installer (Install macOS, swipe it) frees about 16 GB.")
        }
        try fm.createDirectory(at: exports, withIntermediateDirectories: true)
        try await pack(mac, into: final, small: false) { self.exported = $0 }
        HengeLog.log("machines", "exported \(mac.name) to \(final.path)")
        return final
    }

    /// A machine made here (the installer), already in its directory.
    func add(_ mac: VirtualMac) {
        all.removeAll { $0.id == mac.id }
        all.append(mac)
        save()
    }

    func update(_ mac: VirtualMac) {
        guard let i = all.firstIndex(where: { $0.id == mac.id }) else { return }
        all[i] = mac
        save()
    }

    /// Makes a stopped Mac's disk larger, off the main thread: gigabytes of recovery partition are copied to the new
    /// end. A saved instant-resume state belongs to the disk as it was, so it goes.
    func growDisk(_ mac: VirtualMac, toGiB gib: Int) async throws -> VirtualMac {
        let path = mac.disk.path, newBytes = Int64(gib) << 30
        // The partition table's size, not the file's: a grow cut short leaves a longer file and the old table.
        let current = DiskGrowth.tableBytes(path: path) ?? mac.diskBytes
        if let why = DiskGrowth.refusal(vmState: henge_vm_state(), currentBytes: current, newGiB: gib) { throw message(why) }
        let free = (try? mac.directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        guard free > 8 << 30 else { throw message("Making the disk larger needs 8 GB of free storage while it works.") }
        InstantResume.discard(for: mac)
        let note: String
        do {
            note = try await Task.detached(priority: .userInitiated) { try DiskGrowth.grow(path: path, to: newBytes) }.value
        } catch {
            HengeLog.log("machines", "could not grow \(mac.name)'s disk: \(error)")
            throw message("\(error)")
        }
        var grown = mac
        grown.diskBytes = newBytes
        update(grown)
        HengeLog.log("machines", "grew \(mac.name)'s disk to \(gib) GiB (\(note))")
        return grown
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: Self.directory(for: id))
        all.removeAll { $0.id == id }
        save()
    }

    private var listURL: URL { Self.root.appendingPathComponent("machines.json") }

    /// Disk images are tens of gigabytes: keep them out of iCloud and computer backups.
    private func excludeFromBackup() { Self.excludeFromBackup(Self.root) }

    nonisolated static func excludeFromBackup(_ dir: URL) {
        var url = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// machines.json is there but did not decode (damaged, or written by a newer Henge).
    private var listUnreadable = false

    private func load() {
        guard let data = try? Data(contentsOf: listURL) else { return }
        guard let list = try? JSONDecoder().decode([VirtualMac].self, from: data) else {
            listUnreadable = true
            HengeLog.log("machines", "machines.json (\(data.count) bytes) could not be read")
            return
        }
        all = list.filter { FileManager.default.fileExists(atPath: $0.disk.path) }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        excludeFromBackup()
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: listURL, options: .atomic) }
    }

    private func message(_ text: String) -> NSError {
        NSError(domain: "Henge", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
