import SwiftUI

/// "Für 3D-Druck exportieren": pick STL or OBJ and a scale, see the resulting size before
/// exporting. The file is handed back to the caller, which presents the share sheet.
struct ExportSheet: View {
    let model: ModelFile
    let onExported: (URL) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PrintVolume.key) private var printVolume = PrintVolume.standard
    @State private var placement: ExportPlacement = .original
    @State private var orientation: ExportOrientation = .original
    @State private var format: ExportFormat = .stl
    @State private var scalePercent: Double = 100
    @State private var metrics: ModelMetrics?
    @State private var targetAxis: ExportAxis = .height
    @State private var targetText = ""
    @State private var usesTargetSize = false
    @FocusState private var targetFocused: Bool
    @AppStorage(ExportTemplate.storageKey) private var templateData = Data()
    @State private var showingTemplates = false

    private var templates: Binding<[ExportTemplate]> {
        Binding {
            (try? JSONDecoder().decode([ExportTemplate].self, from: templateData)) ?? []
        } set: { templates in
            if let data = try? JSONEncoder().encode(templates) { templateData = data }
        }
    }

    private var targetMillimeters: Double? {
        guard let value = try? FloatingPointFormatStyle<Double>().parseStrategy.parse(targetText),
              value.isFinite, value > 0 else { return nil }
        return value
    }

    private var templateSizing: ExportTemplate.Sizing? {
        guard usesTargetSize else { return .percent(scalePercent) }
        guard let targetMillimeters else { return nil }
        return .target(axis: targetAxis, millimeters: targetMillimeters)
    }

    private var scale: Float? {
        guard let sizing = templateSizing else { return nil }
        if !usesTargetSize { return sizing.scale(for: .zero) }
        guard let metrics else { return nil }
        return sizing.scale(for: orientation.dimensions(metrics.sizeMM))
    }
    @State private var isExporting = false
    @State private var errorMessage: String?

    private static let presets: [Double] = [25, 50, 100, 150, 200]

    var body: some View {
        NavigationStack {
            Form {
                if let metrics, let scale {
                    let orientedSize = orientation.dimensions(metrics.sizeMM)
                    let size = orientedSize * scale
                    Section("Ausgabemaße (B × T × H)") {
                        Text("\(ModelMetrics.format(mm: size.x)) × \(ModelMetrics.format(mm: size.y)) × \(ModelMetrics.format(mm: size.z))")
                            .font(.headline.monospacedDigit())
                            .accessibilityIdentifier("exportResultSize")
                        if printVolume.enabled {
                            PrintVolumeStatus(volume: printVolume, modelSize: size, estimated: metrics.unitIsEstimated,
                                              accessibilityID: "exportPrintVolumeStatus")
                            if !printVolume.fits(size) {
                                if let alternative = fittingOrientation(for: metrics.sizeMM, scale: scale) {
                                    Button("Passend drehen", systemImage: "rotate.right") {
                                        targetFocused = false
                                        scalePercent = Double(scale) * 100
                                        usesTargetSize = false
                                        orientation = alternative
                                    }
                                    .accessibilityIdentifier("exportRotateToFit")
                                }
                                let fittingScale = printVolume.fittingScale(for: orientedSize)
                                if fittingScale >= 0.01 {
                                    Button("An Druckraum anpassen", systemImage: "arrow.down.right.and.arrow.up.left") {
                                        targetFocused = false
                                        scalePercent = Double(fittingScale) * 100
                                        usesTargetSize = false
                                    }
                                    .accessibilityIdentifier("exportFitPrintVolume")
                                }
                            }
                        }
                        NavigationLink {
                            ExportPreviewView(model: model, sizeMM: metrics.sizeMM, scale: scale, format: format,
                                              orientation: $orientation, placement: $placement)
                        } label: {
                            Label("3D-Vorschau öffnen", systemImage: "cube")
                        }
                        .accessibilityIdentifier("openExportPreview")
                    }
                } else if metrics == nil, errorMessage == nil {
                    ProgressView("Maße werden berechnet …")
                }

                Section("Datei") {
                    Picker("Format", selection: $format) {
                        ForEach(ExportFormat.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    Text(format.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Picker("Ausrichtung", selection: $orientation) {
                        ForEach(ExportOrientation.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    Picker("Position", selection: $placement) {
                        ForEach(ExportPlacement.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .accessibilityIdentifier("exportPlacement")
                    if placement != .original {
                        Text(placement.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Picker("Skalierungsart", selection: $usesTargetSize) {
                        Text("Prozent").tag(false)
                        Text("Zielmaß").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if usesTargetSize {
                        Picker("Achse", selection: $targetAxis) {
                            ForEach(ExportAxis.allCases, id: \.self) { axis in
                                Text(axis.title).tag(axis)
                            }
                        }
                        TextField("Zielmaß in mm", text: $targetText)
                            .keyboardType(.decimalPad)
                            .focused($targetFocused)
                            .accessibilityIdentifier("exportTargetSize")
                    } else {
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
                                Text(scalePercent.formatted(.number.precision(.fractionLength(0...2))) + " %")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Größe")
                } footer: {
                    if usesTargetSize, metrics != nil, scale == nil {
                        Text("Wähle eine Achse mit messbarer Länge und ein Zielmaß zwischen 1 % und 1.000 % des Originals.")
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
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Fertig") { targetFocused = false }
                        .accessibilityIdentifier("exportKeyboardDone")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen") { dismiss() }
                        .disabled(isExporting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Exportvorlagen", systemImage: "slider.horizontal.3") {
                        targetFocused = false
                        showingTemplates = true
                    }
                    .labelStyle(.iconOnly)
                    .disabled(isExporting)
                    .accessibilityIdentifier("openExportTemplates")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !targetFocused {
                    Button(action: export) {
                        Group {
                            if isExporting {
                                ProgressView()
                            } else {
                                Label("Exportieren", systemImage: "square.and.arrow.up")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(isExporting || metrics == nil || scale == nil)
                    .accessibilityIdentifier("exportConfirm")
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
            }
            .sheet(isPresented: $showingTemplates) {
                ExportTemplatesView(templates: templates, current: currentTemplate, onApply: apply)
            }
            .task {
                do {
                    let result = try await store.metrics(for: model)
                    guard result.triangleCount > 0 else { throw ModelLoaderError.emptyGeometry }
                    metrics = result
                } catch {
                    if !Task.isCancelled { errorMessage = error.localizedDescription }
                }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isExporting)
    }

    private var currentTemplate: ExportTemplate? {
        guard let templateSizing else { return nil }
        return ExportTemplate(id: UUID(), name: "", format: format, sizing: templateSizing,
                              orientation: orientation, placement: placement)
    }

    private func apply(_ template: ExportTemplate) {
        format = template.format
        orientation = template.orientation
        placement = template.placement
        switch template.sizing {
        case .percent(let percent):
            scalePercent = min(max(percent, 1), 1000)
            usesTargetSize = false
        case .target(let axis, let millimeters):
            targetAxis = axis
            targetText = millimeters.formatted(.number.grouping(.never).precision(.significantDigits(1...17)))
            usesTargetSize = true
        }
    }

    private func fittingOrientation(for size: SIMD3<Float>, scale: Float) -> ExportOrientation? {
        ExportOrientation.allCases.first {
            $0 != orientation && printVolume.fits($0.dimensions(size) * scale)
        }
    }

    private func export() {
        guard !isExporting, let scale else { return }
        let exportFormat = format
        let exportOrientation = orientation
        let exportPlacement = placement
        isExporting = true
        errorMessage = nil
        Task {
            defer { isExporting = false }
            do {
                let url = try await store.export(model, as: exportFormat, scale: scale, orientation: exportOrientation,
                                                 placement: exportPlacement)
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
