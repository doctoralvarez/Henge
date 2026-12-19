import Foundation

/// Growing a stopped Mac's disk: which sizes are offered, when it is refused, and the partition table move that lets
/// macOS use the new space. A disk only ever grows, and only as far as the largest size listed here. Sizes are in GiB
/// (2^30 bytes), the same list the install-time picker offers.
enum DiskGrowth {
    static let supportedGiB = [64, 128, 256, 512]

    /// What macOS has to do afterwards: it keeps using the old size until its APFS container is grown inside it.
    /// Henge has already moved the recovery partition to the end of the disk, so the free space sits right after the
    /// container and this one command is enough (APFS grows a mounted container in place).
    static let guestCommand = "sudo diskutil apfs resizeContainer disk0s2 0"

    static func choices(currentBytes: Int64) -> [Int] { supportedGiB.filter { Int64($0) << 30 > currentBytes } }

    /// Why a disk cannot be grown now, or nil. `vmState` is henge_vm_state(): 1 running, 3 starting or stopping, 4 paused.
    static func refusal(vmState: Int32, currentBytes: Int64, newGiB: Int) -> String? {
        if [1, 3, 4].contains(vmState) { return "Stop the Mac first." }
        if !choices(currentBytes: currentBytes).contains(newGiB) { return "The disk can only grow to a larger size." }
        return nil
    }

    struct Failure: Error, CustomStringConvertible { let description: String }

    /// The disk's size according to its partition table, or nil if it has none that reads back correctly.
    static func tableBytes(path: String) -> Int64? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        return (try? GPT.read(fd: fd, diskBytes: nil))?.diskBytes
    }

    /// Makes the disk image at `path` `newBytes` long and moves its GPT to match. A macOS installer lays the disk out as
    /// iBoot system container, macOS's APFS container, then a 5 GB recovery container at the very end. Growing the file
    /// alone leaves the free space after the recovery container, where APFS cannot reach it, and the backup GPT in the
    /// middle of the disk. So every partition after the macOS container moves to the new end (same offset from the end,
    /// so alignment is kept). Partition contents are position-independent (APFS addresses blocks from the partition
    /// start), and the GUIDs don't change. Returns what moved, for the log.
    ///
    /// Nothing the old table points at is touched until the new table is safely written: the partitions are copied past
    /// the old end of the disk, then the tables are written, then the old copies are given back to the file system. Cut
    /// short at any point, the disk still has a table whose partitions are whole, and the grow can be run again.
    @discardableResult
    static func grow(path: String, to newBytes: Int64) throws -> String {
        let fd = open(path, O_RDWR)
        guard fd >= 0 else { throw Failure(description: "The disk could not be opened (\(String(cString: strerror(errno)))).") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw Failure(description: "The disk could not be read.") }
        // Read the table before changing anything: a disk whose table isn't understood is left alone.
        var gpt = try GPT.read(fd: fd, diskBytes: nil)
        let oldBytes = gpt.diskBytes
        guard newBytes > oldBytes, newBytes >= Int64(st.st_size) else {
            throw Failure(description: "The disk can only grow to a larger size.")
        }
        let trailing = try gpt.trailingPartitions()
        let delta = (newBytes - oldBytes) / gpt.sector
        if let lowest = trailing.map({ gpt.entries[$0].first }).min(), (lowest + delta) * gpt.sector < oldBytes {
            throw Failure(description: "The disk has to grow by more than its recovery partition: choose a larger size.")
        }
        guard ftruncate(fd, off_t(newBytes)) == 0 else {
            throw Failure(description: "The disk could not be made larger (\(String(cString: strerror(errno)))).")
        }
        let before = gpt.entries
        do {
            try gpt.copyPartitions(trailing, by: delta, fd: fd)
            try sync(fd)
        } catch {
            ftruncate(fd, off_t(oldBytes)) // the old table still describes everything below this
            throw error
        }
        try gpt.write(fd: fd, diskBytes: newBytes)
        try sync(fd)
        // The new table is in place. What is left is only tidying, so a failure here is not one of the grow.
        for i in trailing {
            try? GPT.zero(fd, at: before[i].first * gpt.sector, count: (before[i].last - before[i].first + 1) * gpt.sector)
        }
        let array = (Int64(gpt.entryArray.count) + gpt.sector - 1) / gpt.sector
        try? GPT.zero(fd, at: oldBytes - (array + 1) * gpt.sector, count: (array + 1) * gpt.sector)
        try? sync(fd)
        if trailing.isEmpty { return "nothing after the macOS container" }
        return trailing.map { "partition \(before[$0].index + 1) moved \(before[$0].first)->\(gpt.entries[$0].first)" }.joined(separator: ", ")
    }

    private static func sync(_ fd: Int32) throws {
        if fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 { return }
        throw Failure(description: "The disk could not be written (\(String(cString: strerror(errno)))).")
    }
}

