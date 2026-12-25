import Combine
import Foundation
import SozvonCore

@MainActor
final class EngineInstaller: ObservableObject {
    static let shared = EngineInstaller()

    @Published private(set) var isRunning = false
    private var process: RunningProcess?

    func run(_ model: WhisperModel, root: URL, onLine: ProcessRunner.LineHandler? = nil,
             done: @escaping @MainActor (Bool) -> Void) {
        guard !isRunning else { return }
        isRunning = true
        process = Engine.setupLibraryModel(model, root: root, onLine: onLine) { [weak self] ok in
            self?.isRunning = false
            self?.process = nil
            done(ok)
        }
    }

    func cancel() {
        process?.terminate()
    }
}
