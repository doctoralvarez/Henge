import Foundation

// Takes snapshots of a made-up Mac, goes back, and cuts going back short at each step.
@main struct Test {
    static func main() throws {
        let fm = FileManager.default
        let mac = fm.temporaryDirectory.appendingPathComponent("snapshots-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: mac, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: mac) }
        let disk = mac.appendingPathComponent("disk.img"), aux = mac.appendingPathComponent("auxiliary.bin")
        func set(_ d: String, _ a: String) throws { try Data(d.utf8).write(to: disk); try Data(a.utf8).write(to: aux) }
        func now() -> String { (try? String(contentsOf: disk, encoding: .utf8) + "/" + String(contentsOf: aux, encoding: .utf8)) ?? "?" }

        try set("one", "A")
        let first = try MacSnapshots.take(of: mac, name: "first")
        // Written in place, as the engine does: the clone must not follow.
        let h = try FileHandle(forWritingTo: disk); try h.write(contentsOf: Data("two!".utf8)); try h.close()
        try Data("B".utf8).write(to: aux)
        let second = try MacSnapshots.take(of: mac, name: "second", automatic: true)
        precondition(MacSnapshots.all(of: mac).map(\.name) == ["second", "first"])
        precondition(first.diskBytes == 3 && second.diskBytes == 4 && second.automatic)

        try MacSnapshots.goBack(to: first.id, of: mac)
        precondition(now() == "one/A", now())
        try MacSnapshots.goBack(to: second.id, of: mac)
        precondition(now() == "two!/B", now())
        try MacSnapshots.goBack(to: first.id, of: mac) // still there to be used again
        precondition(now() == "one/A", now())

        // Cut short before it was decided: nothing changes. After: it is finished, from either step.
        let back = { (f: String) in mac.appendingPathComponent(f + ".back") }, marker = mac.appendingPathComponent("going-back")
        try Data("x".utf8).write(to: back("disk.img"))
        MacSnapshots.settle(mac)
        precondition(now() == "one/A" && !fm.fileExists(atPath: back("disk.img").path))
        try Data("new".utf8).write(to: back("disk.img")); try Data("N".utf8).write(to: back("auxiliary.bin")); try Data().write(to: marker)
        MacSnapshots.settle(mac)
        precondition(now() == "new/N" && !fm.fileExists(atPath: marker.path))
        try Data("M".utf8).write(to: back("auxiliary.bin")); try Data().write(to: marker) // the disk was already in place
        MacSnapshots.settle(mac)
        precondition(now() == "new/M" && !fm.fileExists(atPath: marker.path))

        // A missing snapshot changes nothing; a half-made one goes.
        do { try MacSnapshots.goBack(to: UUID(), of: mac); preconditionFailure() } catch {}
        precondition(now() == "new/M")
        let half = mac.appendingPathComponent("snapshots/half", isDirectory: true)
        try fm.createDirectory(at: half, withIntermediateDirectories: true)
        MacSnapshots.settle(mac)
        precondition(!fm.fileExists(atPath: half.path) && MacSnapshots.all(of: mac).count == 2)
        try MacSnapshots.delete(first.id, of: mac)
        precondition(MacSnapshots.all(of: mac).map(\.id) == [second.id])
        print("snapshots ok")
    }
}
