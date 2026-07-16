import SwiftUI

struct LibraryView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSources = false
    @State private var showingScan = false
    @State private var showingImporter = false
    @State private var showingFolderPicker = false
    @State private var showingEditor = false
    @State private var selectedModel: ModelFile?
    @State private var searchText = ""

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)]

    private var filteredModels: [ModelFile] {
        guard !searchText.isEmpty else { return store.models }
        return store.models.filter { $0.displayName.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.models.isEmpty {
                    emptyState
                        .padding(.top, 100)
                } else {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(filteredModels) { model in
                            ModelCard(model: model)
                                .contentShape(Rectangle())
                                .onTapGesture { selectedModel = model }
                                .contextMenu {
                                    Button(role: .destructive) {
                                        store.delete(model)
                                    } label: {
                                        Label("Löschen", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("ModelVault")
            .searchable(text: $searchText, prompt: "Modelle durchsuchen")
            .refreshable { await store.rescan() }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if ObjectCaptureCoordinator.isSupported {
                        Button {
                            showingScan = true
                        } label: {
                            Label("Scannen", systemImage: "viewfinder")
                        }
                    }
                    Menu {
                        Button {
                            showingEditor = true
                        } label: {
                            Label("Modell erstellen", systemImage: "cube.transparent.fill")
                        }
                        .accessibilityIdentifier("menuCreateModel")
                        Button {
                            showingImporter = true
                        } label: {
                            Label("Datei importieren", systemImage: "doc.badge.plus")
                        }
                        Button {
                            showingSources = true
                        } label: {
                            Label("Ordner verwalten", systemImage: "folder")
                        }
                    } label: {
                        Label("Hinzufügen", systemImage: "plus")
                    }
                    .accessibilityIdentifier("libraryAddMenu")
                }
            }
            .sheet(isPresented: $showingSources) {
                SourcesView()
            }
            .fullScreenCover(isPresented: $showingScan) {
                ScanView()
            }
            .fullScreenCover(isPresented: $showingEditor) {
                CADEditorView(baseModel: nil)
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: ModelDocumentTypes.importableFiles,
                allowsMultipleSelection: true
            ) { result in
                handleImport(result)
            }
            .navigationDestination(item: $selectedModel) { model in
                ModelViewerView(model: model)
            }
            .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    store.addFolder(url)
                }
            }
            .task {
                await store.rescan()
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                Task { await store.rescan() }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "cube.transparent")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text("Noch keine Modelle")
                .font(.title3.weight(.semibold))
            Text("Importiere .stl-, .obj- oder .3mf-Dateien, verknüpfe einen Ordner oder scanne ein Objekt mit LiDAR.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            Button {
                showingFolderPicker = true
            } label: {
                Label("Ordner automatisch durchsuchen", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.glassProminent)

            Text("Tipp: Wähle „Auf meinem iPhone“ oder „iCloud Drive“ als obersten Ordner, damit ModelVault darin dauerhaft und automatisch nach neuen Dateien sucht.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for url in urls {
            try? store.importFile(from: url)
        }
        Task { await store.rescan() }
    }
}
