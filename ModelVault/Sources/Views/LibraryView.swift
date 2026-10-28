import SwiftUI
import UniformTypeIdentifiers

enum LibrarySort: String, CaseIterable, Identifiable {
    case newest, name, size
    var id: String { rawValue }
    var title: String {
        switch self {
        case .newest: "Neueste zuerst"
        case .name: "Name"
        case .size: "Größe"
        }
    }
}

enum LibraryFilter: Hashable {
    case all, favorites, format(ModelFormat)
}

struct LibraryView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSources = false
    @State private var showingScan = false
    @State private var showingImporter = false
    @State private var showingFolderPicker = false
    @State private var showingEditor = false
    @State private var showingAddSheet = false
    @State private var showingLinkSheet = false
    @State private var pendingAction: AddAction?
    @State private var selectedModel: ModelFile?
    @State private var searchText = ""
    @State private var filter: LibraryFilter = .all
    @State private var isDropTargeted = false
    @AppStorage("librarySort") private var sort: LibrarySort = .newest
    @AppStorage("libraryShowsList") private var showsList = false

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 230), spacing: 16)]

    private var visibleModels: [ModelFile] {
        var result = store.models
        switch filter {
        case .all: break
        case .favorites: result = result.filter { store.isFavorite($0) }
        case .format(let format): result = result.filter { $0.format == format }
        }
        if !searchText.isEmpty {
            result = result.filter { $0.displayName.localizedCaseInsensitiveContains(searchText) }
        }
        switch sort {
        case .newest: result.sort { $0.modifiedDate > $1.modifiedDate }
        case .name: result.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        case .size: result.sort { $0.sizeBytes > $1.sizeBytes }
        }
        return result
    }

    private var availableFormats: [ModelFormat] {
        ModelFormat.allCases.filter { format in store.models.contains { $0.format == format } }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.models.isEmpty {
                    if store.hasScannedOnce {
                        emptyState
                    } else {
                        ProgressView().padding(.top, 120)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        filterBar
                        if visibleModels.isEmpty {
                            noResults
                        } else if showsList {
                            LazyVStack(spacing: 10) {
                                ForEach(visibleModels) { model in
                                    modelButton(model) { ModelRow(model: model) }
                                }
                            }
                        } else {
                            LazyVGrid(columns: columns, spacing: 20) {
                                ForEach(visibleModels) { model in
                                    modelButton(model) { ModelCard(model: model) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 90)
                    .animation(.snappy, value: visibleModels.map(\.id))
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .background(VaultBackground())
            .navigationTitle("ModelVault")
            .searchable(text: $searchText, prompt: "Modelle durchsuchen")
            .refreshable { await store.rescan() }
            .toolbar { toolbarContent }
            .overlay { if isDropTargeted { dropOverlay } }
            .overlay(alignment: .bottom) {
                if let banner = store.banner {
                    BannerView(banner: banner) { withAnimation { store.banner = nil } }
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .id(banner.id)
                }
            }
            .animation(.spring(duration: 0.35), value: store.banner)
            .onDrop(of: [.item], isTargeted: $isDropTargeted) { providers in
                Task { await openAfterImport(store.importProviders(providers)) }
                return true
            }
            .sheet(isPresented: $showingSources) {
                SourcesView()
            }
            .sheet(isPresented: $showingAddSheet, onDismiss: runPendingAction) {
                AddModelSheet { pendingAction = $0 }
            }
            .sheet(isPresented: $showingLinkSheet) {
                LinkImportSheet { link in
                    Task { await openAfterImport(store.importLink(link)) }
                }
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
            .fileDialogMessage("3D-Modelle oder ZIP-Archive auswählen")
            .navigationDestination(item: $selectedModel) { model in
                ModelViewerView(model: model)
            }
            .background {
                // A second .fileImporter on the same view replaces the first one, so the folder
                // picker lives on a separate (invisible) view.
                Color.clear
                    .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
                        if case .success(let url) = result {
                            store.addFolder(url)
                        }
                    }
            }
            .task {
                await store.rescan()
                #if DEBUG
                // Simulator testing of the import pipeline without driving the document picker:
                // MV_DEBUG_IMPORT=/path/a.stl:/path/b.zip
                if let paths = ProcessInfo.processInfo.environment["MV_DEBUG_IMPORT"] {
                    let urls = paths.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
                    await openAfterImport(store.importFiles(urls))
                }
                #endif
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                Task { await store.rescan() }
            }
            .onOpenURL { url in
                // "Öffnen in ModelVault" / Teilen-Menü / AirDrop: import, then show the model.
                Task { await openAfterImport(store.importFiles([url])) }
            }
        }
        // Outside the NavigationStack so the pushed viewer inherits the same action handlers.
        .modelActionsHost { deleted in
            if selectedModel == deleted { selectedModel = nil }
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(store.models.count == 1 ? "1 Modell" : "\(store.models.count) Modelle")
                Text("·")
                Text(ByteCountFormatter.string(fromByteCount: store.totalSizeBytes, countStyle: .file))
                if store.pendingCloudDownloads > 0 {
                    Text("·")
                    Label("\(store.pendingCloudDownloads) laden aus iCloud", systemImage: "icloud.and.arrow.down")
                }
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        QuickActionChip(title: "Importieren", systemImage: "doc.badge.plus", tint: .blue) { trigger(.files) }
                        QuickActionChip(title: "Link", systemImage: "link", tint: .teal) { trigger(.link) }
                        QuickActionChip(title: "Erstellen", systemImage: "cube.transparent.fill", tint: .pink) { trigger(.create) }
                        if ObjectCaptureCoordinator.isSupported {
                            QuickActionChip(title: "Scannen", systemImage: "viewfinder", tint: .green) { trigger(.scan) }
                        }
                        QuickActionChip(title: "Ordner", systemImage: "folder.badge.plus", tint: .orange) { trigger(.folder) }
                    }
                    .padding(.vertical, 4)
                }
            }
            .scrollClipDisabled()
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "Alle", isSelected: filter == .all) { filter = .all }
                if !store.favorites.isEmpty {
                    FilterChip(title: "Favoriten", systemImage: "star.fill", isSelected: filter == .favorites) { filter = .favorites }
                }
                if availableFormats.count > 1 {
                    ForEach(availableFormats, id: \.self) { format in
                        FilterChip(title: format.displayName, isSelected: filter == .format(format)) { filter = .format(format) }
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
        .animation(.snappy, value: filter)
    }

    private var noResults: some View {
        ContentUnavailableView {
            Label("Keine Treffer", systemImage: "magnifyingglass")
        } description: {
            Text(searchText.isEmpty ? "In dieser Auswahl gibt es noch keine Modelle." : "Kein Modell passt zu „\(searchText)“.")
        } actions: {
            Button("Filter zurücksetzen") {
                filter = .all
                searchText = ""
            }
            .buttonStyle(.glass)
        }
        .padding(.top, 40)
    }

    private var emptyState: some View {
        VStack(spacing: 22) {
            VStack(spacing: 14) {
                Image(systemName: "cube.transparent.fill")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(Color.accentColor.gradient)
                    .symbolEffect(.breathe)
                    .frame(width: 110, height: 110)
                    .glassEffect(.regular, in: Circle())
                Text("Deine 3D-Bibliothek")
                    .font(.title2.weight(.bold))
                Text("STL, 3MF, OBJ, USDZ und PLY – ansehen, vermessen, bearbeiten und für den 3D-Druck exportieren.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 24)

            VStack(spacing: 10) {
                ActionTile("Dateien importieren", subtitle: "Aus iCloud Drive, Downloads oder „Auf meinem iPhone“ – auch ZIP-Archive", systemImage: "doc.badge.plus", tint: .blue) {
                    trigger(.files)
                }
                .accessibilityIdentifier("emptyImportButton")
                ActionTile("Ordner verknüpfen", subtitle: "z. B. deinen 3D-Druck-Ordner in iCloud – neue Dateien erscheinen automatisch", systemImage: "folder.badge.plus", tint: .orange) {
                    trigger(.folder)
                }
                ActionTile("Von Link laden", subtitle: "Direktlink zu einer Modell-Datei einfügen", systemImage: "link", tint: .teal) {
                    trigger(.link)
                }
                ActionTile("Modell erstellen", subtitle: "Eigene Teile in Millimetern konstruieren", systemImage: "cube.transparent.fill", tint: .pink) {
                    trigger(.create)
                }
                if ObjectCaptureCoordinator.isSupported {
                    ActionTile("Objekt scannen", subtitle: "Mit LiDAR ein reales Objekt erfassen", systemImage: "viewfinder", tint: .green) {
                        trigger(.scan)
                    }
                }
            }

            ImportTipsSection()
        }
        .padding()
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    private var dropOverlay: some View {
        ZStack {
            Color.accentColor.opacity(0.12).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 44))
                    .symbolEffect(.bounce, options: .repeating)
                Text("Loslassen zum Importieren")
                    .font(.headline)
            }
            .foregroundStyle(Color.accentColor)
            .padding(32)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .allowsHitTesting(false)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Sortieren", selection: $sort) {
                    ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                }
                Picker("Darstellung", selection: $showsList) {
                    Label("Raster", systemImage: "square.grid.2x2").tag(false)
                    Label("Liste", systemImage: "list.bullet").tag(true)
                }
                Divider()
                Button {
                    showingSources = true
                } label: {
                    Label("Bibliotheksquellen", systemImage: "folder")
                }
                Button {
                    trigger(.help)
                } label: {
                    Label("So fügst du Modelle hinzu", systemImage: "questionmark.circle")
                }
            } label: {
                Label("Ansicht", systemImage: "line.3.horizontal.decrease")
            }
            .accessibilityIdentifier("libraryViewMenu")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { trigger(.files) } label: {
                    Label("Dateien importieren", systemImage: "doc.badge.plus")
                }
                Button { trigger(.link) } label: {
                    Label("Von Link laden", systemImage: "link")
                }
                Button { trigger(.paste) } label: {
                    Label("Aus Zwischenablage einfügen", systemImage: "doc.on.clipboard")
                }
                Button { trigger(.folder) } label: {
                    Label("Ordner verknüpfen", systemImage: "folder.badge.plus")
                }
                Divider()
                Button { trigger(.create) } label: {
                    Label("Modell erstellen", systemImage: "cube.transparent.fill")
                }
                .accessibilityIdentifier("menuCreateModel")
                if ObjectCaptureCoordinator.isSupported {
                    Button { trigger(.scan) } label: {
                        Label("Objekt scannen", systemImage: "viewfinder")
                    }
                }
                Divider()
                Button { trigger(.help) } label: {
                    Label("Alle Möglichkeiten …", systemImage: "questionmark.circle")
                }
            } label: {
                Label("Hinzufügen", systemImage: "plus")
            }
            .accessibilityIdentifier("libraryAddMenu")
        }
    }

    // MARK: Helpers

    private func modelButton<Content: View>(_ model: ModelFile, @ViewBuilder content: () -> Content) -> some View {
        Button {
            selectedModel = model
        } label: {
            content()
        }
        .buttonStyle(.plain)
        .contextMenu {
            ModelActionMenuItems(model: model)
        } preview: {
            ModelThumbnail(model: model, cornerRadius: 0, padding: 20)
                .frame(width: 280, height: 280)
                .environment(store)
        }
    }

    private func trigger(_ action: AddAction) {
        switch action {
        case .files: showingImporter = true
        case .link: showingLinkSheet = true
        case .folder: showingFolderPicker = true
        case .create: showingEditor = true
        case .scan: showingScan = true
        case .help: showingAddSheet = true
        case .paste: pasteFromClipboard()
        }
    }

    private func runPendingAction() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        trigger(action)
    }

    private func pasteFromClipboard() {
        let pasteboard = UIPasteboard.general
        if pasteboard.hasURLs, let url = pasteboard.url, !url.isFileURL {
            Task { await openAfterImport(store.importLink(url.absoluteString)) }
        } else if pasteboard.hasStrings, let text = pasteboard.string, text.contains("http") {
            Task { await openAfterImport(store.importLink(text)) }
        } else if !pasteboard.itemProviders.isEmpty {
            let providers = pasteboard.itemProviders
            Task { await openAfterImport(store.importProviders(providers)) }
        } else {
            store.showBanner(LibraryBanner(
                title: "Zwischenablage ist leer",
                detail: "Kopiere zuerst eine 3D-Datei oder einen Link dazu.",
                style: .warning
            ))
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task { await openAfterImport(store.importFiles(urls)) }
        case .failure(let error):
            store.showBanner(LibraryBanner(title: "Dateien konnten nicht geöffnet werden", detail: error.localizedDescription, style: .error))
        }
    }

    /// A single imported model is opened right away; several stay in the grid.
    private func openAfterImport(_ imported: [ModelFile]) {
        filter = .all
        if imported.count == 1 {
            selectedModel = imported[0]
        }
    }
}
