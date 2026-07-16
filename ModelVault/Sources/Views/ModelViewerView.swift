import SwiftUI
import _SceneKit_SwiftUI

struct ModelViewerView: View {
    let model: ModelFile
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var scene: SCNScene?
    @State private var errorMessage: String?
    @State private var showingEditor = false

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            if let scene {
                SceneView(
                    scene: scene,
                    options: [.allowsCameraControl, .autoenablesDefaultLighting]
                )
                .ignoresSafeArea()
            } else if let errorMessage {
                ContentUnavailableView(errorMessage, systemImage: "exclamationmark.triangle")
            } else {
                ProgressView("Wird geladen …")
            }

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.glass)

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(model.displayName)
                            .font(.headline)
                            .lineLimit(1)
                        Text("\(model.format.displayName) · \(model.formattedSize)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: Capsule())
                }
                .padding()
                Spacer()
                HStack {
                    Spacer()
                    Button {
                        showingEditor = true
                    } label: {
                        Label("Bearbeiten", systemImage: "cube.transparent.fill")
                    }
                    .buttonStyle(.glassProminent)
                }
                .padding()
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: model.id) {
            await loadScene()
        }
        .fullScreenCover(isPresented: $showingEditor) {
            CADEditorView(baseModel: model)
        }
    }

    private func loadScene() async {
        do {
            scene = try store.withSecurityScopedAccess(for: model) { url in
                try ModelLoader.loadScene(from: url, format: model.format)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
