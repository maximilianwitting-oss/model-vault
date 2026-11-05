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
    case all, favorites, format(ModelFormat), collection(UUID)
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
    @State private var showingSettings = false
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    @State private var confirmingBatchDelete = false
    @State private var namingCollectionForSelection = false
    @State private var creatingCollection = false
    @State private var renamingCollection: ModelCollection?
    @State private var deletingCollection: ModelCollection?
    @State private var batchShare: ShareItem?
    @AppStorage("librarySort") private var sort: LibrarySort = .newest
    @AppStorage("libraryShowsList") private var showsList = false

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 230), spacing: 16)]

    private var visibleModels: [ModelFile] {
        var result = store.models
        switch filter {
        case .all: break
        case .favorites: result = result.filter { store.isFavorite($0) }
        case .format(let format): result = result.filter { $0.format == format }
        case .collection(let id):
            if let collection = store.collections.first(where: { $0.id == id }) {
                result = result.filter { store.isMember($0, of: collection) }
            }
        }
        if !searchText.isEmpty {
            result = result.filter {
                $0.displayName.localizedCaseInsensitiveContains(searchText)
                    || store.note(for: $0).localizedCaseInsensitiveContains(searchText)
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

    private var recentModels: [ModelFile] {
        guard filter == .all, searchText.isEmpty, !isSelecting, store.models.count >= 4 else { return [] }
        return store.recentlyOpened(limit: 10)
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
                        if !isSelecting { header }
                        if !recentModels.isEmpty { recentStrip }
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
            .navigationTitle(isSelecting ? (selection.isEmpty ? "Auswählen" : "\(selection.count) ausgewählt") : "ModelVault")
            .searchable(text: $searchText, prompt: "Namen und Notizen durchsuchen")
            .refreshable { await store.rescan() }
            .toolbar { toolbarContent }
            .overlay { if isDropTargeted { dropOverlay } }
            .safeAreaInset(edge: .bottom) {
                if isSelecting { selectionBar }
            }
            .overlay(alignment: .bottom) {
                if let banner = store.banner {
                    BannerView(banner: banner) { withAnimation { store.banner = nil } }
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .id(banner.id)
                }
            }
            .animation(.spring(duration: 0.35), value: store.banner)
            .animation(.snappy, value: isSelecting)
            .sensoryFeedback(trigger: store.banner) { _, banner in
                switch banner?.style {
                case .success: .success
                case .warning: .warning
                case .error: .error
                default: nil
                }
            }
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
                await runDebugImport()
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

    /// Simulator testing of the import pipeline without driving the document picker:
    /// MV_DEBUG_IMPORT=/path/a.stl:/path/b.zip
    private func runDebugImport() async {
        #if DEBUG
        guard let paths = ProcessInfo.processInfo.environment["MV_DEBUG_IMPORT"] else { return }
        let urls: [URL] = paths.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        await openAfterImport(store.importFiles(urls))
        #endif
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
                ForEach(store.collections) { collection in
                    FilterChip(
                        title: collection.name,
                        systemImage: "folder.fill",
                        iconTint: collection.color,
                        isSelected: filter == .collection(collection.id)
                    ) {
                        filter = .collection(collection.id)
                    }
                    .contextMenu {
                        Button { renamingCollection = collection } label: {
                            Label("Umbenennen", systemImage: "pencil")
                        }
                        Button(role: .destructive) { deletingCollection = collection } label: {
                            Label("Sammlung löschen", systemImage: "trash")
                        }
                    }
                }
                Button {
                    creatingCollection = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
                .accessibilityLabel("Neue Sammlung")
                .accessibilityIdentifier("newCollectionChip")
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
            Text(searchText.isEmpty
                 ? (isCollectionFilter ? "Füge Modelle über „…“ → Sammlungen oder die Auswahl hinzu." : "In dieser Auswahl gibt es noch keine Modelle.")
                 : "Kein Modell passt zu „\(searchText)“.")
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
                Picker("Sortieren", selection: $sort) {
                    ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                }
                Picker("Darstellung", selection: $showsList) {
                    Label("Raster", systemImage: "square.grid.2x2").tag(false)
                    Label("Liste", systemImage: "list.bullet").tag(true)
                }
                Divider()
                Button {
                    isSelecting = true
                } label: {
                    Label("Auswählen", systemImage: "checkmark.circle")
                }
                .disabled(store.models.isEmpty)
                .accessibilityIdentifier("startSelection")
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


    /// The library's sheets and dialogs, split out of `body` so the type checker can cope.
    fileprivate func presentations<Content: View>(on content: Content) -> some View {
        content
            .sheet(isPresented: $showingSources) {
                SourcesView()
            }
            .sheet(isPresented: $showingSettings, onDismiss: runPendingAction) {
                SettingsView { pendingAction = $0 }
            }
            .sheet(isPresented: $creatingCollection) {
                TextPromptSheet(title: "Neue Sammlung", placeholder: "z. B. Halterungen", actionTitle: "Erstellen") { name in
                    if let collection = store.createCollection(named: name) { filter = .collection(collection.id) }
                }
            }
            .sheet(isPresented: $namingCollectionForSelection) {
                TextPromptSheet(title: "Neue Sammlung", placeholder: "z. B. Halterungen", actionTitle: "Erstellen") { name in
                    store.createCollection(named: name, adding: selectedModels)
                    endSelection()
                }
            }
            .sheet(item: $renamingCollection) { collection in
                TextPromptSheet(title: "Sammlung umbenennen", initialText: collection.name) { name in
                    store.renameCollection(collection, to: name)
                }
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
                Button("Endgültig löschen", role: .destructive) {
                    store.delete(selectedModels)
                    endSelection()
                }
                .accessibilityIdentifier("confirmBatchDelete")
            } message: {
                Text("Die Dateien werden von diesem Gerät bzw. aus den verknüpften Ordnern entfernt.")
            }
            .confirmationDialog(
                deletingCollection.map { "Sammlung „\($0.name)“ löschen?" } ?? "",
                isPresented: Binding(get: { deletingCollection != nil }, set: { if !$0 { deletingCollection = nil } }),
                titleVisibility: .visible,
                presenting: deletingCollection
            ) { collection in
                Button("Sammlung löschen", role: .destructive) {
                    if filter == .collection(collection.id) { filter = .all }
                    store.deleteCollection(collection)
                }
            } message: { _ in
                Text("Die Modelle selbst bleiben in deiner Bibliothek.")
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
            Button {
                selectedModel = model
            } label: {
                content()
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    isSelecting = true
                    selection = [model.id]
                } label: {
                    Label("Auswählen", systemImage: "checkmark.circle")
                }
                ModelActionMenuItems(model: model)
            } preview: {
                ModelThumbnail(model: model, cornerRadius: 0, padding: 20)
                    .frame(width: 280, height: 280)
                    .environment(store)
            }
        }
    }

    private var isCollectionFilter: Bool {
        if case .collection = filter { return true }
        return false
    }

    private var recentStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Zuletzt angesehen")
                .font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(recentModels) { model in
                        Button {
                            selectedModel = model
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                ModelThumbnail(model: model, cornerRadius: 16, padding: 8)
                                    .frame(width: 92, height: 92)
                                Text(model.displayName)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .frame(width: 92, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu { ModelActionMenuItems(model: model) }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
        }
    }

    private var selectionBar: some View {
        let models = selectedModels
        let allFavorite = !models.isEmpty && models.allSatisfy(store.isFavorite)
        return GlassEffectContainer {
            HStack(spacing: 4) {
                selectionAction("Teilen", "square.and.arrow.up") {
                    Task { batchShare = ShareItem(urls: await store.shareableURLs(for: models)) }
                }
                selectionAction(allFavorite ? "Kein Favorit" : "Favorit", allFavorite ? "star.slash" : "star") {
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
                selectionAction("Löschen", "trash", role: .destructive) {
                    confirmingBatchDelete = true
                }
                .accessibilityIdentifier("selectionDelete")
            }
            .padding(6)
            .glassEffect(.regular, in: Capsule())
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
        .frame(width: 76, height: 48)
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

    /// A single imported model is opened right away; several stay in the grid.
    private func openAfterImport(_ imported: [ModelFile]) {
        filter = .all
        if imported.count == 1 {
            selectedModel = imported[0]
        }
    }
}

private extension View {
    func libraryPresentations(_ library: LibraryView) -> some View {
        library.presentations(on: self)
    }
}
