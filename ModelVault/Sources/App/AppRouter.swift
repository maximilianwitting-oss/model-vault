import Foundation
import Observation

/// Cross-tab navigation: which area is showing and which model the library has open.
@MainActor
@Observable
final class AppRouter {
    enum Area: Hashable { case library, collections, prints }

    var area: Area = .library
    var libraryModel: ModelFile?
    var showsImportHistory = false
    /// The import whose details the history opens with.
    var focusedImportID: UUID?

    func open(_ model: ModelFile) {
        area = .library
        libraryModel = model
    }

    func showImportHistory(focusing id: UUID? = nil) {
        focusedImportID = id
        showsImportHistory = true
    }
}
