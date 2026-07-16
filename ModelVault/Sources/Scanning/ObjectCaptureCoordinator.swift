import Foundation
import RealityKit
import _RealityKit_SwiftUI
import Observation

enum ScanPhase: Equatable {
    case idle
    case capturing
    case processing(progress: Double)
    case completed(modelURL: URL)
    case failed(String)
}

/// Drives the on-device LiDAR Object Capture flow: guided photo capture via `ObjectCaptureSession`,
/// then on-device photogrammetry reconstruction to a textured .usdz via `PhotogrammetrySession`.
@MainActor
@Observable
final class ObjectCaptureCoordinator {
    private(set) var phase: ScanPhase = .idle
    private(set) var session: ObjectCaptureSession?

    /// Both guided capture (needs LiDAR) and on-device reconstruction (needs a fast enough
    /// chip, e.g. A17 Pro+) must be available — capturing on a device that can't reconstruct
    /// on-device would be a dead end.
    static var isSupported: Bool {
        ObjectCaptureSession.isSupported && PhotogrammetrySession.isSupported
    }

    private var captureFolder: URL?

    func startNewCapture() {
        guard ObjectCaptureCoordinator.isSupported else {
            phase = .failed("Dieses Gerät unterstützt keine LiDAR-Objekterfassung.")
            return
        }

        let baseFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Scans", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let imagesFolder = baseFolder.appendingPathComponent("Images", isDirectory: true)
        try? FileManager.default.createDirectory(at: imagesFolder, withIntermediateDirectories: true)
        captureFolder = baseFolder

        let newSession = ObjectCaptureSession()
        newSession.start(imagesDirectory: imagesFolder)
        session = newSession
        phase = .capturing
    }

    func finishCapture() {
        session?.finish()
    }

    func cancelCapture() {
        session?.cancel()
        reset()
    }

    func beginReconstruction() {
        guard let captureFolder else { return }
        let imagesFolder = captureFolder.appendingPathComponent("Images", isDirectory: true)
        phase = .processing(progress: 0)

        Task {
            do {
                let photogrammetrySession = try PhotogrammetrySession(input: imagesFolder)
                let outputURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension("usdz")

                try photogrammetrySession.process(requests: [.modelFile(url: outputURL, detail: .reduced)])

                for try await output in photogrammetrySession.outputs {
                    switch output {
                    case .processingComplete:
                        phase = .completed(modelURL: outputURL)
                    case .requestProgress(_, let fractionComplete):
                        phase = .processing(progress: fractionComplete)
                    case .requestError(_, let error):
                        phase = .failed(error.localizedDescription)
                    case .processingCancelled:
                        phase = .idle
                    default:
                        break
                    }
                }
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Surfaces an error from outside the capture/reconstruction pipeline itself — e.g. when
    /// saving the finished scan into the library fails.
    func fail(_ message: String) {
        phase = .failed(message)
    }

    func reset() {
        session = nil
        if let captureFolder {
            try? FileManager.default.removeItem(at: captureFolder)
        }
        captureFolder = nil
        phase = .idle
    }
}
