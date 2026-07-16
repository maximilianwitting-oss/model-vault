import SwiftUI

@main
struct ModelVaultApp: App {
    @State private var libraryStore = LibraryStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(libraryStore)
        }
    }
}
