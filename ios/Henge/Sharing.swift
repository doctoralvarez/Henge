import SwiftUI
import UIKit

/// What a running Mac shares with this device: the Shared folder in Files, and the clipboard. The Mac mounts
/// the folder and follows the clipboard through a small helper (host/share.c, tools/henge-agent.m).
enum Sharing {
    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Shared", isDirectory: true)
    }

    static let setUpCommand = "curl -s http://10.0.2.4/.henge/install | sh"
    /// Less background work and drawing in macOS (host/share.c, lighten_script), and back.
    static let lightenCommand = "curl -s http://10.0.2.4/.henge/lighten | sh"
    static let unlightenCommand = "curl -s http://10.0.2.4/.henge/unlighten | sh"

    /// Before a Mac starts.
    static func prepare() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A Unix socket's path can't be long, so the short temporary folder.
        let socket = (NSTemporaryDirectory() as NSString).appendingPathComponent("s.sock")
        henge_vm_share(folder.path, socket, Bundle.main.path(forResource: "henge-agent", ofType: "gz"))
    }

    /// The helper asks the server for news at most 25 s apart.
    static var helperRunning: Bool {
        let seen = henge_share_agent_seen()
        return seen >= 0 && seen < 40
    }

    /// What is copied on the Mac is copied here too. The other way is PasteToMac, when asked: iOS
    /// asks for permission when an app reads the clipboard.
    static func followMacClipboard() async {
        while !Task.isCancelled {
            if let text = henge_share_take_clipboard() {
                UIPasteboard.general.string = String(cString: text)
                free(text)
            }
            var length = 0
            if let png = henge_share_take_image(&length) {
                // As the file's own bytes, so nothing is lost and it isn't decoded here.
                UIPasteboard.general.setData(Data(bytesNoCopy: png, count: length, deallocator: .free), forPasteboardType: "public.png")
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// Types the set up command at the Mac's cursor, and stops there: the person using the Mac presses Return.
    /// Henge can't see what has the keyboard, so it must not submit anything by itself. Opening Terminal for them
    /// through Spotlight was tried: when Spotlight was slow the text went to a web search, and it could as easily
    /// have gone to a chat.
    static func typeSetUpCommand() async {
        await Keys.typeSlowly(setUpCommand)
    }
}

/// The paste button: what this device has copied goes to the Mac's cursor. The system's own PasteButton hides itself when
/// it thinks there is nothing to paste and doesn't always come back (Leviidev/Henge#226), so this is an ordinary button.
/// The price is iOS's question, until Paste from Other Apps is set to Allow for Henge in the Settings app.
@MainActor
final class PasteToMac: ObservableObject {
    static let shared = PasteToMac()
    @Published private(set) var busy = false
    @Published private(set) var note: String?
    private var noteCount = 0
    /// Set once a Mac here has had the helper, so a Mac that is still starting it is waited for.
    private static let helperKnownKey = "henge.sharing.helperKnown"

    func paste() {
        guard !busy else { return }
        let board = UIPasteboard.general
        if !board.hasStrings, !board.hasURLs, board.hasImages {
            pasteImage(board)
            return
        }
        guard let text = board.string ?? board.url?.absoluteString, !text.isEmpty else {
            show(board.hasStrings || board.hasURLs
                 ? L("iOS didn't allow it. In Settings, Apps, Henge, set Paste from Other Apps to Allow.")
                 : L("There is nothing to paste. Copy something first."))
            return
        }
        busy = true
        Task {
            await send(text)
            busy = false
        }
    }

    /// Text of Henge's own at the Mac's cursor, with a Return after it if asked.
    @discardableResult
    func put(_ text: String, thenReturn: Bool) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        guard await send(text) else { return false }
        if thenReturn {
            try? await Task.sleep(nanoseconds: 500_000_000) // the paste first
            Keys.press(Keys.enter)
        }
        return true
    }

    /// A picture, as PNG. Only a helper that knows pictures can take it: there is no typing one.
    private func pasteImage(_ board: UIPasteboard) {
        let seen = henge_share_image_seen()
        guard seen >= 0, seen < 40 else {
            show(L("To paste pictures, set up sharing on the Mac again: Details, Sharing."))
            return
        }
        busy = true
        Task {
            defer { busy = false }
            let ready = board.data(forPasteboardType: "public.png"), image = ready == nil ? board.image : nil
            let png = await Task.detached(priority: .userInitiated) { ready ?? image?.pngData() }.value
            guard let png, png.count <= 64 << 20 else {
                show(L("This picture can't be pasted."))
                return
            }
            png.withUnsafeBytes { henge_share_set_image($0.baseAddress, $0.count) }
            guard await wait(30, { henge_share_image_delivered() != 0 }) else {
                show(L("The Mac didn't take the picture in time. Try again."))
                return
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
            AppSwitcher.shared.finish()
            StickyKeys.shared.releaseAll()
            Keys.chord(Keys.command, "v")
        }
    }

    @discardableResult private func send(_ text: String) async -> Bool {
        if !Sharing.helperRunning && UserDefaults.standard.bool(forKey: Self.helperKnownKey) {
            _ = await wait(10) { Sharing.helperRunning }
        }
        guard Sharing.helperRunning else {
            // Typed, as far as the keyboard can: a Return could send or run something half way.
            guard Keys.canType(text) else {
                show(L("This text needs sharing set up on the Mac: see Details, Sharing."))
                return false
            }
            AppSwitcher.shared.finish()
            StickyKeys.shared.releaseAll()
            await Keys.typeSlowly(text)
            return true
        }
        UserDefaults.standard.set(true, forKey: Self.helperKnownKey)
        henge_share_set_clipboard(text)
        // Not before the Mac has it, or Command-V would paste what it had before.
        guard await wait(15, { henge_share_clipboard_delivered() != 0 }) else {
            show(L("The Mac didn't take the text in time. Try again."))
            return false
        }
        try? await Task.sleep(nanoseconds: 400_000_000) // the helper has it; now onto the Mac's clipboard
        AppSwitcher.shared.finish()
        StickyKeys.shared.releaseAll()
        Keys.chord(Keys.command, "v")
        return true
    }

    private func wait(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }

    /// A few words over the Mac's screen for a moment.
    func show(_ text: String) {
        note = text
        noteCount += 1
        let mine = noteCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if self.noteCount == mine { self.note = nil } }
    }
}
