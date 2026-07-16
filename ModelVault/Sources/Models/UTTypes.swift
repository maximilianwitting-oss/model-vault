import UniformTypeIdentifiers

extension UTType {
    static let stlModel = UTType(exportedAs: "com.modelvault.stl-model")
    static let objModel = UTType(exportedAs: "com.modelvault.obj-model")
    static let threeMFModel = UTType(exportedAs: "com.modelvault.threemf-model")
}

enum ModelDocumentTypes {
    static let importableFiles: [UTType] = [.stlModel, .objModel, .threeMFModel, .usdz]
}
