import SwiftUI

struct ImportHistoryView: View {
    let focusedID: UUID?
    let onOpen: (ModelFile) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var onlyProblems = false
    @State private var confirmingClear = false
    @State private var clearError: String?
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.importHistory.isEmpty {
                    ContentUnavailableView("Noch keine Importe", systemImage: "tray",
                                           description: Text("Hier erscheinen deine letzten Dateiimporte."))
                } else {
                    List {
                        Section {
                            Picker("Anzeigen", selection: $onlyProblems) {
                                Text("Alle").tag(false)
                                Text("Mit Hinweisen").tag(true)
                            }
                            .pickerStyle(.segmented)
                        }
                        Section {
                            let activities = onlyProblems ? store.importHistory.filter { $0.report.hasProblems } : store.importHistory
                            if activities.isEmpty {
                                Label("Keine Importe mit Hinweisen", systemImage: "checkmark.circle")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(activities) { activity in
                                NavigationLink(value: activity.id) {
                                    Label {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(activity.report.title).font(.headline)
                                            Text(activity.date, format: .dateTime.day().month().hour().minute())
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    } icon: {
                                        Image(systemName: activity.report.hasProblems ? "exclamationmark.circle" : "tray")
                                            .foregroundStyle(activity.report.hasProblems ? Color.orange : Color.accentColor)
                                    }
                                }
                            }
                        } footer: {
                            Text("Die letzten 20 Dateiimporte werden auf diesem Gerät gespeichert.")
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(VaultBackground())
            .navigationTitle("Importverlauf")
            .navigationDestination(for: UUID.self) { id in
                if let activity = store.importHistory.first(where: { $0.id == id }) {
                    details(activity.report)
                } else {
                    ContentUnavailableView("Import nicht mehr im Verlauf", systemImage: "clock")
                }
            }
            .toolbar {
                if !store.importHistory.isEmpty {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Verlauf leeren", systemImage: "trash") { confirmingClear = true }
                            .labelStyle(.iconOnly)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .confirmationDialog("Importverlauf leeren?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Verlauf leeren", role: .destructive) {
                do {
                    try store.clearImportHistory()
                    path.removeAll()
                } catch {
                    clearError = error.localizedDescription
                }
            }
        } message: {
            Text("Importierte Modelle bleiben in der Bibliothek.")
        }
        .alert("Verlauf konnte nicht geleert werden", isPresented: Binding(
            get: { clearError != nil }, set: { if !$0 { clearError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(clearError ?? "")
        }
        .onAppear {
            if let focusedID { path = [focusedID] }
        }
    }

    private func details(_ report: ImportReport) -> some View {
        List {
            if report.isEmpty {
                Label("Keine unterstützten Modelle im ausgewählten Ordner oder Archiv.", systemImage: "tray")
                    .foregroundStyle(.secondary)
            }
            modelSection("Importiert", urls: report.imported, icon: "checkmark.circle")
            modelSection("Bereits vorhanden", urls: report.existing, icon: "doc.on.doc")
            messageSection("Nicht unterstützte Dateien", messages: report.unsupported, icon: "doc.badge.ellipsis")
            messageSection("Fehlgeschlagen", messages: report.failures, icon: "exclamationmark.triangle")
        }
        .scrollContentBackground(.hidden)
        .background(VaultBackground())
        .navigationTitle(report.title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("importReportDetails")
    }

    @ViewBuilder
    private func modelSection(_ title: String, urls: [URL], icon: String) -> some View {
        if !urls.isEmpty {
            Section(title) {
                ForEach(Array(urls.enumerated()), id: \.offset) { _, url in
                    if let model = store.model(at: url) {
                        Button {
                            onOpen(model)
                            dismiss()
                        } label: {
                            HStack {
                                Label(url.lastPathComponent, systemImage: icon)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                    } else {
                        Label(url.lastPathComponent, systemImage: icon)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func messageSection(_ title: String, messages: [String], icon: String) -> some View {
        if !messages.isEmpty {
            Section(title) {
                ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                    Label(message, systemImage: icon)
                }
            }
        }
    }
}
