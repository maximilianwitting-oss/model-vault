import SwiftUI

struct BatchExportRequest: Identifiable {
    let id = UUID()
    let models: [ModelFile]
}

struct BatchExportView: View {
    let models: [ModelFile]
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ExportTemplate.storageKey) private var templateData = Data()
    @State private var templateID: UUID?
    @State private var format: ExportFormat = .stl
    @State private var outcomes: [Outcome] = []
    @State private var currentName: String?
    @State private var job: Task<Void, Never>?
    @State private var stopRequested = false
    @State private var share: ShareItem?
    @State private var archiveURL: URL?
    @State private var packingArchive = false
    @State private var archiveError: String?

    private struct Outcome: Identifiable {
        let id: String
        let name: String
        let url: URL?
        let error: String?
    }

    private var templates: [ExportTemplate] {
        (try? JSONDecoder().decode([ExportTemplate].self, from: templateData)) ?? []
    }

    private var template: ExportTemplate? { templates.first { $0.id == templateID } }
    private var completedURLs: [URL] { outcomes.compactMap(\.url) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Ausgewählt", value: models.count.formatted())
                    if !templates.isEmpty {
                        Picker("Exportvorlage", selection: $templateID) {
                            Text("Standard · 100 %").tag(nil as UUID?)
                            ForEach(templates) { item in
                                Text(item.name).tag(Optional(item.id))
                            }
                        }
                    }
                    if let template {
                        LabeledContent("Format und Größe", value: "\(template.format.displayName) · \(template.sizing.summary)")
                        LabeledContent("Ausrichtung", value: template.orientation.title)
                        LabeledContent("Position", value: template.placement.title)
                    } else {
                        Picker("Format", selection: $format) {
                            ForEach(ExportFormat.allCases) { item in Text(item.displayName).tag(item) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                .disabled(job != nil || !outcomes.isEmpty)

                if let currentName {
                    Section {
                        ProgressView(value: Double(outcomes.count), total: Double(models.count)) {
                            Text(stopRequested ? "Aktueller Export wird abgeschlossen …" : currentName)
                        } currentValueLabel: {
                            Text("\(outcomes.count) von \(models.count)")
                        }
                        Button("Nach aktueller Datei stoppen", role: .cancel) {
                            stopRequested = true
                        }
                        .disabled(stopRequested)
                    }
                }

                if !outcomes.isEmpty {
                    Section {
                        ForEach(outcomes) { outcome in
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(outcome.name)
                                    if let error = outcome.error {
                                        Text(error).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            } icon: {
                                Image(systemName: outcome.url == nil ? "exclamationmark.circle" : "checkmark.circle")
                                    .foregroundStyle(outcome.url == nil ? Color.orange : Color.green)
                                    .accessibilityLabel(outcome.url == nil ? "Fehlgeschlagen" : "Exportiert")
                            }
                        }
                    } header: {
                        Text("\(completedURLs.count) von \(models.count) exportiert")
                            .accessibilityIdentifier("batchExportSummary")
                    } footer: {
                        if job == nil, outcomes.count < models.count {
                            Text("\(models.count - outcomes.count) nicht verarbeitet.")
                        }
                    }
                    if job == nil {
                        Button("Neuen Export vorbereiten") {
                            outcomes = []
                            archiveURL = nil
                        }
                        .disabled(packingArchive)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(VaultBackground())
            .navigationTitle("Modelle exportieren")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }.disabled(job != nil || packingArchive)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if job == nil {
                    VStack(spacing: 8) {
                        if !completedURLs.isEmpty {
                            if packingArchive {
                                ProgressView("ZIP-Archiv wird erstellt …")
                                    .frame(maxWidth: .infinity)
                            } else {
                                footerButton("Als ZIP teilen", icon: "doc.zipper", id: "shareBatchZIP", action: shareZIP)
                                Button("Einzeldateien teilen", systemImage: "square.and.arrow.up") {
                                    share = ShareItem(urls: completedURLs)
                                }
                                .buttonStyle(.glass)
                                .accessibilityIdentifier("shareBatchExport")
                            }
                        }
                        if outcomes.isEmpty {
                            footerButton("Exportieren", icon: "arrow.down.doc", id: "startBatchExport", action: start)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
            }
        }
        .interactiveDismissDisabled(job != nil || packingArchive)
        .alert("ZIP konnte nicht erstellt werden", isPresented: Binding(
            get: { archiveError != nil }, set: { if !$0 { archiveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(archiveError ?? "")
        }
        .sheet(item: $share) { item in
            ShareSheet(items: item.urls)
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
    }

    private func footerButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .accessibilityIdentifier(id)
    }

    private func shareZIP() {
        guard !packingArchive else { return }
        if let archiveURL, FileManager.default.fileExists(atPath: archiveURL.path) {
            share = ShareItem(urls: [archiveURL])
            return
        }
        let files = completedURLs
        packingArchive = true
        Task {
            defer { packingArchive = false }
            do {
                let archive = try await Task.detached(priority: .userInitiated) {
                    try ZIPExportWriter.makeArchive(from: files)
                }.value
                archiveURL = archive
                share = ShareItem(urls: [archive])
            } catch {
                archiveError = error.localizedDescription
            }
        }
    }

    private func start() {
        guard job == nil, !models.isEmpty else { return }
        let selectedTemplate = template
        let exportFormat = selectedTemplate?.format ?? format
        outcomes = []
        stopRequested = false
        job = Task {
            defer {
                currentName = nil
                job = nil
            }
            for model in models {
                guard !stopRequested else { break }
                currentName = model.displayName
                do {
                    let url = try await store.export(model, as: exportFormat,
                                                     orientation: selectedTemplate?.orientation ?? .original,
                                                     placement: selectedTemplate?.placement ?? .original,
                                                     sizing: selectedTemplate?.sizing)
                    outcomes.append(Outcome(id: model.id, name: model.displayName, url: url, error: nil))
                } catch {
                    outcomes.append(Outcome(id: model.id, name: model.displayName, url: nil, error: error.localizedDescription))
                }
            }
        }
    }
}
