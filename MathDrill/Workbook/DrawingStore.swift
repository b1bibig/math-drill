import Foundation
import PencilKit

/// Writes page ink on a serial background queue. Encoding (`dataRepresentation()`) also happens there,
/// so the 120Hz canvas never waits for disk. A newer save for the same path makes older queued ones no-ops,
/// and `load` returns a drawing that is queued but not yet on disk, so flipping back to a page is never stale.
final class DrawingStore {
    static let shared = DrawingStore()

    private let queue = DispatchQueue(label: "dev.mathdrill.drawing-store", qos: .utility)
    private let lock = NSLock()
    private var counter = 0
    private var latestVersion: [String: Int] = [:]
    private var unwritten: [String: PKDrawing] = [:]

    func load(relativePath: String) -> PKDrawing {
        if let queued = lock.withLock({ unwritten[relativePath] }) {
            return queued
        }
        guard let data = FileStore.read(relativePath), let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }

    func save(_ drawing: PKDrawing, relativePath: String) {
        let version: Int = lock.withLock {
            counter += 1
            latestVersion[relativePath] = counter
            unwritten[relativePath] = drawing
            return counter
        }
        queue.async { [self] in
            guard lock.withLock({ latestVersion[relativePath] == version }) else { return }
            let data = drawing.dataRepresentation()
            do {
                try FileStore.write(data, to: relativePath)
                lock.withLock {
                    if latestVersion[relativePath] == version {
                        unwritten[relativePath] = nil
                    }
                }
            } catch {
                // Keep it in `unwritten`: this session still sees the ink and the next save retries.
            }
        }
    }

    /// Blocks until every queued write has finished (used when the app goes to the background).
    func waitUntilWritten() {
        queue.sync {}
    }
}