/// The parts of a GUID partition table (UEFI 2.10, section 5.3) a grow touches.
struct GPT {
    static let appleAPFS = "7C3457EF-0000-11AA-AA11-00306543ECAC"

    struct Entry { var index: Int; var type: String; var first: Int64; var last: Int64 }

    var sector: Int64
    var header: [UInt8]          // the primary header sector, as read
    var entryArray: [UInt8]      // every entry slot, as read
    var entrySize: Int
    var entries: [Entry]

    /// The disk's size as the table has it: its backup header is the last sector.
    var diskBytes: Int64 { (Self.u64(header, 32) + 1) * sector }

    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << (8 * $1) } }
    static func u64(_ b: [UInt8], _ o: Int) -> Int64 { Int64(bitPattern: (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[o + $1]) << (8 * $1) }) }
    private static func put32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) { for i in 0..<4 { b[o + i] = UInt8(truncatingIfNeeded: v >> (8 * i)) } }
    private static func put64(_ b: inout [UInt8], _ o: Int, _ v: Int64) { for i in 0..<8 { b[o + i] = UInt8(truncatingIfNeeded: UInt64(bitPattern: v) >> (8 * i)) } }

    static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            c ^= UInt32(byte)
            for _ in 0..<8 { c = c & 1 != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
        }
        return ~c
    }

    private static func guid(_ b: ArraySlice<UInt8>) -> String {
        let x = Array(b)
        let order = [3, 2, 1, 0, -1, 5, 4, -1, 7, 6, -1, 8, 9, -1, 10, 11, 12, 13, 14, 15]
        return order.map { $0 < 0 ? "-" : String(format: "%02X", x[$0]) }.joined()
    }

    static func pread(_ fd: Int32, _ count: Int, at offset: Int64) throws -> [UInt8] {
        var b = [UInt8](repeating: 0, count: count)
        guard Darwin.pread(fd, &b, count, off_t(offset)) == count else { throw DiskGrowth.Failure(description: "The disk could not be read.") }
        return b
    }

    static func pwrite(_ fd: Int32, _ b: [UInt8], at offset: Int64) throws {
        guard Darwin.pwrite(fd, b, b.count, off_t(offset)) == b.count else {
            throw DiskGrowth.Failure(description: "The disk could not be written (\(String(cString: strerror(errno)))).")
        }
    }

    /// `diskBytes`: where the disk has to end, or nil to take the table's word for it.
    static func read(fd: Int32, diskBytes: Int64?) throws -> GPT {
        for sector: Int64 in [512, 4096] {
            let h = try pread(fd, Int(sector), at: sector)
            guard h[0..<8] == ArraySlice(Array("EFI PART".utf8)) else { continue }
            let size = Int(u32(h, 12))
            var check = Array(h[0..<size]); put32(&check, 16, 0)
            guard size >= 92, size <= Int(sector), crc32(check[...]) == u32(h, 16) else { break }
            guard diskBytes == nil || u64(h, 32) == diskBytes! / sector - 1 else {
                throw DiskGrowth.Failure(description: "The disk's partition table doesn't end at the end of the disk.")
            }
            let n = Int(u32(h, 80)), size1 = Int(u32(h, 84))
            guard n > 0, n <= 1024, size1 >= 128 else { break }
            let array = try pread(fd, n * size1, at: u64(h, 72) * sector)
            guard crc32(array[...]) == u32(h, 88) else { break }
            var entries: [Entry] = []
            for i in 0..<n {
                let o = i * size1
                if array[o..<o + 16].allSatisfy({ $0 == 0 }) { continue }
                entries.append(Entry(index: i, type: guid(array[o..<o + 16]), first: u64(array, o + 32), last: u64(array, o + 40)))
            }
            return GPT(sector: sector, header: h, entryArray: array, entrySize: size1, entries: entries)
        }
        throw DiskGrowth.Failure(description: "The disk has no GUID partition table.")
    }

    /// The entries after macOS's container (the largest APFS one).
    func trailingPartitions() throws -> [Int] {
        guard let container = entries.filter({ $0.type == Self.appleAPFS }).max(by: { $0.last - $0.first < $1.last - $1.first }) else {
            throw DiskGrowth.Failure(description: "The disk has no macOS partition.")
        }
        return entries.indices.filter { entries[$0].first > container.last }
    }

    /// Copies partitions `delta` sectors further on and points their entries at the copies. The originals stay. Zero
    /// runs (holes in the sparse file) become holes again instead of being written out.
    mutating func copyPartitions(_ which: [Int], by delta: Int64, fd: Int32) throws {
        let chunk: Int64 = 1 << 20
        for i in which {
            var at = entries[i].first * sector
            let end = (entries[i].last + 1) * sector
            while at < end {
                let count = min(chunk, end - at)
                try autoreleasepool {
                    let data = try Self.pread(fd, Int(count), at: at)
                    if Self.isZero(data) {
                        try Self.zero(fd, at: at + delta * sector, count: count)
                    } else {
                        try Self.pwrite(fd, data, at: at + delta * sector)
                    }
                }
                at += count
            }
            entries[i].first += delta
            entries[i].last += delta
        }
    }

    private static let zeroChunk = [UInt8](repeating: 0, count: 1 << 20)

    static func isZero(_ b: [UInt8]) -> Bool {
        b.withUnsafeBytes { p in zeroChunk.withUnsafeBytes { z in memcmp(p.baseAddress!, z.baseAddress!, min(p.count, z.count)) == 0 } }
    }

    /// Zeros a range, as a hole where the file system allows it (it needs block-aligned ranges).
    static func zero(_ fd: Int32, at offset: Int64, count: Int64) throws {
        guard count > 0 else { return }
        var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(offset), fp_length: off_t(count))
        if fcntl(fd, F_PUNCHHOLE, &hole) == 0 { return }
        let zeros = [UInt8](repeating: 0, count: Int(min(count, 1 << 20)))
        var at = offset
        while at < offset + count {
            let n = Int(min(Int64(zeros.count), offset + count - at))
            try pwrite(fd, Array(zeros[0..<n]), at: at)
            at += Int64(n)
        }
    }

    /// Writes the backup table at the new end first, then the primary, then the protective MBR's size.
    func write(fd: Int32, diskBytes: Int64) throws {
        let last = diskBytes / sector - 1
        let arraySectors = (Int64(entryArray.count) + sector - 1) / sector
        var array = entryArray
        for e in entries {
            Self.put64(&array, e.index * entrySize + 32, e.first)
            Self.put64(&array, e.index * entrySize + 40, e.last)
        }
        let arrayCRC = Self.crc32(array[...])
        let size = Int(Self.u32(header, 12))
        func headerSector(current: Int64, backup: Int64, entriesAt: Int64) -> [UInt8] {
            var h = header
            Self.put64(&h, 24, current)
            Self.put64(&h, 32, backup)
            Self.put64(&h, 48, last - arraySectors - 1)   // last usable sector
            Self.put64(&h, 72, entriesAt)
            Self.put32(&h, 88, arrayCRC)
            Self.put32(&h, 16, 0)
            Self.put32(&h, 16, Self.crc32(h[0..<size]))
            return h
        }
        let backupArrayAt = last - arraySectors
        try Self.pwrite(fd, array, at: backupArrayAt * sector)
        try Self.pwrite(fd, headerSector(current: last, backup: 1, entriesAt: backupArrayAt), at: last * sector)
        try Self.pwrite(fd, array, at: Self.u64(header, 72) * sector)
        try Self.pwrite(fd, headerSector(current: 1, backup: last, entriesAt: Self.u64(header, 72)), at: sector)
        var mbr = try Self.pread(fd, 512, at: 0)
        if mbr[510] == 0x55 && mbr[511] == 0xAA && mbr[446 + 4] == 0xEE {
            Self.put32(&mbr, 446 + 12, UInt32(min(last, 0xFFFF_FFFF)))
            try Self.pwrite(fd, mbr, at: 0)
        }
    }
}

