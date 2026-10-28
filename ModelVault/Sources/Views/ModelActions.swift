import SwiftUI
import UIKit

enum ModelAction {
    case share, exportSTL, rename, duplicate, favorite, delete
}

/// Hosts the sheets/dialogs behind the per-model actions (context menu in the library, menu in
/// the viewer) so both places behave identically. Descendants trigger them through
/// `@Environment(\.performModelAction)`.
struct ModelActionsHost: ViewModifier {
    @Environment(LibraryStore.self) private var store
    var onDeleted: (ModelFile) -> Void = { _ in }

    @State private var renameTarget: ModelFile?
    @State private var deleteTarget: ModelFile?
    @State private var shareItem: ShareItem?

    func body(content: Content) -> some View {
        content
            .environment(\.performModelAction, ModelActionPerformer { action, model in
                perform(action, on: model)
            })
            .sheet(item: $renameTarget) { model in
                RenameSheet(model: model) { newName in
                    Task { await store.rename(model, to: newName) }
                }
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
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
        case .share:
            Task {
                do {
                    shareItem = ShareItem(url: try await store.shareableURL(for: model))
                } catch {
                    store.showBanner(LibraryBanner(title: "Teilen nicht möglich", detail: error.localizedDescription, style: .error))
                }
            }
        case .exportSTL:
            Task {
                store.showBanner(LibraryBanner(title: "STL wird erstellt …", style: .progress), autoHide: false)
                do {
                    let url = try await store.exportSTL(for: model)
                    store.banner = nil
                    shareItem = ShareItem(url: url)
                } catch {
                    store.showBanner(LibraryBanner(title: "STL-Export fehlgeschlagen", detail: error.localizedDescription, style: .error))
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
        Button { perform(.share, model) } label: {
            Label("Teilen …", systemImage: "square.and.arrow.up")
        }
        if model.format != .stl {
            Button { perform(.exportSTL, model) } label: {
                Label("Als STL für 3D-Druck exportieren", systemImage: "printer")
            }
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

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
