import SwiftUI

/// One Mac: what it has, and what can be done with it.
struct MacSettingsView: View {
    @ObservedObject private var machines = Machines.shared
    @Environment(\.dismiss) private var dismiss
    @State private var mac: VirtualMac
    @State private var confirmDelete = false
    @State private var movingExport = false
    @State private var askingAboutAccount = false
    @State private var growTo: Int?
    @State private var growing = false
    @State private var pickingBackup = false
    @State private var confirmCompact = false
    @State private var lastBackup: Date?
    @State private var note: String?        // how the last backup went,
    @State private var compactNote: String? // and the last compacting
    @State private var confirmPanicClear = false // fork 0.6.14: crash report kept in auxiliary.bin
    @State private var confirmPanicRestore = false
    @State private var panicNote: String?
    @AppStorage(Backups.remindKey) private var remind = true
    @AppStorage("henge.cpus") private var cpus = 4

    init(mac: VirtualMac) { _mac = State(initialValue: mac) }

    private var accountSheet: some View {
        AccountCompatibilitySheet { save() }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                DeskHeading("Name")
                TextField("Name", text: $mac.name)
                    .font(.system(size: 16))
                    .submitLabel(.done)
                    .padding(.horizontal, 17)
                    .padding(.vertical, 14)
                    .deskCard()
                    .onSubmit(save)

                DeskHeading("Memory")
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(mac.ramMB / 1024) GB").font(.system(size: 26, weight: .bold))
                        Spacer()
                        Text(Entitlements.increasedMemory ? "Outside the app's limit once JIT is on" : "Used from free storage if needed")
                            .font(.system(size: 13)).foregroundStyle(Desk.dim).multilineTextAlignment(.trailing)
                    }
                    Stepper("Memory", value: Binding(get: { mac.ramMB / 1024 }, set: { mac.ramMB = $0 * 1024; save() }), in: Device.memoryChoices)
                        .font(.system(size: 16))
                    if let note = Device.memoryNote(mac.ramMB / 1024) {
                        Text(L(note)).font(.system(size: 13)).foregroundStyle(Desk.dim)
                    }
                }
                .padding(17)
                .deskCard()

                DeskHeading("Processors")
                Stepper(value: $cpus, in: 1...6) {
                    HStack {
                        Text("CPUs").font(.system(size: 16))
                        Spacer()
                        Text("\(cpus)").font(.system(size: 16, weight: .semibold))
                    }
                }
                .padding(.horizontal, 17)
                .padding(.vertical, 10)
                .deskCard()

                DeskHeading("About This Mac")
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(get: { mac.reportHostIdentity ?? false }, set: {
                        mac.reportHostIdentity = $0
                        if !$0 { mac.reportHostModelID = false }
                        save()
                    })) {
                        Text("Report this \(Device.name)").font(.system(size: 16))
                    }
                    Text("The Mac says it is \(Device.marketingName)\(Device.chipName.map { L(" with the %@ chip", $0) } ?? ""). Changes apply the next time this Mac starts.")
                        .font(.system(size: 13)).foregroundStyle(Desk.dim)
                    if mac.reportHostIdentity == true {
                        Toggle(isOn: Binding(get: { mac.reportHostModelID ?? false }, set: { mac.reportHostModelID = $0; save() })) {
                            Text("Also report a model identifier").font(.system(size: 16))
                        }
                        Text("Reports \(Device.snappedModelIdentifier(forOS: mac.osName)) so this Mac shows a matching icon; the name stays \(Device.marketingName). Snaps to the newest \(Device.name) this macOS recognises. Experimental: macOS keys some hardware decisions off the model.")
                            .font(.system(size: 13)).foregroundStyle(Desk.dim)
                    }
                }
                .padding(17)
                .deskCard()

                DeskHeading("Mac Hardware Identity")
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        ForEach(MacHardwareIdentity.presets) { preset in
                            let selected = mac.resolvedModelID == preset.modelID && mac.resolvedProductName == preset.productName
                            Button(preset.title) {
                                mac.hardwareProductName = preset.productName
                                mac.hardwareModelID = preset.modelID
                                mac.hardwareBoardID = preset.boardID
                                mac.hardwareChipName = preset.chipName
                                mac.hardwareMLB = MacHardwareIdentity.generateMLB(serial: mac.resolvedSerial, boardID: preset.boardID)
                                save()
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(selected ? Desk.accent : Desk.raised.opacity(0.6), in: Capsule())
                            .foregroundStyle(selected ? Color.white : Desk.text)
                        }
                    }

                    identityField(title: "Model Name", text: Binding(
                        get: { mac.hardwareProductName ?? MacHardwareIdentity.defaultProductName },
                        set: { mac.hardwareProductName = String($0.prefix(23)); save() }), monospaced: false)

                    HStack(spacing: 10) {
                        identityField(title: "Model ID", text: Binding(
                            get: { mac.hardwareModelID ?? MacHardwareIdentity.defaultModelID },
                            set: { mac.hardwareModelID = String($0.prefix(13)); save() }), monospaced: true)
                        identityField(title: "Board ID", text: Binding(
                            get: { mac.hardwareBoardID ?? MacHardwareIdentity.defaultBoardID },
                            set: { mac.hardwareBoardID = String($0.prefix(16)); save() }), monospaced: true)
                    }

                    identityField(title: "Processor / Chip", text: Binding(
                        get: { mac.hardwareChipName ?? MacHardwareIdentity.defaultChipName },
                        set: { mac.hardwareChipName = String($0.prefix(31)); save() }), monospaced: false)

                    identityField(title: "Serial Number", text: Binding(
                        get: { mac.hardwareSerial ?? mac.resolvedSerial },
                        set: { mac.hardwareSerial = String($0.uppercased().prefix(20)); save() }), monospaced: true)

                    identityField(title: "Board Serial (MLB)", text: Binding(
                        get: { mac.hardwareMLB ?? mac.resolvedMLB },
                        set: { mac.hardwareMLB = String($0.uppercased().prefix(24)); save() }), monospaced: true)

                    identityField(title: "Ethernet MAC (en0)", text: Binding(
                        get: { mac.hardwareMacAddress ?? mac.resolvedMacAddress },
                        set: { mac.hardwareMacAddress = String($0.uppercased().prefix(17)); save() }), monospaced: true)

                    HStack {
                        Text("ECID (Boot Signature)").font(.system(size: 13)).foregroundStyle(Desk.dim)
                        Spacer()
                        Text(mac.formattedECID).font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Desk.text).textSelection(.enabled)
                    }
                    .padding(.top, 2)

                    divider.padding(.vertical, 2)

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        mac.regenerateHardwareIdentity(resetECID: false)
                        save()
                    } label: {
                        Label("Regenerate Serial, MLB & MAC", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.accentLight)
                    }

                    Text("A Mac reports these instead of \"Apple Virtual Machine 1\", and Apple's servers read them as one machine. The ECID is left alone: it is the one the disk was installed under. Changes apply the next time this Mac starts.")
                        .font(.system(size: 13)).foregroundStyle(Desk.dim)
                }
                .padding(17)
                .deskCard()

                DeskHeading("Apple Account")
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(get: { AccountCompatibility.isAccepted }, set: { wantsAccount in
                        if wantsAccount { askingAboutAccount = true } else { AccountCompatibility.isAccepted = false }
                    })) {
                        Text("Sign in to iCloud inside this Mac").font(.system(size: 16))
                    }
                    Text(AccountCompatibility.isAccepted
                         ? "On. Apple's account services see this Mac as a real Mac. May breach Apple's terms and put the account at risk."
                         : "Off. iCloud, the App Store and Family Sharing will not sign in from inside this Mac.")
                        .font(.system(size: 13)).foregroundStyle(Desk.dim)
                    if AccountCompatibility.isAccepted {
                        Text("Changes apply the next time this Mac starts.").font(.system(size: 13)).foregroundStyle(Desk.dim)
                    }
                }
                .padding(17)
                .deskCard()

                if Device.fittingScreen.height != 1080 {
                    DeskHeading("Screen")
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Screen", selection: Binding(get: {
                            if mac.isRetina { return "retina" }
                            if mac.screen.width == Device.performanceScreen.width,
                               mac.screen.height == Device.performanceScreen.height { return "performance" }
                            if mac.screen.width == 1920, mac.screen.height == 1080 { return "wide" }
                            return "fit"
                        }, set: { choice in
                            mac.retina = choice == "retina"
                            switch choice {
                            case "retina": break
                            case "performance": (mac.screenWidth, mac.screenHeight) = Device.performanceScreen
                            case "wide": (mac.screenWidth, mac.screenHeight) = (1920, 1080)
                            default: (mac.screenWidth, mac.screenHeight) = Device.fittingScreen
                            }
                            save()
                        })) {
                            if Device.isPad {
                                Text("Retina").tag("retina")
                                Text("Performance").tag("performance")
                            }
                            Text("Fit this \(Device.name)").tag("fit")
                            Text("16:9").tag("wide")
                        }
                        .pickerStyle(.segmented)
                        Text("\(mac.screen.width) × \(mac.screen.height). \(Device.isPad ? L("Performance renders about 30% fewer pixels.") + " " : "")Changes apply the next time this Mac starts.")
                            .font(.system(size: 13)).foregroundStyle(Desk.dim)
                    }
                    .padding(17)
                    .deskCard()
                }

                DeskHeading("Storage")
                VStack(spacing: 11) {
                    HStack {
                        Text("\(ByteText.string(UInt64(max(mac.bytesUsed, 0)))) used").font(.system(size: 16))
                        Spacer()
                        Text("of \(ByteText.string(UInt64(max(mac.diskBytes, 0))))").font(.system(size: 16)).foregroundStyle(Desk.dim)
                    }
                    DeskBar(fraction: Double(mac.bytesUsed) / Double(max(mac.diskBytes, 1)))
                    let sizes = DiskGrowth.choices(currentBytes: mac.diskBytes)
                    if !sizes.isEmpty {
                        Menu {
                            ForEach(sizes, id: \.self) { gib in Button("\(gib) GiB") { growTo = gib } }
                        } label: {
                            Text("Make the Disk Larger…")
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.accentLight)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text("Disks can only grow. Afterwards, start the Mac and run this in its Terminal so macOS uses the new space: \(DiskGrowth.guestCommand)")
                            .font(.system(size: 13)).foregroundStyle(Desk.dim)
                    }
                    Button { confirmCompact = true } label: {
                        Text("Give Back Free Space…")
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.accentLight)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(machines.busy)
                    if let compactNote {
                        Text(compactNote).font(.system(size: 13)).foregroundStyle(Desk.text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Files deleted in macOS go on taking room here until you do this.")
                        .font(.system(size: 13)).foregroundStyle(Desk.dim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(17)
                .deskCard()

                DeskHeading("macOS Update")
                MacUpdateCard(mac: $mac)

                DeskHeading("Snapshots")
                MacSnapshotsCard(mac: $mac)
                    .id(mac.updatingOS) // getting ready to update takes one: read them again

                DeskHeading("Backup")
                backup

                DeskHeading("Manage")
                manage
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .deskColumn()
        }
        .background(Desk.page)
        .navigationTitle(mac.name)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear(perform: save)
        .sheet(isPresented: $askingAboutAccount) { accountSheet }
        .navigationBarBackButtonHidden(growing || machines.working != nil)
        .toolbar(growing || machines.working != nil ? .hidden : .automatic, for: .tabBar)
        .overlay { if growing { growingCover } else if let text = machines.working { workingCover(text) } }
        .onAppear { lastBackup = Backups.last(for: mac.id) }
        .modifier(MacDiskJobs(picking: $pickingBackup, confirming: $confirmCompact, chosen: { url in
            do { try Backups.choose(url) } catch { machines.lastError = error.localizedDescription }
            backUp(to: url)
        }, compact: compact))
        .fileMover(isPresented: $movingExport, file: machines.lastExport) { result in
            switch result {
            case .success: machines.lastExport = nil
            case .failure(let error): machines.lastError = error.localizedDescription
            }
        }
        .confirmationDialog("Make the disk \(growTo ?? 0) GiB?", isPresented: Binding(get: { growTo != nil }, set: { if !$0 { growTo = nil } }), titleVisibility: .visible) {
            Button("Make It Larger") {
                if let gib = growTo { grow(to: gib) }
                growTo = nil
            }
        } message: {
            Text("This cannot be undone and the disk cannot be made smaller, so back up first. The saved state for instant resume is discarded, so the next start boots the Mac afresh. Then start the Mac and run this in Terminal: \(DiskGrowth.guestCommand)")
        }
        .confirmationDialog("Clear the saved crash report?", isPresented: $confirmPanicClear, titleVisibility: .visible) {
            Button("Look and Clear") { clearPanic() }
        } message: {
            Text("For when the Mac says \"Your computer was restarted because of a problem\" at every start, for the same old crash. Henge looks for that report in this Mac's auxiliary storage and blanks it, after keeping a copy of the file so it can be put back. With the Mac shut down. The saved state for instant resume is discarded, so the next start boots the Mac afresh.")
        }
        .confirmationDialog("Put back the auxiliary storage?", isPresented: $confirmPanicRestore, titleVisibility: .visible) {
            Button("Put It Back") { restorePanic() }
        } message: {
            Text("The file as it was before the crash report was cleared. With the Mac shut down.")
        }
        .confirmationDialog("Delete \(mac.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                machines.delete(mac.id)
                dismiss()
            }
        } message: {
            Text("Its disk is removed from this \(Device.name).")
        }
    }

    private var backup: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Last backup").font(.system(size: 16))
                Spacer()
                Text(lastBackup?.formatted(date: .abbreviated, time: .shortened) ?? L("Never")).font(.system(size: 16)).foregroundStyle(Desk.dim)
            }
            Button("Back Up Now") {
                if let folder = Backups.folder { backUp(to: folder) }
                else if Backups.chosen { note = L("Connect the drive you chose, or choose another place.") }
                else { pickingBackup = true }
            }
            .buttonStyle(DeskButtonStyle())
            .disabled(machines.busy)
            Button("Choose another place…") { pickingBackup = true }
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.accentLight)
                .disabled(machines.busy)
            Toggle("Remind me after a week", isOn: $remind).font(.system(size: 16))
            if let note { Text(note).font(.system(size: 13)).foregroundStyle(Desk.text) }
            Text("A whole copy of this Mac in the place you choose, such as a USB-C drive (APFS or exFAT). It is compressed as far as it goes, then read back and compared, and the last two are kept. To use one, bring it in from the + button, with Henge 0.6.0 or newer. With the Mac shut down.")
                .font(.system(size: 13)).foregroundStyle(Desk.dim)
        }
        .padding(17)
        .deskCard()
    }

    private func backUp(to folder: URL) {
        Task {
            do {
                let name = try await machines.backUp(mac, to: folder)
                lastBackup = Backups.last(for: mac.id)
                note = L("Backed up as “%@”.", name)
            } catch { note = error.localizedDescription }
        }
    }

    private func compact() {
        Task {
            do {
                let freed = try await machines.compact(mac)
                compactNote = L("%@ given back to this device.", ByteText.string(freed))
            } catch { compactNote = error.localizedDescription }
        }
    }

    private func workingCover(_ text: String) -> some View {
        VStack(spacing: 14) {
            Text(text).font(.system(size: 17, weight: .semibold))
            DeskBar(fraction: machines.worked).frame(maxWidth: 320)
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                if let left = machines.workLeft { Text(left).font(.system(size: 14)).foregroundStyle(Desk.dim) }
            }
            Text(machines.canLeave ? "You can use other apps meanwhile. Don't close Henge or disconnect the drive." : "Keep Henge open and in front until it is done.")
                .font(.system(size: 14)).foregroundStyle(Desk.dim).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.page)
        .contentShape(Rectangle())
    }

    private var manage: some View {
        VStack(spacing: 0) {
            if let name = machines.exporting {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Exporting \(name)… keep Henge open").font(.system(size: 15))
                    DeskBar(fraction: machines.exported)
                }
                .padding(17)
            } else {
                row("Export", symbol: "square.and.arrow.up", tint: Desk.accentLight) { machines.export(mac) }
            }
            if let folder = machines.lastExport {
                divider
                VStack(alignment: .leading, spacing: 8) {
                    Text("Saved in Files, under Henge, Exports, \(folder.lastPathComponent). Deleting Henge deletes it too, so move it somewhere else first.")
                        .font(.system(size: 13)).foregroundStyle(Desk.dim)
                    Button("Move Out of Henge…") { movingExport = true }
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.accentLight)
                }
                .padding(17)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            divider
            // fork 0.6.14: a crash report that macOS shows at every start
            row("Clear Saved Crash Report", symbol: "exclamationmark.triangle", tint: Desk.accentLight) { confirmPanicClear = true }
            if SavedPanic.hasBackup(for: mac.aux) {
                divider
                row("Put Back Auxiliary Storage", symbol: "arrow.uturn.backward", tint: Desk.accentLight) { confirmPanicRestore = true }
            }
            if let panicNote {
                VStack(alignment: .leading) {
                    Text(panicNote).font(.system(size: 13)).foregroundStyle(Desk.dim)
                }
                .padding(.horizontal, 17)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            divider
            row("Delete this Mac", symbol: nil, tint: Desk.bad) { confirmDelete = true }
        }
        .deskCard()
    }

    private func identityField(title: String, text: Binding<String>, monospaced: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L(title)).font(.system(size: 12)).foregroundStyle(Desk.dim)
            TextField(title, text: text)
                .font(.system(size: 15, design: monospaced ? .monospaced : .default))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(Desk.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private var divider: some View { Rectangle().fill(Desk.hairline).frame(height: 0.5) }

    private func row(_ title: String, symbol: String?, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(L(title)).font(.system(size: 16)).foregroundStyle(tint)
                Spacer()
                if let symbol { Image(systemName: symbol).foregroundStyle(tint) }
            }
            .padding(.horizontal, 17)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
    }

    /// Covers the screen while the disk is changing, so the Mac cannot be started, exported or deleted meanwhile.
    private var growingCover: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text("Making the disk larger…").font(.system(size: 17, weight: .semibold))
            Text("Keep Henge open. This can take a few minutes.").font(.system(size: 14)).foregroundStyle(Desk.dim)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.page)
        .contentShape(Rectangle())
    }

    private func grow(to gib: Int) {
        guard !growing else { return }
        growing = true
        UIApplication.shared.isIdleTimerDisabled = true
        Task { @MainActor in
            do { mac = try await machines.growDisk(mac, toGiB: gib) } catch { machines.lastError = error.localizedDescription }
            UIApplication.shared.isIdleTimerDisabled = false
            growing = false
        }
    }

    /// fork 0.6.14: blank a panic kept in auxiliary.bin (see SavedPanic).
    private func clearPanic() {
        if [1, 3, 4].contains(henge_vm_state()) { panicNote = L("Shut the Mac down first."); return }
        InstantResume.discard(for: mac)
        do {
            let r = try SavedPanic.clear(aux: mac.aux)
            if r.found == 0 {
                panicNote = L("No crash report was found in the auxiliary storage; nothing was changed.")
            } else {
                panicNote = L("Cleared %d crash report(s) (%d KB). Start the Mac: the warning should not come back. If anything goes wrong, use Put Back Auxiliary Storage.", r.found, r.cleared / 1024)
            }
            HengeLog.log("machines", "saved panic in \(mac.name): found \(r.found), blanked \(r.cleared) bytes")
        } catch {
            panicNote = "\(error)"
            HengeLog.log("machines", "could not clear the saved panic of \(mac.name): \(error)")
        }
    }

    private func restorePanic() {
        if [1, 3, 4].contains(henge_vm_state()) { panicNote = L("Shut the Mac down first."); return }
        InstantResume.discard(for: mac)
        do {
            try SavedPanic.restore(aux: mac.aux)
            panicNote = L("The auxiliary storage is as it was before.")
        } catch { panicNote = "\(error)" }
    }

    private func save() {
        if mac.name.isEmpty { mac.name = "Mac" }
        machines.update(mac)
    }
}

/// Asking where a backup goes, and whether to compact. Apart, for the compiler's sake.
private struct MacDiskJobs: ViewModifier {
    @Binding var picking: Bool
    @Binding var confirming: Bool
    let chosen: (URL) -> Void
    let compact: () -> Void

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case let .success(url) = result { chosen(url) }
            }
            .confirmationDialog("Give back free space?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Give It Back") { compact() }
            } message: {
                Text("Henge lets go of the storage behind this Mac's free space. Nothing macOS still has is touched, but it works on the disk itself, so have a recent backup. Shut the Mac down from its Apple menu first.")
            }
    }
}
