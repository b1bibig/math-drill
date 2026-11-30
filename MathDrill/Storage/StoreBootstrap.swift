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
        TokenUsageLog.self,
        // v1.0 page workflow (new entities only; existing models gained optional fields → lightweight migration)
        PageWork.self,
        PageGrading.self,
        PageProblemResult.self,
        PageHint.self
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
        Self.backupBeforeV1IfNeeded()
        do {
            let schema = Schema(Self.modelTypes)
            let configuration = ModelConfiguration(schema: schema, url: Self.storeURL)
            let opened = try ModelContainer(for: schema, configurations: [configuration])
            LegacyReviewMigration.run(in: opened)
            container = opened
            errorMessage = nil
        } catch {
            container = nil
            errorMessage = String(describing: error)
        }
    }

    /// Copies (never moves) the v0.x store once, before the v1.0 schema opens it for the first time.
    /// A fresh install has nothing to copy and is simply marked done. On failure the flag stays unset so
    /// the next launch tries again; opening the store is never blocked by this.
    static func backupBeforeV1IfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: PrefKey.storeBackedUpPreV1) else { return }
        let manager = FileManager.default
        let base = storeURL
        guard manager.fileExists(atPath: base.path) else {
            defaults.set(true, forKey: PrefKey.storeBackedUpPreV1)
            return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let folder = FileStore.rootURL
            .appendingPathComponent(FileStore.Folder.backups.rawValue, isDirectory: true)
            .appendingPathComponent("pre-v1-" + formatter.string(from: Date()), isDirectory: true)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            for path in [base.path, base.path + "-wal", base.path + "-shm"] where manager.fileExists(atPath: path) {
                let source = URL(fileURLWithPath: path)
                try manager.copyItem(at: source, to: folder.appendingPathComponent(source.lastPathComponent))
            }
            defaults.set(true, forKey: PrefKey.storeBackedUpPreV1)
        } catch {
            // Retry next launch.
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

/// Gives v0.x review items (tied to a cropped `ProblemItem`) their book / page / number so the v1.0 review tab
/// can open the PDF page. Idempotent and cheap: only items without `bookID` are fetched.
enum LegacyReviewMigration {
    static func run(in container: ModelContainer) {
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<ReviewItem>(predicate: #Predicate<ReviewItem> { item in item.bookID == nil })
        guard let items = try? context.fetch(descriptor), !items.isEmpty else { return }
        var changed = false
        for item in items {
            guard let problem = item.problem else { continue }
            item.fillPageFields(from: problem)
            if item.bookID != nil { changed = true }
        }
        if changed {
            try? context.save()
        }
    }
}
