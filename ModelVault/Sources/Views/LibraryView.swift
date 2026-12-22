import SwiftUI
import UniformTypeIdentifiers

enum LibrarySort: String, CaseIterable, Identifiable {
    case newest, recentlyOpened, name, size
    var id: String { rawValue }
    var title: String {
        switch self {
        case .newest: "Neueste zuerst"
        case .recentlyOpened: "Zuletzt geöffnet"
        case .name: "Name"
        case .size: "Größe"
        }
    }
}

enum LibraryFilter: Hashable {
    case all, favorites, designs, collection(UUID)
}

enum LibrarySourceFilter: Hashable {
    case all, local, folder(UUID)
}

struct LibraryView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var zoom
    /// The card or shelf tile the viewer grows out of.
    @State private var zoomSource = ""
    @State private var showingSources = false
    @State private var showingTrash = false
    @State private var showingScan = false
    @State private var showingImporter = false
    @State private var showingFolderPicker = false
    @State private var showingEditor = false
    @State private var showingAddSheet = false
    @State private var showingLinkSheet = false
    @State private var pendingAction: AddAction?
    @State private var searchText = ""
    @State private var filter: LibraryFilter = .all
    @State private var formatFilter: ModelFormat?
    @State private var sourceFilter: LibrarySourceFilter = .all
    @State private var isDropTargeted = false
    @State private var showingSettings = false
    @State private var isSelecting = false
    @State private var didRunDebugImport = false
    @State private var showsRecentShelf = false
    @State private var selection: Set<String> = []
    @State private var confirmingBatchDelete = false
    @State private var namingCollectionForSelection = false
    @State private var batchShare: ShareItem?
    @State private var batchExport: BatchExportRequest?
    @AppStorage("librarySort") private var sort: LibrarySort = .newest
    @AppStorage("libraryShowsList") private var showsList = false

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 230), spacing: 16)]

    private var visibleModels: [ModelFile] {
        var result = store.models
        switch filter {
        case .all: break
        case .favorites: result = result.filter { store.isFavorite($0) }
        case .designs: result = result.filter { store.hasDesign($0) }
        case .collection(let id):
            if let collection = store.collections.first(where: { $0.id == id }) {
                result = result.filter { store.isMember($0, of: collection) }
            }
        }
        if let formatFilter { result = result.filter { $0.format == formatFilter } }
        switch sourceFilter {
        case .all: break
        case .local: result = result.filter { $0.sourceID == nil }
        case .folder(let id): result = result.filter { $0.sourceID == id }
        }
        let words = searchText.split(whereSeparator: \.isWhitespace).map(String.init)
        if !words.isEmpty {
            result = result.filter { model in
                let note = store.note(for: model)
                return words.allSatisfy {
                    model.displayName.localizedStandardContains($0)
                        || note.localizedStandardContains($0)
                        || model.format.displayName.localizedCaseInsensitiveCompare($0) == .orderedSame
                }
            }
        }
        switch sort {
        case .newest: result.sort { $0.modifiedDate > $1.modifiedDate }
        case .recentlyOpened:
            result.sort { (store.lastOpened($0) ?? .distantPast, $0.modifiedDate) > (store.lastOpened($1) ?? .distantPast, $1.modifiedDate) }
        case .name: result.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        case .size: result.sort { $0.sizeBytes > $1.sizeBytes }
        }
        return result
    }

    private var selectedModels: [ModelFile] {
        store.models.filter { selection.contains($0.id) }
    }

    private var showsModelShelf: Bool {
        filter == .all && formatFilter == nil && sourceFilter == .all && searchText.isEmpty && !isSelecting
    }

    private var availableFormats: [ModelFormat] {
        ModelFormat.allCases.filter { format in store.models.contains { $0.format == format } }
    }

    var body: some View {
        let results = visibleModels
        @Bindable var router = router
        return NavigationStack {
            ScrollView {
                if store.models.isEmpty {
                    if store.hasScannedOnce {
                        emptyState
                    } else {
                        ProgressView().padding(.top, 120)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        if showsModelShelf { modelShelf }
                        filterBar
                        resultBar(results)
                        if results.isEmpty {
                            noResults
                        } else if showsList {
                            LazyVStack(spacing: 10) {
                                ForEach(results) { model in
                                    modelButton(model) { ModelRow(model: model) }
                                }
                            }
                        } else {
                            LazyVGrid(columns: columns, spacing: 20) {
                                ForEach(results) { model in
                                    modelButton(model) { ModelCard(model: model) }
                                        .cardScrollEffect(enabled: !reduceMotion)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                    .animation(.snappy, value: results.map(\.id))
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .background(VaultBackground())
            .navigationTitle(isSelecting ? (selection.isEmpty ? "Auswählen" : "\(selection.count) ausgewählt") : "ModelVault")
            .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, Notiz oder Format")
            .refreshable { await store.rescan() }
            .toolbar { toolbarContent }
            .overlay { if isDropTargeted { dropOverlay } }
            .safeAreaInset(edge: .bottom) {
                if isSelecting { selectionBar }
            }
            .animation(.snappy, value: isSelecting)
            .sensoryFeedback(.selection, trigger: selection)
            .onDrop(of: [.item], isTargeted: $isDropTargeted) { providers in
                Task { await openAfterImport(store.importProviders(providers)) }
                return true
            }
            .libraryPresentations(self)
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
            .navigationDestination(item: $router.libraryModel) { model in
                ModelViewerView(model: model)
                    .navigationTransition(.zoom(sourceID: zoomSource, in: zoom))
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
                await runDebugImport()
            }
            .onChange(of: results.map(\.id)) { _, ids in
                selection.formIntersection(ids)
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
            if let open = router.libraryModel, store.isSame(open, deleted) { router.libraryModel = nil }
        }
    }

    /// Simulator testing of the import pipeline without driving the document picker:
    /// MV_DEBUG_IMPORT=/path/a.stl:/path/b.zip
    private func runDebugImport() async {
        #if DEBUG
        guard !didRunDebugImport else { return }
        didRunDebugImport = true
        guard let paths = ProcessInfo.processInfo.environment["MV_DEBUG_IMPORT"] else { return }
        let urls: [URL] = paths.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        await openAfterImport(store.importFiles(urls))
        #endif
    }

    // MARK: Sections

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "Alle", isSelected: filter == .all) { filter = .all }
                if !store.favorites.isEmpty {
                    FilterChip(title: "Favoriten", systemImage: "star.fill", isSelected: filter == .favorites) { filter = .favorites }
                }
                FilterChip(title: "Entwürfe", systemImage: "cube.transparent", isSelected: filter == .designs) { filter = .designs }
                ForEach(store.collections) { collection in
                    FilterChip(
                        title: collection.name,
                        systemImage: "folder.fill",
                        iconTint: collection.color,
                        isSelected: filter == .collection(collection.id)
                    ) {
                        filter = .collection(collection.id)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
        .animation(.snappy, value: filter)
    }

    private func resultBar(_ results: [ModelFile]) -> some View {
        let count = results.count
        let size = ByteCountFormatter.string(fromByteCount: results.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text((count == 1 ? "1 Modell" : "\(count) Modelle") + " · " + size)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                if store.pendingCloudDownloads > 0 {
                    Label("\(store.pendingCloudDownloads)", systemImage: "icloud.and.arrow.down")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .symbolEffect(.pulse)
                        .accessibilityLabel("\(store.pendingCloudDownloads) Dateien laden aus iCloud")
                }
                Spacer()
                if !isSelecting && count > 0 {
                    Button("Modelle auswählen", systemImage: "checkmark.circle") { isSelecting = true }
                        .font(.subheadline.weight(.semibold))
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("quickStartSelection")
                }
                Menu {
                    Picker("Darstellung", selection: $showsList) {
                        Label("Raster", systemImage: "square.grid.2x2").tag(false)
                        Label("Liste", systemImage: "list.bullet").tag(true)
                    }
                    .pickerStyle(.inline)
                    Picker("Speicherort", selection: $sourceFilter) {
                        Text("Alle Speicherorte").tag(LibrarySourceFilter.all)
                        Text("Auf diesem Gerät").tag(LibrarySourceFilter.local)
                        ForEach(store.bookmarkStore.folders) { folder in
                            Text(folder.displayName).tag(LibrarySourceFilter.folder(folder.id))
                        }
                    }
                    .pickerStyle(.menu)
                    Picker("Dateiformat", selection: $formatFilter) {
                        Text("Alle Formate").tag(nil as ModelFormat?)
                        ForEach(availableFormats, id: \.self) { format in
                            Text(format.displayName).tag(Optional(format))
                        }
                    }
                    .pickerStyle(.menu)
                    Picker("Sortierung", selection: $sort) {
                        ForEach(LibrarySort.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Label("Filter & Sortierung", systemImage: "line.3.horizontal.decrease")
                        .labelStyle(.iconOnly)
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("libraryFormatSort")
            }
            if sourceFilter != .all || formatFilter != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let sourceName {
                            activeFilter(sourceName, identifier: "clearSourceFilter") { sourceFilter = .all }
                        }
                        if let formatFilter {
                            activeFilter(formatFilter.displayName, identifier: "clearFormatFilter") { self.formatFilter = nil }
                        }
                    }
                }
            }
        }
    }

    private var sourceName: String? {
        switch sourceFilter {
        case .all: nil
        case .local: "Auf diesem Gerät"
        case .folder(let id): store.bookmarkStore.folders.first { $0.id == id }?.displayName
        }
    }

    private func activeFilter(_ title: String, identifier: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            Label(title, systemImage: "xmark.circle.fill")
                .font(.subheadline)
        }
        .buttonStyle(.glass)
        .accessibilityLabel("Filter entfernen: \(title)")
        .accessibilityIdentifier(identifier)
    }

    private var noResults: some View {
        ContentUnavailableView {
            Label("Keine Treffer", systemImage: "magnifyingglass")
        } description: {
            Text(searchText.isEmpty
                 ? (isCollectionFilter ? "Füge Modelle über „…“ → Sammlungen oder die Auswahl hinzu." : "In dieser Auswahl gibt es noch keine Modelle.")
                 : "Kein Modell passt zu „\(searchText)“.")
        } actions: {
            Button("Filter zurücksetzen") {
                filter = .all
                formatFilter = nil
                sourceFilter = .all
                searchText = ""
            }
            .buttonStyle(.glass)
        }
        .padding(.top, 40)
    }

    private var emptyState: some View {
        VStack(spacing: 22) {
            VStack(spacing: 14) {
                PrintingCube()
                    .frame(width: 190)
                Text("Deine 3D-Bibliothek")
                    .font(.title2.weight(.bold))
                Text("STL, 3MF, OBJ, USDZ und PLY – ansehen, vermessen, bearbeiten und für den 3D-Druck exportieren.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button(action: loadSamples) {
                Label("Mit Beispielen ausprobieren", systemImage: "shippingbox")
                    .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .accessibilityIdentifier("loadSamples")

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
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(selection.count == visibleModels.count ? "Keine" : "Alle") {
                    selection = selection.count == visibleModels.count ? [] : Set(visibleModels.map(\.id))
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Fertig", action: endSelection)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("endSelection")
            }
        } else {
            standardToolbar
        }
    }

    @ToolbarContentBuilder
    private var standardToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button {
                    isSelecting = true
                } label: {
                    Label("Auswählen", systemImage: "checkmark.circle")
                }
                .disabled(store.models.isEmpty)
                .accessibilityIdentifier("startSelection")
                Button {
                    router.showImportHistory()
                } label: {
                    Label("Importverlauf", systemImage: "clock.arrow.circlepath")
                }
                .accessibilityIdentifier("libraryImportHistory")
                Button {
                    showingTrash = true
                } label: {
                    Label("Papierkorb", systemImage: "trash")
                }
                .accessibilityIdentifier("libraryTrash")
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
                Button {
                    showingSettings = true
                } label: {
                    Label("Einstellungen", systemImage: "gearshape")
                }
                .accessibilityIdentifier("openSettings")
            } label: {
                Label("Mehr", systemImage: "ellipsis")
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


    /// The library's sheets and dialogs, split out of `body` so the type checker can cope.
    fileprivate func presentations<Content: View>(on content: Content) -> some View {
        content
            .onChange(of: store.collections.map(\.id)) { _, ids in
                // Collections can be deleted in their own tab while they filter the library.
                if case .collection(let id) = filter, !ids.contains(id) { filter = .all }
            }
            .onChange(of: store.favorites.isEmpty) { _, isEmpty in
                if isEmpty, filter == .favorites { filter = .all }
            }
            .onChange(of: store.bookmarkStore.folders.map(\.id)) { _, ids in
                if case .folder(let id) = sourceFilter, !ids.contains(id) { sourceFilter = .all }
            }
            .sheet(isPresented: $showingTrash) { TrashView() }
            .sheet(isPresented: $showingSources) {
                SourcesView { sourceFilter = $0 }
            }
            .sheet(isPresented: $showingSettings, onDismiss: runPendingAction) {
                SettingsView { pendingAction = $0 }
            }
            .sheet(isPresented: $namingCollectionForSelection) {
                TextPromptSheet(title: "Neue Sammlung", placeholder: "z. B. Halterungen", actionTitle: "Erstellen") { name in
                    store.createCollection(named: name, adding: selectedModels)
                    endSelection()
                }
            }
            .sheet(item: $batchExport) { request in
                BatchExportView(models: request.models)
            }
            .sheet(item: $batchShare) { item in
                ShareSheet(items: item.urls)
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
            .confirmationDialog(
                selection.count == 1 ? "1 Modell löschen?" : "\(selection.count) Modelle löschen?",
                isPresented: $confirmingBatchDelete,
                titleVisibility: .visible
            ) {
                Button("Modelle löschen", role: .destructive) {
                    store.delete(selectedModels)
                    endSelection()
                }
                .accessibilityIdentifier("confirmBatchDelete")
            } message: {
                Text("Lokale Modelle landen im Papierkorb. Modelle in verknüpften Ordnern werden endgültig gelöscht.")
            }
            .sheet(isPresented: $showingAddSheet, onDismiss: runPendingAction) {
                AddModelSheet { pendingAction = $0 }
            }
            .sheet(isPresented: $showingLinkSheet) {
                LinkImportSheet { link in
                    Task { await openAfterImport(store.importLink(link)) }
                }
            }
    }

    // MARK: Helpers

    @ViewBuilder
    private func modelButton<Content: View>(_ model: ModelFile, @ViewBuilder content: () -> Content) -> some View {
        if isSelecting {
            let isSelected = selection.contains(model.id)
            Button {
                if isSelected { selection.remove(model.id) } else { selection.insert(model.id) }
            } label: {
                content()
                    .opacity(isSelected ? 1 : 0.75)
                    .overlay(alignment: showsList ? .trailing : .bottomTrailing) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, isSelected ? Color.accentColor : Color.secondary)
                            .background(Circle().fill(.ultraThinMaterial))
                            .padding(showsList ? 16 : 10)
                            .padding(.bottom, showsList ? 0 : 44)
                            .contentTransition(.symbolEffect(.replace))
                    }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            ModelLink(model: model, sourceID: "grid|" + model.id, namespace: zoom, onOpen: { open(model, from: "grid|") }, onSelect: {
                isSelecting = true
                selection = [model.id]
            }, content: content)
        }
    }

    private func open(_ model: ModelFile, from source: String) {
        zoomSource = source + model.id
        router.open(model)
    }

    private var isCollectionFilter: Bool {
        if case .collection = filter { return true }
        return false
    }

    @ViewBuilder
    private var modelShelf: some View {
        let pinned = store.pinnedModels()
        let recent = store.models.count >= 4 ? store.recentlyOpened(limit: 10) : []
        let showingPinned = !pinned.isEmpty && (!showsRecentShelf || recent.isEmpty)
        let entries = showingPinned ? pinned : recent

        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(showingPinned ? "Angeheftet" : "Zuletzt angesehen")
                        .font(.title3.weight(.bold))
                        .accessibilityIdentifier("modelShelfHeading")
                    Spacer()
                    if !pinned.isEmpty && !recent.isEmpty {
                        Button(showingPinned ? "Zuletzt" : "Angeheftet") {
                            showsRecentShelf.toggle()
                        }
                        .font(.subheadline)
                        .buttonStyle(.glass)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(entries) { model in
                            ModelLink(model: model, sourceID: "shelf|" + model.id, namespace: zoom, onOpen: { open(model, from: "shelf|") }) {
                                VStack(alignment: .leading, spacing: 6) {
                                    ModelThumbnail(model: model, cornerRadius: 20, padding: 8)
                                        .frame(width: 124, height: 124)
                                    Text(model.displayName)
                                        .font(.footnote.weight(.medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 4)
                                        .frame(width: 124, alignment: .leading)
                                }
                            }
                            .accessibilityIdentifier(showingPinned ? "pinnedModel.\(model.displayName)" : "recentModel.\(model.displayName)")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()
            }
        }
    }

    private var selectionBar: some View {
        let models = selectedModels
        let allFavorite = !models.isEmpty && models.allSatisfy(store.isFavorite)
        return GlassEffectContainer {
            HStack(spacing: 4) {
                Menu {
                    Button("Originaldateien teilen", systemImage: "square.and.arrow.up") {
                        Task {
                            let urls = await store.shareableURLs(for: models)
                            if !urls.isEmpty { batchShare = ShareItem(urls: urls) }
                        }
                    }
                    Button("Modelle exportieren …", systemImage: "square.and.arrow.up.on.square") {
                        batchExport = BatchExportRequest(models: models)
                    }
                    .accessibilityIdentifier("openBatchExport")
                } label: {
                    selectionLabel("Teilen", "square.and.arrow.up")
                }
                .accessibilityIdentifier("selectionShareMenu")
                selectionAction("Favorit", allFavorite ? "star.slash" : "star") {
                    withAnimation(.snappy) { store.toggleFavorite(models) }
                }
                Menu {
                    ForEach(store.collections) { collection in
                        Button {
                            store.add(models, to: collection)
                            endSelection()
                        } label: {
                            Label(collection.name, systemImage: "folder.fill")
                        }
                    }
                    if !store.collections.isEmpty { Divider() }
                    Button {
                        namingCollectionForSelection = true
                    } label: {
                        Label("Neue Sammlung …", systemImage: "folder.badge.plus")
                    }
                } label: {
                    selectionLabel("Sammlung", "folder.badge.plus")
                }
                .accessibilityIdentifier("selectionCollectionMenu")
                selectionAction("Drucken", "printer") {
                    store.enqueue(models)
                    endSelection()
                }
                .accessibilityIdentifier("selectionEnqueue")
                selectionAction("Löschen", "trash", role: .destructive) {
                    confirmingBatchDelete = true
                }
                .accessibilityIdentifier("selectionDelete")
            }
            .padding(6)
            .glassEffect(.regular, in: Capsule())
            .padding(.horizontal)
        }
        .disabled(models.isEmpty)
        .padding(.bottom, 6)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func selectionAction(_ title: String, _ systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            selectionLabel(title, systemImage)
        }
        .buttonStyle(.plain)
        .foregroundStyle(role == .destructive ? Color.red : Color.primary)
    }

    private func selectionLabel(_ title: String, _ systemImage: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
            Text(title)
                .font(.caption2.weight(.medium))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: 76, minHeight: 48)
        .contentShape(Rectangle())
    }

    private func endSelection() {
        isSelecting = false
        selection = []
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

    private func loadSamples() {
        Task {
            do { await store.importFiles(try SampleModels.write()) }
            catch { store.showBanner(LibraryBanner(title: "Beispiele nicht verfügbar", detail: error.localizedDescription, style: .error)) }
        }
    }

    /// A single imported model is opened right away; several stay in the grid.
    private func openAfterImport(_ imported: [ModelFile]) {
        guard !imported.isEmpty else { return }
        filter = .all
        formatFilter = nil
        sourceFilter = .all
        searchText = ""
        if imported.count == 1 {
            zoomSource = "grid|" + imported[0].id
            router.open(imported[0])
        }
    }
}

private extension View {
    func libraryPresentations(_ library: LibraryView) -> some View {
        library.presentations(on: self)
    }
}
