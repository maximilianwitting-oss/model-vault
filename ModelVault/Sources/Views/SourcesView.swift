import SwiftUI
import UniformTypeIdentifiers

struct SourcesView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var showingFolderPicker = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("App-Dokumente", systemImage: "folder")
                    Text("Dateien, die per AirDrop oder über die Dateien-App direkt in ModelVault abgelegt werden, erscheinen automatisch in der Bibliothek.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if store.bookmarkStore.folders.isEmpty {
                        Text("Noch keine Ordner hinzugefügt.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.bookmarkStore.folders) { folder in
                            Label(folder.displayName, systemImage: "folder")
                        }
                        .onDelete { indexSet in
                            // Snapshot the IDs before removing anything — removing by stale
                            // indices one at a time would shift later indices in the set.
                            let idsToRemove = indexSet.map { store.bookmarkStore.folders[$0].id }
                            idsToRemove.forEach(store.removeFolder)
                        }
                    }
                } header: {
                    Text("Verknüpfte Ordner")
                } footer: {
                    Text("Zum Beispiel ein iCloud-Drive-Ordner mit deinen 3D-Druckdateien. ModelVault durchsucht ihn automatisch nach .stl-, .obj- und .3mf-Dateien.")
                }
            }
            .navigationTitle("Bibliotheksquellen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fertig") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingFolderPicker = true
                    } label: {
                        Label("Ordner hinzufügen", systemImage: "plus")
                    }
                }
            }
            .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    store.addFolder(url)
                }
            }
        }
    }
}