/// How much room macOS has left, read from the disk image without starting the Mac: APFS keeps a count of its container's
/// free blocks in the space manager, which the newest checkpoint points at. It is what diskutil calls Container Free
/// Space. Every block used here has its checksum checked, and anything unexpected gives nil, not a guess.
enum MacDiskSpace {
    static func freeBytes(path: String) -> Int64? {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard let gpt = try? GPT.read(fd: fd, diskBytes: nil),
              let container = gpt.entries.filter({ $0.type == GPT.appleAPFS }).max(by: { $0.last - $0.first < $1.last - $1.first })
        else { return nil }
        return containerFree(fd: fd, start: container.first * gpt.sector, length: (container.last - container.first + 1) * gpt.sector)
    }

    private static let superblockType: UInt32 = 1, spaceManagerType: UInt32 = 5, checkpointMapType: UInt32 = 0xc

    /// What the newest checkpoint of a container points at.
    private struct Container {
        let fd: Int32, start: Int64, length: Int64
        let size: Int               // of a block
        var superblock: [UInt8] = []
        var spaceManager: [UInt8] = []

        func block(_ at: Int64, count: Int = 1) -> [UInt8]? {
            guard at > 0, count > 0, at < length / Int64(size) - Int64(count) else { return nil }
            return try? GPT.pread(fd, size * count, at: start + at * Int64(size))
        }
    }

