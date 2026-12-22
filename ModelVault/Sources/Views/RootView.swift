import SwiftUI

struct RootView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @State private var pendingImportedModel: ModelFile?

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.area) {
            Tab("Bibliothek", systemImage: "square.grid.2x2.fill", value: AppRouter.Area.library) {
                LibraryView()
            }
            Tab("Sammlungen", systemImage: "square.stack.fill", value: AppRouter.Area.collections) {
                CollectionsView()
            }
            Tab("Druckliste", systemImage: "printer.fill", value: AppRouter.Area.prints) {
                PrintQueueView()
            }
            .badge(store.openPrintCount)
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(isPresented: $router.showsImportHistory, onDismiss: {
            if let model = pendingImportedModel { router.open(model) }
            pendingImportedModel = nil
        }) {
            ImportHistoryView(focusedID: router.focusedImportID) { pendingImportedModel = $0 }
        }
        // Above the tabs so messages also reach the viewer, collections and the print list.
        .overlay(alignment: .top) { BannerHost() }
    }
}

/// Shows the store's current message and reads `store.banner` on its own, so a new message
/// doesn't re-evaluate the tabs underneath.
private struct BannerHost: View {
    @Environment(LibraryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let banner = store.banner {
                BannerView(
                    banner: banner,
                    onDetails: banner.importActivityID.map { id in { router.showImportHistory(focusing: id) } },
                    onUndo: banner.undoTrashIDs.isEmpty ? nil : { Task { await store.undoDelete(banner.undoTrashIDs) } },
                    onDismiss: { store.banner = nil }
                )
                .frame(maxWidth: 520)
                // Below the navigation bar: a message must never cover back, favorite or menu buttons.
                .padding(.top, 60)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .id(banner.id)
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.2), value: store.banner)
        .sensoryFeedback(trigger: store.banner) { _, banner in
            switch banner?.style {
            case .success: .success
            case .warning: .warning
            case .error: .error
            default: nil
            }
        }
    }
}
