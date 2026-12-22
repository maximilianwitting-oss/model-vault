import SwiftUI

/// What a collection screen lists: one of the user's collections or an automatic group.
enum CollectionScope: Hashable {
    case collection(UUID), favorites, designs, printed, unsorted

    var systemImage: String {
        switch self {
        case .collection: "folder.fill"
        case .favorites: "star.fill"
        case .designs: "pencil.and.ruler.fill"
        case .printed: "checkmark.circle.fill"
        case .unsorted: "tray.fill"
        }
    }

    @MainActor
    func title(in store: LibraryStore) -> String {
        switch self {
        case .collection(let id): store.collections.first { $0.id == id }?.name ?? "Sammlung"
        case .favorites: "Favoriten"
        case .designs: "Entwürfe"
        case .printed: "Gedruckt"
        case .unsorted: "Ohne Sammlung"
        }
    }

    @MainActor
    func models(in store: LibraryStore) -> [ModelFile] {
        switch self {
        case .collection(let id):
            guard let collection = store.collections.first(where: { $0.id == id }) else { return [] }
            return store.models.filter { store.isMember($0, of: collection) }
        case .favorites: return store.models.filter(store.isFavorite)
        case .designs: return store.models.filter(store.hasDesign)
        case .printed: return store.models.filter(store.hasBeenPrinted)
        case .unsorted: return store.models.filter { store.collections(of: $0).isEmpty }
        }
    }
}

struct CollectionsView: View {
    @Environment(LibraryStore.self) private var store
    private enum Route: Hashable { case scope(CollectionScope), model(ModelFile, source: String) }
    @State private var path: [Route] = []
    @State private var creating = false
    @State private var renaming: ModelCollection?
    @State private var deleting: ModelCollection?
    @Namespace private var zoom

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: 16)]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if store.collections.isEmpty {
                        emptyHint
                    } else {
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(store.collections) { collection in
                                card(collection)
                            }
                        }
                        .animation(.snappy, value: store.collections)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Automatisch").font(.title3.weight(.bold))
                        VStack(spacing: 0) {
                            automaticRow(.favorites, tint: Color(red: 0.93, green: 0.64, blue: 0.05))
                            Divider().padding(.leading, 56)
                            automaticRow(.designs, tint: .accentColor)
                            Divider().padding(.leading, 56)
                            automaticRow(.printed, tint: .green)
                            Divider().padding(.leading, 56)
                            automaticRow(.unsorted, tint: .secondary)
                        }
                        .background(Color.vaultSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .background(VaultBackground())
            .navigationTitle("Sammlungen")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Neue Sammlung", systemImage: "plus") { creating = true }
                        .accessibilityIdentifier("newCollection")
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .scope(let scope):
                    CollectionDetailView(scope: scope, namespace: zoom) {
                        path.append(.model($0, source: $0.id))
                    } onRemoved: { path = [] }
                case .model(let model, let source):
                    ModelViewerView(model: model)
                        .navigationTransition(.zoom(sourceID: source, in: zoom))
                }
            }
        }
        .modelActionsHost { deleted in
            if case .model(let open, _) = path.last, store.isSame(open, deleted) { path.removeLast() }
        }
        .sheet(isPresented: $creating) {
            TextPromptSheet(title: "Neue Sammlung", placeholder: "z. B. Halterungen", actionTitle: "Erstellen") {
                store.createCollection(named: $0)
            }
        }
        .collectionEditing(renaming: $renaming, deleting: $deleting)
    }

    private var emptyHint: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ordne Modelle nach Projekt, Raum oder Beschenkten. Ein Modell kann in mehreren Sammlungen liegen.")
                .foregroundStyle(.secondary)
            Button("Erste Sammlung anlegen", systemImage: "folder.badge.plus") { creating = true }
                .buttonStyle(.glassProminent)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.vaultSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func card(_ collection: ModelCollection) -> some View {
        let models = CollectionScope.collection(collection.id).models(in: store)
        return NavigationLink(value: Route.scope(.collection(collection.id))) {
            VStack(alignment: .leading, spacing: 8) {
                CollectionCover(models: Array(models.prefix(4)), tint: collection.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(collection.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(models.count == 1 ? "1 Modell" : "\(models.count) Modelle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            CollectionEditItems(collection: collection, renaming: $renaming, deleting: $deleting)
        }
        .transition(.scale(scale: 0.8).combined(with: .opacity))
    }

    private func automaticRow(_ scope: CollectionScope, tint: Color) -> some View {
        NavigationLink(value: Route.scope(scope)) {
            HStack(spacing: 14) {
                Image(systemName: scope.systemImage)
                    .foregroundStyle(tint)
                    .frame(width: 28)
                Text(scope.title(in: store))
                Spacer()
                Text(scope.models(in: store).count.formatted())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Up to four models of the collection on a plate in the collection's color.
private struct CollectionCover: View {
    let models: [ModelFile]
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(tint.opacity(0.20))
            if models.isEmpty {
                Image(systemName: "folder")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(tint)
            } else if models.count == 1 {
                ModelThumbnail(model: models[0], cornerRadius: 15, padding: 12).padding(8)
            } else {
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach([0, 2], id: \.self) { row in
                        GridRow {
                            ForEach([row, row + 1], id: \.self) { index in
                                if index < models.count {
                                    ModelThumbnail(model: models[index], cornerRadius: 15, padding: 4)
                                } else {
                                    RoundedRectangle(cornerRadius: 15, style: .continuous).fill(tint.opacity(0.14))
                                }
                            }
                        }
                    }
                }
                .padding(8)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

struct CollectionDetailView: View {
    let scope: CollectionScope
    let namespace: Namespace.ID
    let onOpen: (ModelFile) -> Void
    let onRemoved: () -> Void
    @Environment(LibraryStore.self) private var store
    @State private var renaming: ModelCollection?
    @State private var deleting: ModelCollection?

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 230), spacing: 16)]

    private var collection: ModelCollection? {
        guard case .collection(let id) = scope else { return nil }
        return store.collections.first { $0.id == id }
    }

    var body: some View {
        let models = scope.models(in: store)
        ScrollView {
            if models.isEmpty {
                ContentUnavailableView("Noch leer", systemImage: scope.systemImage, description: Text(emptyText))
                    .padding(.top, 60)
            } else {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(models) { model in
                        ModelLink(model: model, sourceID: model.id, namespace: namespace, onOpen: { onOpen(model) }) {
                            ModelCard(model: model)
                        }
                    }
                }
                .padding()
                .animation(.snappy, value: models.map(\.id))
            }
        }
        .background(VaultBackground())
        .navigationTitle(scope.title(in: store))
        .toolbar {
            if !models.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Alle auf die Druckliste", systemImage: "printer") { store.enqueue(models) }
                }
            }
            if let collection {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Sammlung bearbeiten", systemImage: "ellipsis") {
                        CollectionEditItems(collection: collection, renaming: $renaming, deleting: $deleting)
                    }
                }
            }
        }
        .collectionEditing(renaming: $renaming, deleting: $deleting, onDeleted: onRemoved)
    }

    private var emptyText: String {
        switch scope {
        case .collection: "Halte in der Bibliothek ein Modell gedrückt und wähle „Sammlungen“."
        case .favorites: "Markiere Modelle mit dem Stern, um sie hier zu sammeln."
        case .designs: "Im Editor erstellte Modelle erscheinen hier und bleiben bearbeitbar."
        case .printed: "Hake Modelle in der Druckliste ab, dann erscheinen sie hier."
        case .unsorted: "Alle Modelle sind einsortiert."
        }
    }
}