    private static func containerFree(fd: Int32, start: Int64, length: Int64) -> Int64? {
        guard let c = open(fd: fd, start: start, length: length) else { return nil }
        return GPT.u64(c.spaceManager, 72) * Int64(c.size)
    }

    private static func open(fd: Int32, start: Int64, length: Int64) -> Container? {
        guard let head = try? GPT.pread(fd, 4096, at: start), isSuperblock(head) else { return nil }
        let size = Int(GPT.u32(head, 36)), descriptors = GPT.u32(head, 104), base = GPT.u64(head, 112)
        // The high bit says the checkpoint area is in pieces, found through a tree. macOS's own installs don't have that.
        guard size >= 4096, size <= 65536, size & (size - 1) == 0, descriptors > 0, descriptors < 65536 else { return nil }
        var c = Container(fd: fd, start: start, length: length, size: size)

        // The newest whole superblock in the checkpoint area.
        var newest: [UInt8]?
        for i in 0..<Int64(descriptors) {
            guard let b = c.block(base + i), isSuperblock(b), GPT.u64(b, 16) > (newest.map { GPT.u64($0, 16) } ?? -1), checks(b) else { continue }
            newest = b
        }
        guard let sb = newest else { return nil }
        let spaceManager = GPT.u64(sb, 152), index = Int64(GPT.u32(sb, 136)), count = Int64(GPT.u32(sb, 140))
        guard count <= Int64(descriptors) else { return nil }

        // Its checkpoint's maps say where the space manager was written.
        for i in 0..<count {
            guard let map = c.block(base + (index + i) % Int64(descriptors)), GPT.u32(map, 24) & 0xffff == checkpointMapType, checks(map) else { continue }
            let entries = Int(GPT.u32(map, 36))
            guard 40 + entries * 40 <= size else { return nil }
            for e in 0..<entries where GPT.u64(map, 40 + e * 40 + 24) == spaceManager {
                let o = 40 + e * 40, bytes = Int(GPT.u32(map, o + 8))
                guard bytes >= size, bytes % size == 0, bytes <= 64 << 20,
                      let sm = c.block(GPT.u64(map, o + 32), count: bytes / size),
                      GPT.u32(sm, 24) & 0xffff == spaceManagerType, checks(sm) else { return nil }
                let free = GPT.u64(sm, 72), total = GPT.u64(sm, 48)
                guard free >= 0, total > 0, free <= total, total <= length / Int64(size) else { return nil }
                c.superblock = sb
                c.spaceManager = sm
                return c
            }
        }
        return nil
    }

