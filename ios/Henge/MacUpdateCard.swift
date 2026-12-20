import SwiftUI

/// In a Mac's settings: getting it ready to update macOS. Apple signs an update for the model macOS reports, so the Mac has
/// to start as the one it was installed as, and not as the Mac that Mac Hardware Identity names.
struct MacUpdateCard: View {
    @Binding var mac: VirtualMac
    @ObservedObject private var machines = Machines.shared
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if mac.updatingOS == true {
                Label("Ready to update", systemImage: "checkmark.circle.fill").font(.system(size: 16, weight: .semibold))
                Text("Start this Mac and open System Settings, General, Software Update. It restarts by itself a few times, and uses 3 CPUs at most meanwhile. When the new macOS is on, choose Shut Down macOS: the next start has its usual identity and CPUs again.")
                    .font(.system(size: 13)).foregroundStyle(Desk.dim)
                Button("Cancel") {
                    if InstantResume.hasSave(for: mac) {
                        note = suspended
                        return
                    }
                    mac.updatingOS = nil
                    machines.update(mac)
                    note = nil
                }
                .buttonStyle(DeskButtonStyle())
                .disabled(machines.busy)
            } else {
                Button("Get Ready to Update macOS") { getReady() }
                    .buttonStyle(DeskButtonStyle())
                    .disabled(machines.busy)
                Text("Without this, Software Update stops at “Failed to personalize the software update”. It takes a snapshot first, and starts the Mac as the virtual model it was installed as, which Apple signs updates for. A new macOS may not run in Henge: if it doesn't, go back to the snapshot.")
                    .font(.system(size: 13)).foregroundStyle(Desk.dim)
            }
            if let note { Text(note).font(.system(size: 13)).foregroundStyle(Desk.text) }
        }
        .padding(17)
        .deskCard()
    }

    private var suspended: String { L("This Mac is suspended. Open it and choose Shut Down macOS first.") }

    private func getReady() {
        if InstantResume.hasSave(for: mac) {
            note = suspended
            return
        }
        Task {
            do {
                mac = try await machines.getReadyToUpdate(mac)
                note = nil
            } catch { note = error.localizedDescription }
        }
    }
}
