import SwiftUI

/// Commands to type on the Mac with a tap.
@MainActor
final class CommandLibrary: ObservableObject {
    static let shared = CommandLibrary()

    struct Command: Codable, Identifiable, Equatable {
        var id = UUID()
        var title = ""
        var text = ""
        /// Leave it at the prompt, to be finished or looked at before Return.
        var onlyType: Bool?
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

    /// The one on its way to the Mac.
    @Published private(set) var sending: UUID?
    /// Terminal is being opened.
    @Published private(set) var opening = false

    /// Opens a new Terminal window on the Mac, ready to be typed into.
    func openTerminal() async {
        guard !opening, sending == nil else { return }
        opening = true
        defer { opening = false }
        if await !MacHelper.shared.terminal(new: true) { explain() }
    }

    /// Types it in Terminal and presses Return. Terminal is brought to the front first; if that can't be made sure of,
    /// nothing is typed: Return could run or send something elsewhere.
    func send(_ command: Command) async {
        guard sending == nil, !opening else { return }
        sending = command.id
        defer { sending = nil }
        guard await MacHelper.shared.terminal(new: false) else { return explain() }
        await PasteToMac.shared.put(command.text.trimmingCharacters(in: .newlines), thenReturn: command.onlyType != true)
    }

    private func explain() {
        PasteToMac.shared.show(MacHelper.shared.reachable
            ? L("Terminal didn't come to the front on the Mac. Open it there and try again.")
            : L("This needs the newest helper on the Mac: tap Mac tools, Type the Set Up Command, once."))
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
                Text("In a session, the commands button of the controls opens Terminal on the Mac and shows these: a tap runs one there. Don't keep passwords or tokens here; they are saved as plain text.")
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
                    Toggle("Only type it, without Return", isOn: Binding(get: { command.onlyType == true }, set: { command.onlyType = $0 ? true : nil }))
                } footer: {
                    Text("Otherwise it runs as soon as you tap it. If it asks for a password, type it on the Mac yourself.")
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

/// Over the running Mac: the saved commands, which stay there to be tapped one after another.
struct CommandPanel: View {
    @ObservedObject private var library = CommandLibrary.shared
    let edit: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("My commands").font(.system(size: 16, weight: .semibold))
                if library.opening { ProgressView().padding(.leading, 6) }
                Spacer()
                button("macwindow.badge.plus", "New Terminal window") { Task { await library.openTerminal() } }
                button("pencil", "Edit commands", edit)
                button("xmark", "Close", close)
            }
            .padding(.leading, 14).padding(.trailing, 4).padding(.top, 4)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(library.all) { command in
                        Button { Task { await library.send(command) } } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(command.title.isEmpty ? command.text : command.title).font(.system(size: 15, weight: .medium)).lineLimit(1)
                                    Text(command.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 6)
                                if library.sending == command.id { ProgressView() }
                                else { Image(systemName: command.onlyType == true ? "character.cursor.ibeam" : "return").foregroundStyle(.secondary) }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(library.sending != nil || library.opening)
                    }
                }
                .padding(8)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .deskGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func button(_ symbol: String, _ title: LocalizedStringKey, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 40, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
