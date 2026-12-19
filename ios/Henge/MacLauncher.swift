import AppIntents
import Foundation

/// Starts a Mac because Siri or a shortcut asked: turns JIT on first if it is off, as the button would.
@MainActor
final class MacLauncher: ObservableObject {
    static let shared = MacLauncher()
    struct Request: Equatable { let id = UUID(); let mac: UUID? }
    @Published private(set) var request: Request?

    func start(_ mac: UUID?) { request = Request(mac: mac) }

    /// The Mac to open once it can start, or nil.
    func prepare(_ request: Request) async -> VirtualMac? {
        let machines = Machines.shared
        defer { if self.request == request { self.request = nil } }
        guard let mac = request.mac.flatMap({ id in machines.all.first(where: { $0.id == id }) })
                ?? machines.all.max(by: { ($0.lastUsed ?? $0.added) < ($1.lastUsed ?? $1.added) }), !machines.busy else {
            HengeLog.log("intents", "no Mac to start, or its disk is busy")
            return nil
        }
        if !JITBootstrap.ready {
            HengeLog.log("intents", "turning JIT on first")
            JITCoordinator.shared.enable()
            let end = Date().addingTimeInterval(180)
            while !JITBootstrap.ready {
                guard Date() < end, !Task.isCancelled, !JITCoordinator.shared.showSetup else { return nil }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        HengeLog.log("intents", "starting \(mac.name)")
        return mac
    }
}

struct MacEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static var defaultQuery = MacEntityQuery()
    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct MacEntityQuery: EntityQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [MacEntity] {
        Machines.shared.all.filter { identifiers.contains($0.id) }.map { MacEntity(id: $0.id, name: $0.name) }
    }
    @MainActor func suggestedEntities() async throws -> [MacEntity] {
        Machines.shared.all.map { MacEntity(id: $0.id, name: $0.name) }
    }
}

struct StartMacIntent: AppIntent {
    static var title: LocalizedStringResource = "Start a Mac"
    static var description = IntentDescription("Opens Henge, turns JIT on if it is off, and starts the Mac.")
    static var openAppWhenRun = true

    @Parameter(title: "Mac", description: "The one used last, if none is chosen.")
    var mac: MacEntity?

    @Parameter(title: "Build mode", default: false)
    var buildMode: Bool

    @MainActor func perform() async throws -> some IntentResult {
        if buildMode, henge_vm_state() != 1 { UserDefaults.standard.set(true, forKey: MacMonitor.buildKey) }
        MacLauncher.shared.start(mac?.id)
        return .result()
    }
}

struct BuildModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Set build mode"
    static var description = IntentDescription("Turns Henge's build mode on or off.")

    @Parameter(title: "On", default: true)
    var on: Bool

    @MainActor func perform() async throws -> some IntentResult {
        if henge_vm_state() == 1 { MacMonitor.shared.setBuildMode(on) } else { UserDefaults.standard.set(on, forKey: MacMonitor.buildKey) }
        return .result()
    }
}

struct HengeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartMacIntent(), phrases: ["Start my Mac in \(.applicationName)", "Start \(.applicationName)"],
                    shortTitle: "Start a Mac", systemImageName: "play.fill")
        AppShortcut(intent: BuildModeIntent(), phrases: ["Set build mode in \(.applicationName)"],
                    shortTitle: "Build mode", systemImageName: "hammer")
    }
}