    private static let chunkListType: UInt32 = 7, chunkListsType: UInt32 = 6

    /// The parts of the image that hold nothing macOS still needs, as byte ranges of the file, or nil if any of it is not
    /// what it should be. A block is free when its bit is clear in the bitmap the newest checkpoint points at (blocks let
    /// go since the one before are still marked: APFS keeps those in its free queue). Bitmaps have no checksum, so each
    /// one's count of free blocks has to be the one noted beside it, and all of them together the container's.
    static func freeRanges(path: String) -> [Range<Int64>]? {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard let gpt = try? GPT.read(fd: fd, diskBytes: nil),
              let part = gpt.entries.filter({ $0.type == GPT.appleAPFS }).max(by: { $0.last - $0.first < $1.last - $1.first }),
              let c = open(fd: fd, start: part.first * gpt.sector, length: (part.last - part.first + 1) * gpt.sector)
        else { return nil }
        let sm = c.spaceManager, size = Int64(c.size)
        let total = GPT.u64(sm, 48), chunks = GPT.u64(sm, 56), lists = Int(GPT.u32(sm, 64)), listLists = Int(GPT.u32(sm, 68))
        let free = GPT.u64(sm, 72), table = Int(GPT.u32(sm, 80)), perChunk = Int64(GPT.u32(sm, 36))
        // One device (no Fusion drive), and one bitmap block for each chunk.
        guard Int(GPT.u32(sm, 32)) == c.size, GPT.u64(sm, 96) == 0, perChunk == size * 8, chunks == (total + perChunk - 1) / perChunk,
              lists > 0, table > 0 else { return nil }

        func addresses(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> [Int64]? {
            guard offset + count * 8 <= bytes.count else { return nil }
            return (0..<count).map { GPT.u64(bytes, offset + $0 * 8) }
        }
        var at: [Int64] = []
        if listLists == 0 {
            guard let direct = addresses(sm, table, lists) else { return nil }
            at = direct
        } else {
            guard let outer = addresses(sm, table, listLists) else { return nil }
            for a in outer {
                guard let b = c.block(a), GPT.u32(b, 24) & 0xffff == chunkListsType, checks(b),
                      let inner = addresses(b, 40, Int(GPT.u32(b, 36))) else { return nil }
                at += inner
            }
        }
        guard at.count == lists else { return nil }

        var ranges: [Range<Int64>] = [], found: Int64 = 0, next: Int64 = 0
        func add(_ from: Int64, _ to: Int64) { // in blocks
            if let last = ranges.last, last.upperBound == from { ranges[ranges.count - 1] = last.lowerBound..<to } else { ranges.append(from..<to) }
        }
        for a in at {
            guard let list = c.block(a), GPT.u32(list, 24) & 0xffff == chunkListType, checks(list) else { return nil }
            let count = Int(GPT.u32(list, 36))
            guard count > 0, 40 + count * 32 <= c.size else { return nil }
            for i in 0..<count {
                let o = 40 + i * 32
                let first = GPT.u64(list, o + 8), blocks = Int64(GPT.u32(list, o + 16) & 0xfffff), freeHere = Int64(GPT.u32(list, o + 20) & 0xfffff)
                let bitmap = GPT.u64(list, o + 24)
                guard first == next, blocks > 0, blocks <= perChunk, freeHere <= blocks, first + blocks <= total else { return nil }
                next = first + blocks
                found += freeHere
                if bitmap == 0 { // never used
                    guard freeHere == blocks else { return nil }
                    add(first, first + blocks)
                    continue
                }
                guard let bits = c.block(bitmap) else { return nil }
                var clear: Int64 = 0, run: Int64 = -1
                for b in 0..<blocks {
                    if bits[Int(b >> 3)] & (1 << UInt8(b & 7)) == 0 {
                        clear += 1
                        if run < 0 { run = b }
                    } else if run >= 0 {
                        add(first + run, first + b)
                        run = -1
                    }
                }
                if run >= 0 { add(first + run, first + blocks) }
                guard clear == freeHere else { return nil }
            }
        }
        guard next == total, found == free else { return nil }
        // What the container starts from must never be among them.
        let sb = c.superblock
        let kept = [0..<Int64(1), GPT.u64(sb, 112)..<GPT.u64(sb, 112) + Int64(GPT.u32(sb, 104)), GPT.u64(sb, 120)..<GPT.u64(sb, 120) + Int64(GPT.u32(sb, 108) & 0x7fff_ffff)]
        guard !ranges.contains(where: { r in kept.contains { $0.overlaps(r) } }) else { return nil }
        return ranges.map { c.start + $0.lowerBound * size..<c.start + $0.upperBound * size }
    }

    /// Gives the storage behind a stopped Mac's free blocks back to the device: files deleted in macOS leave their bytes in
    /// the image, because the virtual disk has no TRIM. Returns the bytes given back. Nothing is changed unless all of the
    /// disk's bookkeeping was understood first.
    static func compact(path: String, progress: ((Double) -> Void)? = nil) throws -> Int64 {
        guard let ranges = freeRanges(path: path) else {
            throw DiskGrowth.Failure(description: "The disk's free space could not be read safely. Start the Mac, shut it down from its Apple menu, and try again.")
        }
        let fd = Darwin.open(path, O_RDWR)
        guard fd >= 0 else { throw DiskGrowth.Failure(description: "The disk could not be opened (\(String(cString: strerror(errno)))).") }
        defer { close(fd) }
        func held() -> Int64 { var st = stat(); return fstat(fd, &st) == 0 ? Int64(st.st_blocks) * 512 : 0 }
        let before = held(), unit: Int64 = 16384
        for (i, r) in ranges.enumerated() {
            let from = (r.lowerBound + unit - 1) / unit * unit, to = r.upperBound / unit * unit
            if to - from >= 65536 { // smaller ones would only leave the file in pieces
                var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(from), fp_length: off_t(to - from))
                guard fcntl(fd, F_PUNCHHOLE, &hole) == 0 else {
                    throw DiskGrowth.Failure(description: "The storage could not be given back (\(String(cString: strerror(errno)))).")
                }
            }
            if i % 256 == 0 { progress?(Double(i) / Double(ranges.count)) }
        }
        if fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) }
        return max(before - held(), 0)
    }

    private static func isSuperblock(_ b: [UInt8]) -> Bool {
        b[32..<36] == ArraySlice(Array("NXSB".utf8)) && GPT.u32(b, 24) & 0xffff == superblockType
    }

    /// APFS's checksum of an object: a Fletcher-64 of everything after it, kept in its first eight bytes.
    private static func checks(_ b: [UInt8]) -> Bool {
        let m: UInt64 = 0xffff_ffff
        var a: UInt64 = 0, c: UInt64 = 0
        b.withUnsafeBytes { raw in
            for at in stride(from: 8, to: raw.count, by: 4) {
                a = (a + UInt64(UInt32(littleEndian: raw.load(fromByteOffset: at, as: UInt32.self)))) % m
                c = (c + a) % m
            }
        }
        let low = m - (a + c) % m
        let high = m - (a + low) % m
        return UInt64(bitPattern: GPT.u64(b, 0)) == high << 32 | low
    }
}
