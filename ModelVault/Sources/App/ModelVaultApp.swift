import SwiftUI

@main
struct ModelVaultApp: App {
    @State private var libraryStore = LibraryStore()
    @State private var router = AppRouter()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(libraryStore)
                .environment(router)
        }
    }
}
