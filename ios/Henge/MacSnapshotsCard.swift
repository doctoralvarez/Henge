import SwiftUI

/// In a Mac's settings: its snapshots, taking one, and going back.
struct MacSnapshotsCard: View {
    @Binding var mac: VirtualMac
    @ObservedObject private var machines = Machines.shared
    @State private var all: [MacSnapshot] = []
    @State private var room: [UUID: Int64] = [:]
    @State private var naming = false
    @State private var name = ""
    @State private var goingBack: MacSnapshot?
    @State private var deleting: MacSnapshot?
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(all) { one in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(one.name).font(.system(size: 16))
                        Text(one.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 13)).foregroundStyle(Desk.dim)
                        if let bytes = room[one.id] {
                            Text(L("%@ freed if deleted", ByteText.string(bytes))).font(.system(size: 13)).foregroundStyle(Desk.dim)
                        }
                    }
                    Spacer()
                    Menu {
                        Button("Go Back to This…", systemImage: "clock.arrow.circlepath") { goingBack = one }
                        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = one }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 20)).frame(width: 44, height: 36)
                    }
                    .accessibilityLabel("Options")
                    .disabled(machines.busy)
                }
            }
            Button("Take a Snapshot…") {
                name = ""
                naming = true
            }
            .buttonStyle(DeskButtonStyle())
            .disabled(machines.busy)
            if let note { Text(note).font(.system(size: 13)).foregroundStyle(Desk.text) }
            Text("The Mac as it is now, to go back to if something goes wrong, such as a macOS update. It takes no room at first, and grows as the Mac's disk changes. It stays on this device, so it doesn't replace a backup. With the Mac shut down.")
                .font(.system(size: 13)).foregroundStyle(Desk.dim)
        }
        .padding(17)
        .deskCard()
        .onAppear(perform: reload)
        .alert("Take a snapshot", isPresented: $naming) {
            TextField("Name, such as “Before the update”", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Take It") { take() }
        }
        .confirmationDialog("Go back to this snapshot?", isPresented: Binding(get: { goingBack != nil }, set: { if !$0 { goingBack = nil } }),
                            titleVisibility: .visible, presenting: goingBack) { one in
            Button("Go Back", role: .destructive) { goBack(to: one) }
        } message: { one in
            Text("The Mac will be as it was on \(one.date.formatted(date: .abbreviated, time: .shortened)), without anything made or installed since. It is kept as it is now in a snapshot too, in case you change your mind.")
        }
        .modifier(SnapshotDeletion(deleting: $deleting) { one in
            do { try machines.deleteSnapshot(one, of: mac) } catch { note = error.localizedDescription }
            reload()
        })
    }

    private func reload() {
        let directory = mac.directory, found = MacSnapshots.all(of: directory)
        all = found
        Task {
            room = await Task.detached(priority: .utility) { () -> [UUID: Int64] in
                var sizes: [UUID: Int64] = [:]
                for one in found { sizes[one.id] = MacSnapshots.room(one.id, of: directory) }
                return sizes
            }.value
        }
    }

    private func take() {
        let given = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await machines.takeSnapshot(of: mac, name: given.isEmpty ? L("Snapshot") : given)
                note = nil
            } catch { note = error.localizedDescription }
            reload()
        }
    }

    private func goBack(to one: MacSnapshot) {
        Task {
            do {
                mac = try await machines.goBack(mac, to: one)
                note = L("The Mac is back as it was in “%@”.", one.name)
            } catch { note = error.localizedDescription }
            reload()
        }
    }
}

/// Apart: two confirmation dialogs on one view show only one of them.
private struct SnapshotDeletion: ViewModifier {
    @Binding var deleting: MacSnapshot?
    let delete: (MacSnapshot) -> Void

    func body(content: Content) -> some View {
        content.background {
            Color.clear.confirmationDialog("Delete this snapshot?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                           titleVisibility: .visible, presenting: deleting) { one in
                Button("Delete", role: .destructive) { delete(one) }
            } message: { _ in
                Text("The Mac stays as it is now. This can't be undone.")
            }
        }
    }
}

/// On Home: a backup with one tap, when one is due.
struct BackupNowRow: View {
    let mac: VirtualMac
    @ObservedObject private var machines = Machines.shared
    @State private var picking = false
    @State private var note: String?

    var body: some View {
        Button {
            if let folder = Backups.folder { start(folder) }
            else if Backups.chosen { note = L("Connect the drive you chose for backups. To use another, choose it in this Mac's settings.") }
            else { picking = true }
        } label: {
            NoticeRow(symbol: "externaldrive.badge.timemachine",
                      text: note ?? (Backups.last(for: mac.id) == nil ? L("%@ has no backup.", mac.name) : L("%@'s last backup is over a week old.", mac.name)),
                      trailing: L("Back Up Now"))
        }
        .buttonStyle(.plain)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            guard case let .success(url) = result else { return }
            do { try Backups.choose(url) } catch { machines.lastError = error.localizedDescription }
            start(url)
        }
    }

    private func start(_ folder: URL) {
        Task {
            do { _ = try await machines.backUp(mac, to: folder) } catch { machines.lastError = error.localizedDescription }
        }
    }
}
