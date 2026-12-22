import SwiftUI
import UniformTypeIdentifiers

struct SourcesView: View {
    let onSelect: (LibrarySourceFilter) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var showingFolderPicker = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    sourceRow(
                        title: "Auf diesem Gerät",
                        subtitle: "Lokaler ModelVault-Ordner in der Dateien-App",
                        icon: "iphone",
                        tint: .accentColor,
                        count: store.modelCount(inSource: nil), source: .local
                    )
                } footer: {
                    Text("Importierte, geteilte, per AirDrop empfangene, erstellte und gescannte Modelle landen hier.")
                }

                Section {
                    if store.bookmarkStore.folders.isEmpty {
                        Button {
                            showingFolderPicker = true
                        } label: {
                            Label("Ordner verknüpfen …", systemImage: "folder.badge.plus")
                        }
                    } else {
                        ForEach(store.bookmarkStore.folders) { folder in
                            sourceRow(
                                title: folder.displayName,
                                subtitle: store.bookmarkStore.resolve(folder) == nil ? "Nicht erreichbar – erneut verknüpfen" : "Wird automatisch durchsucht",
                                icon: "folder.fill",
                                tint: .orange,
                                count: store.modelCount(inSource: folder.id), source: .folder(folder.id)
                            )
                            .swipeActions {
                                Button(role: .destructive) {
                                    store.removeFolder(folder.id)
                                } label: {
                                    Label("Trennen", systemImage: "link.badge.minus")
                                }
                            }
                        }
                    }
                } header: {
                    Text("Verknüpfte Ordner")
                } footer: {
                    Text("Zum Beispiel ein iCloud-Drive-Ordner mit deinen 3D-Druckdateien. ModelVault liest die Dateien dort direkt, ohne sie zu kopieren, und findet neue Dateien automatisch. Trennen löscht keine Dateien.")
                }

                if store.pendingCloudDownloads > 0 {
                    Section {
                        Label("\(store.pendingCloudDownloads) Dateien werden aus iCloud geladen", systemImage: "icloud.and.arrow.down")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(VaultBackground())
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

    private func sourceRow(title: String, subtitle: String, icon: String, tint: Color, count: Int, source: LibrarySourceFilter) -> some View {
        Button {
            onSelect(source)
            dismiss()
        } label: {
            sourceLabel(title: title, subtitle: subtitle, icon: icon, tint: tint, count: count)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(source == .local ? "libraryLocalSource" : "libraryLinkedSource")
    }

    private func sourceLabel(title: String, subtitle: String, icon: String, tint: Color, count: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(count)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}
