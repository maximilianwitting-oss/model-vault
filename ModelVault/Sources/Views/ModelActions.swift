import SwiftUI
import UIKit

enum ModelAction {
    case share, export, rename, duplicate, favorite, delete, editNote, newCollection
}

/// Hosts the sheets/dialogs behind the per-model actions (context menu in the library, menu in
/// the viewer) so both places behave identically. Descendants trigger them through
/// `@Environment(\.performModelAction)`.
struct ModelActionsHost: ViewModifier {
    @Environment(LibraryStore.self) private var store
    var onDeleted: (ModelFile) -> Void = { _ in }

    @State private var renameTarget: ModelFile?
    @State private var deleteTarget: ModelFile?
    @State private var exportTarget: ModelFile?
    @State private var noteTarget: ModelFile?
    @State private var collectionTarget: ModelFile?
    @State private var shareItem: ShareItem?
    /// The export sheet hands its file over here; the share sheet opens once it has dismissed.
    @State private var pendingShare: ShareItem?

    func body(content: Content) -> some View {
        content
            .environment(\.performModelAction, ModelActionPerformer { action, model in
                perform(action, on: store.current(model))
            })
            .sheet(item: $renameTarget) { model in
                RenameSheet(model: model) { newName in
                    Task { await store.rename(model, to: newName) }
                }
            }
            .sheet(item: $noteTarget) { model in
                NoteSheet(model: model, note: store.note(for: model)) { note in
                    store.setNote(note, for: model)
                }
            }
            .sheet(item: $collectionTarget) { model in
                TextPromptSheet(title: "Neue Sammlung", placeholder: "z. B. Halterungen", actionTitle: "Erstellen") { name in
                    store.createCollection(named: name, adding: [model])
                }
            }
            .sheet(item: $exportTarget, onDismiss: {
                shareItem = pendingShare
                pendingShare = nil
            }) { model in
                ExportSheet(model: model) { url in
                    pendingShare = ShareItem(urls: [url])
                }
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: item.urls)
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
            .confirmationDialog(
                deleteTarget.map { "„\($0.displayName)“ löschen?" } ?? "",
                isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { model in
                Button("Endgültig löschen", role: .destructive) {
                    store.delete(model)
                    onDeleted(model)
                }
                .accessibilityIdentifier("confirmDelete")
            } message: { model in
                Text(model.sourceID == nil
                     ? "Die Datei wird von diesem Gerät entfernt."
                     : "Die Datei wird auch aus dem verknüpften Ordner gelöscht.")
            }
    }

    private func perform(_ action: ModelAction, on model: ModelFile) {
        switch action {
        case .favorite:
            withAnimation(.snappy) { store.toggleFavorite(model) }
        case .rename:
            renameTarget = model
        case .delete:
            deleteTarget = model
        case .duplicate:
            Task { await store.duplicate(model) }
        case .editNote:
            noteTarget = model
        case .newCollection:
            collectionTarget = model
        case .export:
            exportTarget = model
        case .share:
            Task {
                do {
                    shareItem = ShareItem(urls: [try await store.shareableURL(for: model)])
                } catch {
                    store.showBanner(LibraryBanner(title: "Teilen nicht möglich", detail: error.localizedDescription, style: .error))
                }
            }
        }
    }
}

struct ModelActionPerformer {
    let run: (ModelAction, ModelFile) -> Void
    func callAsFunction(_ action: ModelAction, _ model: ModelFile) { run(action, model) }
}

extension EnvironmentValues {
    @Entry var performModelAction = ModelActionPerformer { _, _ in }
}

extension View {
    func modelActionsHost(onDeleted: @escaping (ModelFile) -> Void = { _ in }) -> some View {
        modifier(ModelActionsHost(onDeleted: onDeleted))
    }
}

/// Menu items shared by the library's context menu and the viewer's "…" menu.
struct ModelActionMenuItems: View {
    let model: ModelFile
    var includeDestructive = true
    @Environment(LibraryStore.self) private var store
    @Environment(\.performModelAction) private var perform

    var body: some View {
        Button {
            perform(.favorite, model)
        } label: {
            store.isFavorite(model)
                ? Label("Aus Favoriten entfernen", systemImage: "star.slash")
                : Label("Zu Favoriten", systemImage: "star")
        }
        CollectionMembershipMenu(model: model)
        Button { perform(.editNote, model) } label: {
            store.note(for: model).isEmpty
                ? Label("Notiz hinzufügen", systemImage: "note.text.badge.plus")
                : Label("Notiz bearbeiten", systemImage: "note.text")
        }
        Divider()
        Button { perform(.share, model) } label: {
            Label("Teilen …", systemImage: "square.and.arrow.up")
        }
        Button { perform(.export, model) } label: {
            Label("Für 3D-Druck exportieren …", systemImage: "printer")
        }
        Divider()
        Button { perform(.rename, model) } label: {
            Label("Umbenennen", systemImage: "pencil")
        }
        Button { perform(.duplicate, model) } label: {
            Label("Duplizieren", systemImage: "plus.square.on.square")
        }
        if includeDestructive {
            Divider()
            Button(role: .destructive) { perform(.delete, model) } label: {
                Label("Löschen", systemImage: "trash")
            }
        }
    }
}

/// "Sammlungen" submenu: toggle membership in each collection or start a new one.
struct CollectionMembershipMenu: View {
    let model: ModelFile
    @Environment(LibraryStore.self) private var store
    @Environment(\.performModelAction) private var perform

    var body: some View {
        Menu {
            ForEach(store.collections) { collection in
                Toggle(isOn: Binding(
                    get: { store.isMember(model, of: collection) },
                    set: { _ in store.toggle(model, in: collection) }
                )) {
                    Label(collection.name, systemImage: "folder.fill")
                }
            }
            if !store.collections.isEmpty { Divider() }
            Button { perform(.newCollection, model) } label: {
                Label("Neue Sammlung …", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("Sammlungen", systemImage: "folder")
        }
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
