import SwiftUI
import _RealityKit_SwiftUI
import _SceneKit_SwiftUI

struct ScanView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var coordinator = ObjectCaptureCoordinator()
    @State private var modelName = ""

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if !ObjectCaptureCoordinator.isSupported {
                unsupportedView
            } else {
                switch coordinator.phase {
                case .idle:
                    startView
                case .capturing:
                    if let session = coordinator.session {
                        captureView(session: session)
                    }
                case .processing(let progress):
                    processingView(progress: progress)
                case .completed(let modelURL):
                    reviewView(modelURL: modelURL)
                case .failed(let message):
                    failedView(message: message)
                }
            }
        }
        .onDisappear {
            if case .capturing = coordinator.phase {
                coordinator.cancelCapture()
            }
        }
    }

    private var unsupportedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 44))
            Text("LiDAR-Scan nicht verfügbar")
                .font(.title3.weight(.semibold))
            Text("Für die Objekterfassung wird ein iPhone Pro mit LiDAR-Scanner benötigt.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)
            closeButton
        }
        .foregroundStyle(.white)
    }

    private var startView: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "viewfinder")
                .font(.system(size: 56))
            Text("Objekt scannen")
                .font(.title2.weight(.semibold))
            Text("Platziere das Objekt auf einer freien Fläche mit gutem Licht und umrunde es langsam.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 40)
            Spacer()
            Button("Scan starten") {
                coordinator.startNewCapture()
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            closeButton
                .padding(.top, 4)
        }
        .foregroundStyle(.white)
        .padding()
    }

    private func captureView(session: ObjectCaptureSession) -> some View {
        ZStack {
            ObjectCaptureView(session: session)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Button {
                        coordinator.cancelCapture()
                    } label: {
                        Image(systemName: "xmark")
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.glass)

                    Spacer()

                    Text("\(session.numberOfShotsTaken) Fotos")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: Capsule())
                }
                .padding()

                Spacer()

                GlassEffectContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        captureStateControl(session: session)
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .task(id: session.id) {
            for await state in session.stateUpdates {
                switch state {
                case .completed:
                    coordinator.beginReconstruction()
                case .failed(let error):
                    coordinator.fail(error.localizedDescription)
                default:
                    break
                }
            }
        }
    }

    @ViewBuilder
    private func captureStateControl(session: ObjectCaptureSession) -> some View {
        switch session.state {
        case .ready:
            Button("Objekt erkennen") {
                _ = session.startDetecting()
            }
            .buttonStyle(.glassProminent)
        case .detecting:
            Button("Aufnahme starten") {
                session.startCapturing()
            }
            .buttonStyle(.glassProminent)
        case .capturing:
            Button("Fertig") {
                coordinator.finishCapture()
            }
            .buttonStyle(.glassProminent)
        default:
            EmptyView()
        }
    }

    private func processingView(progress: Double) -> some View {
        VStack(spacing: 20) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .frame(width: 220)
            Text("Modell wird berechnet …")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("\(Int(progress * 100)) %")
                .font(.title2.weight(.semibold).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(28)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func reviewView(modelURL: URL) -> some View {
        VStack(spacing: 0) {
            if let scene = try? ModelLoader.loadScene(from: modelURL, format: .usdz) {
                SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
                Text("Vorschau nicht verfügbar")
                    .foregroundStyle(.secondary)
                Spacer()
            }

            VStack(spacing: 12) {
                TextField("Name des Modells", text: $modelName)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)

                HStack(spacing: 12) {
                    Button(role: .destructive) {
                        coordinator.reset()
                    } label: {
                        Text("Verwerfen").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)

                    Button {
                        saveScan(modelURL: modelURL)
                    } label: {
                        Text("Speichern").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                }
                .padding(.horizontal)
            }
            .padding(.vertical, 20)
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            if modelName.isEmpty {
                modelName = "Scan \(Date().formatted(date: .abbreviated, time: .shortened))"
            }
        }
    }

    private func failedView(message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 44))
            Text(message)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("Erneut versuchen") {
                coordinator.reset()
            }
            .buttonStyle(.glassProminent)
            closeButton
        }
        .foregroundStyle(.white)
    }

    private var closeButton: some View {
        Button("Schließen") { dismiss() }
            .buttonStyle(.glass)
    }

    private func saveScan(modelURL: URL) {
        let trimmedName = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (trimmedName.isEmpty ? "Scan" : trimmedName) + ".usdz"

        do {
            try store.importFile(from: modelURL, preferredName: finalName)
        } catch {
            coordinator.fail("Speichern fehlgeschlagen: \(error.localizedDescription)")
            return
        }

        Task {
            await store.rescan()
            coordinator.reset()
            dismiss()
        }
    }
}
