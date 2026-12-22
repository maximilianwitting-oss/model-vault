import SwiftUI

/// The print list: what to print next, how many copies, and what it takes in filament and money.
struct PrintQueueView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @State private var metrics: [String: ModelMetrics] = [:]
    @State private var unmeasured: Set<String> = []
    @State private var export: BatchExportRequest?
    @State private var openedModel: ModelFile?
    @State private var printedTrigger = 0
    // Read here so the estimates follow changes made in the settings.
    @AppStorage(PrintSettings.Key.material) private var material: FilamentMaterial = .pla
    @AppStorage(PrintSettings.Key.infill) private var infill: Double = 15
    @AppStorage(PrintSettings.Key.wall) private var wallThickness: Double = 1.2
    @AppStorage(PrintSettings.Key.diameter) private var filamentDiameter: Double = 1.75
    @AppStorage(PrintSettings.Key.price) private var pricePerKilogram: Double = 20

    private struct Entry: Identifiable {
        let job: PrintJob
        let model: ModelFile
        let estimate: PrintEstimate?
        var id: UUID { job.id }
    }

    private var entries: [Entry] {
        let settings = PrintSettings(material: material, infill: infill / 100, wallThickness: wallThickness,
                                     filamentDiameter: filamentDiameter, pricePerKilogram: pricePerKilogram)
        let models = Dictionary(store.models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return store.printJobs.compactMap { job in
            guard let model = models[job.modelID] else { return nil }
            let estimate = metrics[model.id].flatMap { metrics in
                metrics.volumeMM3 > 0 && metrics.edgeCheck?.passed == true
                    ? PrintEstimate.make(volumeMM3: metrics.volumeMM3, surfaceMM2: metrics.surfaceMM2, settings: settings) : nil
            }
            return Entry(job: job, model: model, estimate: estimate)
        }
    }

    var body: some View {
        let entries = entries
        let open = entries.filter { !$0.job.isPrinted }
        let printed = entries.filter(\.job.isPrinted).sorted { ($0.job.printedAt ?? .distantPast) > ($1.job.printedAt ?? .distantPast) }
        NavigationStack {
            Group {
                if entries.isEmpty {
                    emptyState
                } else {
                    List {
                        if !open.isEmpty {
                            summary(open)
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        }
                        Section {
                            ForEach(open) { row($0) }
                                .onMove { store.moveOpenJobs(open.map(\.id), from: $0, to: $1) }
                            if open.isEmpty {
                                Label("Alles gedruckt", systemImage: "checkmark.seal.fill")
                                    .foregroundStyle(.secondary)
                            }
                        } header: {
                            Text("Als Nächstes")
                        }
                        .listRowBackground(Color.vaultSurface)
                        if !printed.isEmpty {
                            Section {
                                ForEach(printed) { row($0) }
                            } header: {
                                HStack {
                                    Text("Gedruckt")
                                    Spacer()
                                    Button("Liste leeren") { withAnimation { store.clearPrintedJobs() } }
                                        .font(.subheadline)
                                }
                            }
                            .listRowBackground(Color.vaultSurface)
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .animation(.snappy, value: entries.map(\.job.isPrinted))
                }
            }
            .background(VaultBackground())
            .navigationTitle("Druckliste")
            .toolbar {
                if !open.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Druckdateien exportieren", systemImage: "square.and.arrow.up") {
                            export = BatchExportRequest(models: open.map(\.model))
                        }
                        .accessibilityIdentifier("exportPrintList")
                    }
                }
            }
            .navigationDestination(item: $openedModel) { ModelViewerView(model: $0) }
        }
        .sensoryFeedback(.success, trigger: printedTrigger)
        .modelActionsHost { deleted in
            if let openedModel, store.isSame(openedModel, deleted) { self.openedModel = nil }
        }
        .sheet(item: $export) { BatchExportView(models: $0.models) }
        .task(id: entries.map { "\($0.model.id)|\($0.model.modifiedDate.timeIntervalSince1970)" }) {
            for model in entries.map(\.model) {
                let result = await store.cachedMetrics(for: model)
                guard !Task.isCancelled else { return }
                withAnimation(.snappy) {
                    metrics[model.id] = result
                    if result == nil { unmeasured.insert(model.id) } else { unmeasured.remove(model.id) }
                }
            }
        }
    }

    // MARK: Pieces

    private func summary(_ open: [Entry]) -> some View {
        let pieces = open.reduce(0) { $0 + $1.job.copies }
        let grams = open.reduce(0.0) { $0 + ($1.estimate?.grams ?? 0) * Double($1.job.copies) }
        let cost = open.reduce(0.0) { $0 + ($1.estimate?.cost ?? 0) * Double($1.job.copies) }
        let missing = open.count { $0.estimate == nil }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                figure(pieces.formatted(), pieces == 1 ? "Teil" : "Teile")
                figure("\(Int(grams.rounded()).formatted()) g", material.displayName)
                figure(cost.formatted(.currency(code: "EUR")), "Material")
            }
            if missing > 0 {
                Text(missing == 1 ? "1 Modell ist nicht in der Schätzung enthalten." : "\(missing) Modelle sind nicht in der Schätzung enthalten.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .background(Color.vaultSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .animation(.snappy, value: pieces)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("printListSummary")
    }

    private func figure(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ entry: Entry) -> some View {
        let job = entry.job
        return HStack(spacing: 12) {
            Button {
                store.setPrinted(!job.isPrinted, for: job.id)
                if !job.isPrinted { printedTrigger += 1 }
            } label: {
                Image(systemName: job.isPrinted ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(job.isPrinted ? Color.green : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(job.isPrinted ? "\(entry.model.displayName) wieder einplanen" : "\(entry.model.displayName) als gedruckt markieren")
            .accessibilityIdentifier("togglePrinted.\(entry.model.displayName)")

            Button { openedModel = entry.model } label: {
                HStack(spacing: 12) {
                    ModelThumbnail(model: entry.model, cornerRadius: 12, padding: 2)
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.model.displayName).font(.body.weight(.semibold)).lineLimit(1)
                        Text(detail(entry)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !job.isPrinted {
                CopiesControl(copies: job.copies, name: entry.model.displayName) { store.setCopies($0, for: job.id) }
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 12))
        .swipeActions {
            Button("Entfernen", systemImage: "minus.circle", role: .destructive) { store.removeJob(job.id) }
        }
    }

    private func detail(_ entry: Entry) -> String {
        if let date = entry.job.printedAt {
            return "\(entry.job.copies)× am \(date.formatted(date: .abbreviated, time: .omitted))"
        }
        if let estimate = entry.estimate {
            let copies = Double(entry.job.copies)
            return "≈ \((estimate.grams * copies).formatted(.number.precision(.fractionLength(estimate.grams * copies < 10 ? 1 : 0)))) g · \((estimate.cost * copies).formatted(.currency(code: "EUR")))"
        }
        if metrics[entry.model.id] != nil || unmeasured.contains(entry.model.id) { return "Keine Schätzung möglich" }
        return "Wird berechnet …"
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Nichts zu drucken", systemImage: "printer")
        } description: {
            Text("Halte ein Modell gedrückt und wähle „Auf die Druckliste“. Hier siehst du dann Stückzahl, Gewicht und Materialkosten.")
        } actions: {
            Button("Zur Bibliothek") { router.area = .library }
                .buttonStyle(.glassProminent)
        }
    }
}

private struct CopiesControl: View {
    let copies: Int
    let name: String
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            step("minus", enabled: copies > PrintJob.copyLimits.lowerBound) { onChange(copies - 1) }
            Text("\(copies)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText(value: Double(copies)))
                .frame(minWidth: 20)
            step("plus", enabled: copies < PrintJob.copyLimits.upperBound) { onChange(copies + 1) }
        }
        .background(.quaternary.opacity(0.6), in: Capsule())
        .animation(.snappy, value: copies)
        .sensoryFeedback(.selection, trigger: copies)
        .accessibilityElement()
        .accessibilityLabel("Stückzahl für \(name)")
        .accessibilityValue("\(copies)")
        .accessibilityAdjustableAction { direction in
            onChange(direction == .increment ? copies + 1 : copies - 1)
        }
    }

    private func step(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.caption.weight(.bold))
                .frame(width: 34, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
    }
}
