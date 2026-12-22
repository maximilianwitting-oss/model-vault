import SwiftUI

struct MeasurementReportsView: View {
    let model: ModelFile
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var deleteTarget: MeasurementReport?
    @State private var deleteError: String?
    @State private var csvShare: ShareItem?
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            Group {
                let reports = store.measurementReports(for: model)
                if reports.isEmpty {
                    ContentUnavailableView("Keine Messberichte", systemImage: "ruler",
                                           description: Text("Speichere Messwerte im Messmodus als Bericht."))
                } else {
                    List(reports) { report in
                        NavigationLink {
                            details(report)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(report.createdAt, format: .dateTime.day().month().year().hour().minute())
                                        .font(.headline)
                                    Text(report.readings.count == 1 ? "1 Messwert" : "\(report.readings.count) Messwerte")
                                        .foregroundStyle(.secondary)
                                        .font(.subheadline)
                                }
                            } icon: {
                                Image(systemName: "ruler").foregroundStyle(Color.accentColor)
                            }
                        }
                        .accessibilityIdentifier("measurementReportRow")
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Löschen", systemImage: "trash", role: .destructive) {
                                deleteTarget = report
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(VaultBackground())
            .navigationTitle("Messberichte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .confirmationDialog("Messbericht löschen?", isPresented: Binding(
                get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }
            ), titleVisibility: .visible, presenting: deleteTarget) { report in
                Button("Bericht löschen", role: .destructive) {
                    do { try store.removeMeasurementReport(report, from: model) }
                    catch { deleteError = error.localizedDescription }
                }
            }
            .alert("Messbericht konnte nicht gelöscht werden", isPresented: Binding(
                get: { deleteError != nil }, set: { if !$0 { deleteError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(deleteError ?? "")
            }
        }
    }

    private func details(_ report: MeasurementReport) -> some View {
        List {
            Section {
                LabeledContent("Modell", value: model.displayName)
                LabeledContent("Erfasst", value: report.createdAt.formatted(date: .abbreviated, time: .shortened))
                if model.modifiedDate != report.modelModifiedAt {
                    Label("Das Modell wurde seit dieser Messung geändert.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Messwerte") {
                ForEach(report.readings) { reading in
                    LabeledContent(reading.title, value: reading.formattedValue)
                        .monospacedDigit()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(reading.title)
                        .accessibilityValue(reading.formattedValue)
                        .accessibilityIdentifier("savedMeasurement.\(reading.id)")
                }
            }
            Section("Weitergeben") {
                Button("Als CSV teilen", systemImage: "tablecells") {
                    do {
                        let url = try report.writeCSV(modelName: model.displayName)
                        csvShare = ShareItem(urls: [url])
                    } catch {
                        exportError = error.localizedDescription
                    }
                }
                .accessibilityIdentifier("shareMeasurementCSV")
                ShareLink(item: report.text(modelName: model.displayName)) {
                    Label("Bericht als Text teilen", systemImage: "square.and.arrow.up")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(VaultBackground())
        .navigationTitle("Messbericht")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $csvShare) { item in
            ShareSheet(items: item.urls)
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        .alert("CSV konnte nicht erstellt werden", isPresented: Binding(
            get: { exportError != nil }, set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }
}
