import SwiftUI
import UniformTypeIdentifiers

/// The ways a model can get into the library — one enum so the add menu, the empty state,
/// the header chips and the help sheet all trigger exactly the same flows.
enum AddAction: Hashable {
    case files, link, paste, folder, create, scan, help
}

/// "Modelle hinzufügen": every import path in one place, plus an explanation of the ways that
/// work from *outside* the app (share sheet, AirDrop, Finder), which users never discovered.
struct AddModelSheet: View {
    let onSelect: (AddAction) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(spacing: 10) {
                        tile(.files, "Aus Dateien wählen", "iCloud Drive, Auf meinem iPhone, Downloads – auch mehrere oder ZIP-Archive", "doc.badge.plus", .blue)
                        tile(.link, "Von einem Link laden", "Direktlink zu einer STL-, 3MF-, OBJ- oder ZIP-Datei einfügen", "link", .teal)
                        tile(.paste, "Aus Zwischenablage einfügen", "Kopierte Datei oder Link einsetzen", "doc.on.clipboard", .indigo)
                        tile(.folder, "Ordner verknüpfen", "Ordner wird dauerhaft beobachtet – neue Dateien erscheinen automatisch", "folder.badge.plus", .orange)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Selbst gestalten")
                            .font(.headline)
                            .padding(.leading, 4)
                        tile(.create, "Modell erstellen", "Mit Grundformen in Millimetern konstruieren", "cube.transparent.fill", .pink)
                        if ObjectCaptureCoordinator.isSupported {
                            tile(.scan, "Objekt scannen", "Reales Objekt mit LiDAR erfassen", "viewfinder", .green)
                        }
                    }

                    ImportTipsSection()
                }
                .padding()
            }
            .background(VaultBackground())
            .navigationTitle("Modelle hinzufügen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func tile(_ action: AddAction, _ title: String, _ subtitle: String, _ icon: String, _ tint: Color) -> some View {
        ActionTile(title, subtitle: subtitle, systemImage: icon, tint: tint) {
            onSelect(action)
            dismiss()
        }
    }
}

/// Explains the import routes that start in other apps.
struct ImportTipsSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Weitere Wege")
                .font(.headline)
            tip("square.and.arrow.up", "Teilen-Menü",
                "In Safari, Mail, WhatsApp oder der Dateien-App auf eine 3D-Datei tippen → Teilen → „ModelVault“. Die Datei landet sofort in der Bibliothek.")
            tip("airplayaudio", "AirDrop",
                "Vom Mac per AirDrop senden und „ModelVault“ als Ziel-App wählen.")
            tip("arrow.down.doc", "Downloads von Printables & Thingiverse",
                "Heruntergeladene ZIP-Archive einfach importieren – ModelVault entpackt alle Modelle automatisch.")
            tip("laptopcomputer", "Mac oder PC",
                "iPhone per Kabel verbinden, im Finder unter „Dateien“ → ModelVault Dateien hineinziehen. Oder in der Dateien-App unter „Auf meinem iPhone → ModelVault“ ablegen.")
            tip("hand.draw", "Drag & Drop",
                "Auf dem iPad Dateien aus der Dateien-App direkt in die Bibliothek ziehen.")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func tip(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct LinkImportSheet: View {
    let onImport: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…/modell.stl", text: $link)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .submitLabel(.go)
                        .onSubmit(submit)
                        .accessibilityIdentifier("linkField")
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { link = first }
                    }
                } footer: {
                    Text("Funktioniert mit Direktlinks zu .stl, .3mf, .obj, .usdz, .ply oder .zip. Bei Printables oder Thingiverse lange auf den Download-Knopf drücken und „Link kopieren“ wählen. Die Datei wird direkt von dieser Adresse geladen – ModelVault überträgt keine Daten an Dritte.")
                }
            }
            .navigationTitle("Von Link laden")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Laden", action: submit)
                        .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }

    private func submit() {
        let value = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        onImport(value)
        dismiss()
    }
}

/// Small single-text-field sheet for renaming models and naming collections.
struct TextPromptSheet: View {
    let title: String
    let placeholder: String
    let actionTitle: String
    let onSubmit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool

    init(title: String, placeholder: String = "Name", initialText: String = "", actionTitle: String = "Sichern", onSubmit: @escaping (String) -> Void) {
        self.title = title
        self.placeholder = placeholder
        self.actionTitle = actionTitle
        self.onSubmit = onSubmit
        _text = State(initialValue: initialText)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(placeholder, text: $text)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit(submit)
                    .accessibilityIdentifier("textPromptField")
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(actionTitle, action: submit)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("textPromptSubmit")
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.height(200)])
    }

    private func submit() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        onSubmit(text)
        dismiss()
    }
}

struct RenameSheet: View {
    let model: ModelFile
    let onRename: (String) -> Void

    var body: some View {
        TextPromptSheet(title: "Umbenennen", initialText: model.displayName, onSubmit: onRename)
    }
}

struct NoteSheet: View {
    let model: ModelFile
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool

    init(model: ModelFile, note: String, onSave: @escaping (String) -> Void) {
        self.model = model
        self.onSave = onSave
        _text = State(initialValue: note)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .focused($focused)
                        .frame(minHeight: 140)
                        .accessibilityIdentifier("noteEditor")
                } footer: {
                    Text("Zum Beispiel Druckeinstellungen, Material, Quelle oder Lizenz. Notizen sind durchsuchbar.")
                }
            }
            .navigationTitle("Notiz zu „\(model.displayName)“")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Sichern") {
                        onSave(text)
                        dismiss()
                    }
                    .accessibilityIdentifier("noteSave")
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}
