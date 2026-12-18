import Foundation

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
