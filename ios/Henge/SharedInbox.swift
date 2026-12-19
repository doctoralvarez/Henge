import SwiftUI
import UniformTypeIdentifiers

/// Files sent to Henge from another app's Share sheet (or "Open in"): they go to the folder the Mac shares.
@MainActor
final class SharedInbox: ObservableObject {
    static let shared = SharedInbox()
    @Published private(set) var note: String?
    private var count = 0

    func receive(_ url: URL) {
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try Self.store(url) } }.value
            switch result {
            case let .success(name): say(L("“%@” is in the Mac's Henge folder.", name))
            case let .failure(error): say(L("“%@” could not be sent: %@", url.lastPathComponent, error.localizedDescription))
            }
        }
    }

    /// Files dragged onto the Mac's screen from another app. Each is copied before its provider takes it back.
    func receive(_ providers: [NSItemProvider]) {
        for provider in providers {
            guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .item) == true }) else { continue }
            provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, _, error in
                let result: Result<String, Error> = Result {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    return try Self.store(url)
                }
                let name = url?.lastPathComponent ?? provider.suggestedName ?? L("The file")
                Task { @MainActor in
                    switch result {
                    case let .success(name): SharedInbox.shared.say(L("“%@” is in the Mac's Henge folder.", name))
                    case let .failure(error): SharedInbox.shared.say(L("“%@” could not be sent: %@", name, error.localizedDescription))
                    }
                }
            }
        }
    }

    private func say(_ text: String) {
        HengeLog.log("inbox", text)
        note = text
        PasteToMac.shared.show(text) // over a running Mac
        count += 1
        let mine = count
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if self.count == mine { self.note = nil } }
    }

    /// Copies it in under a free name. Returns the name.
    nonisolated private static func store(_ url: URL) throws -> String {
        let files = FileManager.default
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        try files.createDirectory(at: Sharing.folder, withIntermediateDirectories: true)
        if url.deletingLastPathComponent().standardizedFileURL == Sharing.folder.standardizedFileURL { return url.lastPathComponent } // there already
        let stem = url.deletingPathExtension().lastPathComponent, kind = url.pathExtension
        var target = Sharing.folder.appendingPathComponent(url.lastPathComponent)
        var n = 2
        while files.fileExists(atPath: target.path) {
            target = Sharing.folder.appendingPathComponent(kind.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(kind)")
            n += 1
        }
        var failure: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { source in
            do { try files.copyItem(at: source, to: target) } catch { thrown = error }
        }
        if let error = thrown ?? failure { throw error }
        // iOS leaves its own copy here when it doesn't open the file in place.
        if url.path.contains("/Documents/Inbox/") { try? files.removeItem(at: url) }
        return target.lastPathComponent
    }
}

/// Takes files dropped on a running Mac's screen.
struct MacFileDrop: ViewModifier {
    let allowed: Bool
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if over {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Desk.accentLight, lineWidth: 4)
                        .overlay { Label("Drop to send to the Mac's Henge folder", systemImage: "tray.and.arrow.down.fill")
                            .font(.headline).foregroundStyle(.white).padding(18).deskGlass(in: Capsule()) }
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.item], isTargeted: $over) { providers in
                guard allowed, !providers.isEmpty else { return false }
                SharedInbox.shared.receive(providers)
                return true
            }
    }
}