private struct CollectionEditItems: View {
    let collection: ModelCollection
    @Binding var renaming: ModelCollection?
    @Binding var deleting: ModelCollection?
    @Environment(LibraryStore.self) private var store

    private static let colorNames = ["Blau", "Orange", "Grün", "Violett", "Gelb", "Rot", "Türkis"]

    var body: some View {
        Button("Umbenennen", systemImage: "pencil") { renaming = collection }
        Picker("Farbe", systemImage: "paintpalette", selection: Binding(
            get: { collection.colorIndex % ModelCollection.palette.count },
            set: { store.setColor($0, for: collection) }
        )) {
            ForEach(Array(Self.colorNames.enumerated()), id: \.offset) { index, name in
                Text(name).tag(index)
            }
        }
        .pickerStyle(.menu)
        Divider()
        Button("Sammlung löschen", systemImage: "trash", role: .destructive) { deleting = collection }
    }
}

extension View {
    /// The rename sheet and delete confirmation behind every "edit collection" menu.
    func collectionEditing(renaming: Binding<ModelCollection?>, deleting: Binding<ModelCollection?>,
                           onDeleted: @escaping () -> Void = {}) -> some View {
        modifier(CollectionEditing(renaming: renaming, deleting: deleting, onDeleted: onDeleted))
    }
}

private struct CollectionEditing: ViewModifier {
    @Binding var renaming: ModelCollection?
    @Binding var deleting: ModelCollection?
    let onDeleted: () -> Void
    @Environment(LibraryStore.self) private var store

    func body(content: Content) -> some View {
        content
            .sheet(item: $renaming) { collection in
                TextPromptSheet(title: "Sammlung umbenennen", initialText: collection.name) {
                    store.renameCollection(collection, to: $0)
                }
            }
            .confirmationDialog(
                deleting.map { "Sammlung „\($0.name)“ löschen?" } ?? "",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible, presenting: deleting
            ) { collection in
                Button("Sammlung löschen", role: .destructive) {
                    store.deleteCollection(collection)
                    onDeleted()
                }
            } message: { _ in
                Text("Die Modelle selbst bleiben in deiner Bibliothek.")
            }
    }
}
