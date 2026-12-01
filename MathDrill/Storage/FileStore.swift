import Foundation

/// All user files live under Documents/MathDrillData; SwiftData stores only paths relative to it,
/// because the app container path changes across reinstalls/updates.
enum FileStore {
    enum Folder: String {
        case pdfs = "PDFs"
        case problems = "Problems"
        case drawings = "Drawings"
        case snapshots = "Snapshots"
        case backups = "Backups"
        /// v1.1 variant-test ink (`Variants/<attemptID>.drawing`).
        case variants = "Variants"
        /// v1.1 coach chat (`CurriculumChat/<planID>/history.json` + attached photos).
        case curriculumChat = "CurriculumChat"
    }

    static var rootURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("MathDrillData", isDirectory: true)
    }

    static var cacheRootURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("MathDrill", isDirectory: true)
    }

    static func url(for relativePath: String) -> URL {
        rootURL.appendingPathComponent(relativePath, isDirectory: false)
    }

    static func newRelativePath(in folder: Folder, fileExtension: String) -> String {
        "\(folder.rawValue)/\(UUID().uuidString).\(fileExtension)"
    }

    static func ensureDirectories() {
        let manager = FileManager.default
        for folder in [Folder.pdfs, .problems, .drawings, .snapshots, .variants] {
            let url = rootURL.appendingPathComponent(folder.rawValue, isDirectory: true)
            try? manager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try? manager.createDirectory(at: cacheRootURL, withIntermediateDirectories: true)
    }

    static func write(_ data: Data, to relativePath: String) throws {
        let url = url(for: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func read(_ relativePath: String) -> Data? {
        try? Data(contentsOf: url(for: relativePath))
    }

    static func exists(_ relativePath: String) -> Bool {
        FileManager.default.fileExists(atPath: url(for: relativePath).path)
    }

    static func delete(_ relativePath: String?) {
        guard let relativePath, !relativePath.isEmpty else { return }
        try? FileManager.default.removeItem(at: url(for: relativePath))
    }

    static func cacheURL(subfolder: String, fileName: String) -> URL {
        let folder = cacheRootURL.appendingPathComponent(subfolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(fileName, isDirectory: false)
    }
}
