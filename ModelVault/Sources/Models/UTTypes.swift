import UniformTypeIdentifiers

extension UTType {
    /// iOS already declares STL/OBJ/PLY itself, so files from Files/iCloud/Mail carry these
    /// system identifiers. Accepting only our own `com.modelvault.*` ids made every .stl and
    /// .obj appear greyed out in the document picker — always match the system types first.
    static let systemSTL = UTType("public.standard-tesselated-geometry-format")
    static let systemOBJ = UTType("public.geometry-definition-format")
    static let systemPLY = UTType("public.polygon-file-format")
    static let threeMFModel = UTType(importedAs: "com.modelvault.threemf-model")
}

enum ModelDocumentTypes {
    /// Everything the importer accepts. Built from both the well-known identifiers and whatever
    /// type the running system maps each extension to (another installed app may have claimed
    /// .3mf under its own identifier), plus ZIP archives as downloaded from Printables/Thingiverse.
    static let importableFiles: [UTType] = {
        var types: [UTType] = [.usdz, .threeDContent, .zip, .threeMFModel]
        types += [UTType.systemSTL, .systemOBJ, .systemPLY].compactMap { $0 }
        for ext in ModelFormat.scannableExtensions.union(["zip"]) {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }()

    static let archiveExtensions: Set<String> = ["zip"]

    static func isSupported(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ModelFormat.scannableExtensions.contains(ext) || archiveExtensions.contains(ext)
    }
}
