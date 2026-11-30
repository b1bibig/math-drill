import Foundation
import SwiftData
import Observation

@Observable
final class StoreBootstrap {
    private(set) var container: ModelContainer?
    private(set) var errorMessage: String?
    private(set) var backupMessage: String?

    static let modelTypes: [any PersistentModel.Type] = [
        StudyBook.self,
        ProblemItem.self,
        AttemptRecord.self,
        HintCache.self,
        ReviewItem.self,
        TokenUsageLog.self
    ]

    private static var storeURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("MathDrill.store", isDirectory: false)
    }

    init() {
        load()
    }

    func load() {
        FileStore.ensureDirectories()
        let support = Self.storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        do {
            let schema = Schema(Self.modelTypes)
            let configuration = ModelConfiguration(schema: schema, url: Self.storeURL)
            container = try ModelContainer(for: schema, configurations: [configuration])
            errorMessage = nil
        } catch {
            container = nil
            errorMessage = String(describing: error)
        }
    }

    /// Moves the store files aside (never deletes them) and starts with an empty store.
    func backupAndReset() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let folderName = "store-" + formatter.string(from: Date())
        let backupFolder = FileStore.rootURL
            .appendingPathComponent(FileStore.Folder.backups.rawValue, isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: backupFolder, withIntermediateDirectories: true)
            let base = Self.storeURL
            let candidates = [base.path, base.path + "-wal", base.path + "-shm"]
            for path in candidates where manager.fileExists(atPath: path) {
                let source = URL(fileURLWithPath: path)
                let destination = backupFolder.appendingPathComponent(source.lastPathComponent)
                try manager.moveItem(at: source, to: destination)
            }
            backupMessage = "기존 데이터베이스를 파일 앱의 MathDrillData/Backups/\(folderName)에 보관했습니다."
        } catch {
            backupMessage = "백업 실패: \(error.localizedDescription)"
            return
        }
        load()
    }
}
