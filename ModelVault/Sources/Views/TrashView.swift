import SwiftUI

struct TrashView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingEmpty = false
    @State private var purgeTarget: TrashedModel?
    @State private var errorMessage: String?
    @State private var restoring = false

    var body: some View {
        NavigationStack {
            Group {
                if store.trash.isEmpty {
                    ContentUnavailableView("Papierkorb ist leer", systemImage: "trash",
                                           description: Text("Gelöschte lokale Modelle erscheinen hier."))
                } else {
                    List {
                        Section {
                            ForEach(store.trash) { entry in
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(entry.displayName).font(.headline)
                                        Text(entry.deletedAt.formatted(date: .abbreviated, time: .omitted) + " · " +
                                             ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Menu {
                                        Button("Wiederherstellen", systemImage: "arrow.uturn.backward") {
                                            restore(entry)
                                        }
                                        Button("Endgültig löschen", systemImage: "trash", role: .destructive) {
                                            purgeTarget = entry
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                            .font(.title3)
                                            .frame(minWidth: 44, minHeight: 44)
                                    }
                                    .accessibilityLabel("Aktionen für \(entry.displayName)")
                                }
                                .swipeActions(edge: .leading) {
                                    Button("Wiederherstellen", systemImage: "arrow.uturn.backward") { restore(entry) }
                                        .tint(.accentColor)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("Löschen", systemImage: "trash") { purgeTarget = entry }
                                        .tint(.red)
                                }
                            }
                        } footer: {
                            Text("Modelle bleiben hier, bis du sie wiederherstellst oder endgültig löschst.")
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .disabled(restoring)
            .background(VaultBackground())
            .navigationTitle("Papierkorb")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !store.trash.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Leeren") { confirmingEmpty = true }
                            .accessibilityIdentifier("emptyTrash")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .animation(.snappy, value: store.trash.map(\.id))
            .confirmationDialog(store.trash.count == 1 ? "1 Modell endgültig löschen?" : "\(store.trash.count) Modelle endgültig löschen?",
                                isPresented: $confirmingEmpty, titleVisibility: .visible) {
                Button("Papierkorb leeren", role: .destructive) {
                    do { try store.emptyTrash() }
                    catch { errorMessage = error.localizedDescription }
                }
            } message: {
                Text("Das lässt sich nicht rückgängig machen.")
            }
            .confirmationDialog("Modell endgültig löschen?", isPresented: Binding(
                get: { purgeTarget != nil }, set: { if !$0 { purgeTarget = nil } }
            ), titleVisibility: .visible, presenting: purgeTarget) { entry in
                Button("Endgültig löschen", role: .destructive) {
                    do { try store.purge(entry) }
                    catch { errorMessage = error.localizedDescription }
                }
            }
            .alert("Aktion fehlgeschlagen", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func restore(_ entry: TrashedModel) {
        restoring = true
        Task {
            defer { restoring = false }
            do { try await store.restore(entry) }
            catch { errorMessage = error.localizedDescription }
        }
    }
}
