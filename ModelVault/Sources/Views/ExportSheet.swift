import SwiftUI

/// "Für 3D-Druck exportieren": pick STL or OBJ and a scale, see the resulting size before
/// exporting. The file is handed back to the caller, which presents the share sheet.
struct ExportSheet: View {
    let model: ModelFile
    let onExported: (URL) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var format: ExportFormat = .stl
    @State private var scalePercent: Double = 100
    @State private var metrics: ModelMetrics?
    @State private var isExporting = false
    @State private var errorMessage: String?

    private static let presets: [Double] = [25, 50, 100, 150, 200]

    var body: some View {
        NavigationStack {
            Form {
                Section("Format") {
                    Picker("Format", selection: $format) {
                        ForEach(ExportFormat.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    Text(format.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    HStack(spacing: 8) {
                        ForEach(Self.presets, id: \.self) { preset in
                            FilterChip(title: "\(Int(preset)) %", isSelected: scalePercent == preset) {
                                scalePercent = preset
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    Stepper(value: $scalePercent, in: 1...1000, step: 5) {
                        HStack {
                            Text("Skalierung")
                            Spacer()
                            Text("\(Int(scalePercent)) %")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Größe")
                } footer: {
                    if let metrics {
                        let size = metrics.sizeMM * Float(scalePercent / 100)
                        Text("Ergebnis: \(ModelMetrics.format(mm: size.x)) × \(ModelMetrics.format(mm: size.y)) × \(ModelMetrics.format(mm: size.z)) (B × T × H)")
                            .accessibilityIdentifier("exportResultSize")
                    } else {
                        Text("Maße werden berechnet …")
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(VaultBackground())
            .navigationTitle("Exportieren")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if isExporting {
                        ProgressView()
                    } else {
                        Button("Exportieren", action: export)
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("exportConfirm")
                    }
                }
            }
            .task {
                metrics = try? await store.metrics(for: model)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func export() {
        isExporting = true
        errorMessage = nil
        Task {
            defer { isExporting = false }
            do {
                let url = try await store.export(model, as: format, scale: Float(scalePercent / 100))
                onExported(url)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

extension ModelMetrics {
    static func format(mm value: Float) -> String {
        value >= 1000
            ? (value / 1000).formatted(.number.precision(.fractionLength(2))) + " m"
            : value.formatted(.number.precision(.fractionLength(value < 10 ? 1 : 0))) + " mm"
    }
}
