import SwiftUI

/// Commands to type on the Mac with a tap.
@MainActor
final class CommandLibrary: ObservableObject {
    static let shared = CommandLibrary()

    struct Command: Codable, Identifiable, Equatable {
        var id = UUID()
        var title = ""
        var text = ""
        /// Press Return after it. Henge can't see what has the keyboard, so this is off unless asked for.
        var run = false
    }

    private static let key = "henge.commands"
    @Published var all: [Command] {
        didSet { if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: Self.key) } }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode([Command].self, from: data) {
            all = saved
        } else {
            all = [
                Command(title: L("Keep the Mac awake"), text: "caffeinate -dims"),
                Command(title: L("Free space"), text: "df -h /"),
                Command(title: L("What uses the processor"), text: "top -o cpu"),
            ]
        }
    }

    /// Puts it at the Mac's cursor: pasted when sharing is set up there, else typed.
    func send(_ command: Command) {
        PasteToMac.shared.put(command.text, thenReturn: command.run)
    }
}

/// Settings, Session controls, My commands; also from the session's button.
struct CommandLibraryView: View {
    @ObservedObject private var library = CommandLibrary.shared
    @State private var editing: CommandLibrary.Command?

    var body: some View {
        List {
            Section {
                ForEach(library.all) { command in
                    Button { editing = command } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(command.title.isEmpty ? command.text : command.title).foregroundStyle(Desk.text)
                            Text(command.text).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                .onMove { library.all.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { library.all.remove(atOffsets: $0) }
                Button { editing = CommandLibrary.Command() } label: { Label("New command", systemImage: "plus") }
            } footer: {
                Text("In a session, the commands button of the controls puts one at the Mac's cursor: click in Terminal first. Don't keep passwords or tokens here; they are saved as plain text.")
            }
        }
        .navigationTitle("My commands")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .sheet(item: $editing) { command in
            CommandEditor(command: command) { changed in
                if let i = library.all.firstIndex(where: { $0.id == changed.id }) { library.all[i] = changed } else { library.all.append(changed) }
            }
        }
    }
}

private struct CommandEditor: View {
    @State var command: CommandLibrary.Command
    let save: (CommandLibrary.Command) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $command.title)
                Section("Command") {
                    TextField("Command", text: $command.text, axis: .vertical)
                        .font(.system(size: 14, design: .monospaced))
                        .lineLimit(3...12)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Toggle("Press Return after it", isOn: $command.run)
                } footer: {
                    Text("It runs at once, wherever the Mac's cursor is. Henge can't check that it is in Terminal.")
                }
            }
            .navigationTitle("Command")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        // iOS turns straight quotes and double dashes into typographic ones, which a shell doesn't know.
                        for (fancy, plain) in [("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{2018}", "'"), ("\u{2019}", "'"), ("\u{2014}", "--")] {
                            command.text = command.text.replacingOccurrences(of: fancy, with: plain)
                        }
                        save(command)
                        dismiss()
                    }
                    .disabled(command.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
