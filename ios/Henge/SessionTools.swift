import SwiftUI

/// A button of the session's controls.
enum SessionTool: String, CaseIterable, Identifiable, Codable {
    case hide, keyboard, paste, apps, quit, zoom, build, spotlight, missionControl, screenshot, forceQuit, commands, tools, details, power
    var id: String { rawValue }

    var title: String {
        switch self {
        case .hide: return L("Hide controls")
        case .keyboard: return L("Keyboard")
        case .paste: return L("Paste into the Mac")
        case .apps: return L("Switch apps (⌘⇥)")
        case .quit: return L("Quit app (⌘Q)")
        case .zoom: return L("Zoom")
        case .build: return L("Build mode")
        case .spotlight: return L("Spotlight (⌘ Space)")
        case .missionControl: return L("Mission Control (⌃↑)")
        case .screenshot: return L("Screenshot (⇧⌘5)")
        case .forceQuit: return L("Force Quit (⌥⌘⎋)")
        case .commands: return L("My commands")
        case .tools: return L("Mac tools")
        case .details: return L("Details")
        case .power: return L("Shut down")
        }
    }

    var symbol: String {
        switch self {
        case .hide: return "eye.slash"
        case .keyboard: return "keyboard"
        case .paste: return "doc.on.clipboard"
        case .apps: return "rectangle.on.rectangle"
        case .quit: return "xmark.square"
        case .zoom: return "plus.magnifyingglass"
        case .build: return "hammer"
        case .spotlight: return "magnifyingglass"
        case .missionControl: return "rectangle.3.group"
        case .screenshot: return "camera.viewfinder"
        case .forceQuit: return "exclamationmark.octagon"
        case .commands: return "terminal"
        case .tools: return "wrench.and.screwdriver"
        case .details: return "info.circle"
        case .power: return "power"
        }
    }

    /// The way out of a session can be moved, not taken away.
    var alwaysShown: Bool { self == .power }
}

/// Which buttons the session's controls have, in what order and where.
@MainActor
final class SessionToolbar: ObservableObject {
    static let shared = SessionToolbar()
    enum Place: String, CaseIterable, Identifiable {
        case top, topLeading, topTrailing, bottom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .top: return L("Top")
            case .topLeading: return L("Top left")
            case .topTrailing: return L("Top right")
            case .bottom: return L("Bottom")
            }
        }
    }
    static let standard: [SessionTool] = [.hide, .keyboard, .paste, .apps, .quit, .zoom, .details, .power]
    private static let toolsKey = "henge.controls.tools", placeKey = "henge.controls.place"

    @Published var tools: [SessionTool] { didSet { UserDefaults.standard.set(tools.map(\.rawValue), forKey: Self.toolsKey) } }
    @Published var place: Place { didSet { UserDefaults.standard.set(place.rawValue, forKey: Self.placeKey) } }
    var unused: [SessionTool] { SessionTool.allCases.filter { !tools.contains($0) } }

    private init() {
        let defaults = UserDefaults.standard
        var saved = (defaults.stringArray(forKey: Self.toolsKey) ?? []).compactMap(SessionTool.init)
        if saved.isEmpty { saved = Self.standard }
        for tool in SessionTool.allCases where tool.alwaysShown && !saved.contains(tool) { saved.append(tool) }
        tools = saved
        place = defaults.string(forKey: Self.placeKey).flatMap(Place.init) ?? .top
    }

    func reset() {
        tools = Self.standard
        place = .top
    }
}

/// Settings, Session controls.
struct SessionToolbarEditor: View {
    @ObservedObject private var bar = SessionToolbar.shared

    var body: some View {
        List {
            Section {
                Picker("Place", selection: $bar.place) {
                    ForEach(SessionToolbar.Place.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("With the device on its side. Upright, the controls are under the Mac's screen.")
            }
            Section("In the bar") {
                ForEach(bar.tools) { tool in
                    Label(tool.title, systemImage: tool.symbol).deleteDisabled(tool.alwaysShown)
                }
                .onMove { bar.tools.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { bar.tools.remove(atOffsets: $0) }
            }
            if !bar.unused.isEmpty {
                Section("More buttons") {
                    ForEach(bar.unused) { tool in
                        HStack {
                            Label(tool.title, systemImage: tool.symbol)
                            Spacer()
                            Button { withAnimation { bar.tools.insert(tool, at: max(bar.tools.count - 1, 0)) } } label: {
                                Image(systemName: "plus.circle.fill").foregroundStyle(.green).font(.title3)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L("Add %@", tool.title))
                        }
                    }
                }
            }
            Section { Button("Restore the standard bar") { withAnimation { bar.reset() } } }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Session controls")
        .navigationBarTitleDisplayMode(.inline)
    }
}
