import SwiftUI
import StoreKit

struct SettingsView: View {
    /// An add flow picked from the help sheet; the library runs it after Settings closes.
    var onAddAction: (AddAction) -> Void = { _ in }
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.requestReview) private var requestReview
    @AppStorage(PrintSettings.Key.material) private var material: FilamentMaterial = .pla
    @AppStorage(PrintSettings.Key.infill) private var infill: Double = 15
    @AppStorage(PrintSettings.Key.wall) private var wallThickness: Double = 1.2
    @AppStorage(PrintSettings.Key.diameter) private var filamentDiameter: Double = 1.75
    @AppStorage(PrintSettings.Key.price) private var pricePerKilogram: Double = 20
    @AppStorage(PrintVolume.key) private var printVolume = PrintVolume.standard
    @AppStorage(FilamentColor.defaultsKey) private var defaultFilament = FilamentColor.presets[0].id
    @AppStorage("viewerShowsGrid") private var showsGrid = true
    @AppStorage("viewerAutoRotate") private var autoRotateOnOpen = false
    @State private var cacheBytes: Int64 = 0
    @State private var showingHelp = false
    @State private var pendingAddAction: AddAction?

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Material", selection: $material) {
                        ForEach(FilamentMaterial.allCases) { Text($0.displayName).tag($0) }
                    }
                    if !material.isResin {
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Füllgrad (Infill)")
                                Spacer()
                                Text("\(Int(infill)) %").monospacedDigit().foregroundStyle(.secondary)
                            }
                            Slider(value: $infill, in: 0...100, step: 5)
                        }
                        Stepper(value: $wallThickness, in: 0.4...5, step: 0.4) {
                            HStack {
                                Text("Wandstärke")
                                Spacer()
                                Text(wallThickness.formatted(.number.precision(.fractionLength(1))) + " mm")
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        Picker("Filament", selection: $filamentDiameter) {
                            Text("1,75 mm").tag(1.75)
                            Text("2,85 mm").tag(2.85)
                        }
                    }
                    HStack {
                        Text(material.isResin ? "Preis pro Liter" : "Preis pro Kilogramm")
                        Spacer()
                        TextField("Preis", value: $pricePerKilogram, format: .currency(code: "EUR"))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 110)
                    }
                } header: {
                    Text("Druckabschätzung")
                } footer: {
                    Text("Damit schätzt der Viewer Gewicht, Filamentlänge und Kosten eines Drucks. Die Werte sind eine Näherung – dein Slicer berechnet sie genauer.")
                }

                Section {
                    Toggle("Druckraum prüfen", isOn: $printVolume.enabled)
                    if printVolume.enabled {
                        Menu {
                            ForEach([180, 220, 256, 300], id: \.self) { size in
                                Button("\(size) × \(size) × \(size) mm") {
                                    printVolume = PrintVolume(enabled: true, width: size, depth: size, height: size)
                                }
                            }
                        } label: {
                            Label("Maße vorbelegen", systemImage: "square.grid.2x2")
                        }
                        dimensionStepper("Breite", value: $printVolume.width)
                        dimensionStepper("Tiefe", value: $printVolume.depth)
                        dimensionStepper("Höhe", value: $printVolume.height)
                    }
                } header: {
                    Text("Druckraum")
                } footer: {
                    Text("Trage die nutzbaren Maße deines Druckers ein. ModelVault vergleicht sie im Viewer und beim Export mit den Modellmaßen.")
                }

                Section {
                    FilamentSwatches(selectedKey: defaultFilament) { defaultFilament = $0 }
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                } header: {
                    Text("Filamentfarbe")
                } footer: {
                    Text("Darin erscheinen Modelle ohne eigene Farbe. Einzelne Modelle kannst du im Viewer umfärben.")
                }

                Section("Viewer") {
                    Toggle("Druckbett-Raster anzeigen", isOn: $showsGrid)
                    Toggle("Modelle automatisch drehen", isOn: $autoRotateOnOpen)
                }

                Section {
                    LabeledContent("Vorschaubilder", value: ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                    Button("Vorschaubilder neu erstellen") {
                        store.thumbnailCache.removeAll()
                        cacheBytes = 0
                        Task { await store.reloadThumbnails() }
                    }
                } header: {
                    Text("Speicher")
                } footer: {
                    Text("Hilft, wenn ein Vorschaubild falsch oder veraltet aussieht. Deine Modelle bleiben unverändert.")
                }

                Section("Hilfe & Info") {
                    Button {
                        showingHelp = true
                    } label: {
                        Label("So fügst du Modelle hinzu", systemImage: "questionmark.circle")
                    }
                    Link(destination: URL(string: "https://witting.info/model-vault/support.html")!) {
                        Label("Support & Kontakt", systemImage: "envelope")
                    }
                    Link(destination: URL(string: "https://witting.info/model-vault/datenschutz.html")!) {
                        Label("Datenschutz", systemImage: "hand.raised")
                    }
                    Button {
                        requestReview()
                    } label: {
                        Label("ModelVault bewerten", systemImage: "star.bubble")
                    }
                    LabeledContent("Version", value: appVersion)
                }
            }
            .onChange(of: defaultFilament) { Task { await store.reloadThumbnails() } }
            .scrollContentBackground(.hidden)
            .background(VaultBackground())
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showingHelp, onDismiss: {
                guard let action = pendingAddAction else { return }
                onAddAction(action)
                dismiss()
            }) {
                AddModelSheet { pendingAddAction = $0 }
            }
            .task {
                let cache = store.thumbnailCache
                cacheBytes = await Task.detached { cache.diskSize() }.value
            }
        }
    }
    private func dimensionStepper(_ title: String, value: Binding<Int>) -> some View {
        Stepper(value: value, in: PrintVolume.limits) {
            LabeledContent(title, value: "\(value.wrappedValue) mm")
                .monospacedDigit()
        }
    }

}
