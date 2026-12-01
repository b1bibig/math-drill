import Foundation

// Recon jobs are plain Codable files under Caches/MathDrill/Recon/<jobID>/ (never SwiftData): every finished
// page is written to disk immediately, so a backgrounded or crashed run never pays for the same call twice.

enum ReconLayout: String, Codable, CaseIterable {
    case single
    case spread

    var label: String {
        switch self {
        case .single: return "단면"
        case .spread: return "양면"
        }
    }
}

enum ReconSide: String, Codable {
    case full
    case left
    case right

    var label: String {
        switch self {
        case .full: return "전체"
        case .left: return "왼쪽"
        case .right: return "오른쪽"
        }
    }
}

enum ReconPageStatus: String, Codable {
    case pending
    case running
    case done
    case failed
}

struct ReconSource: Codable, Identifiable, Equatable {
    var id: UUID
    /// JPEG inside the job folder, already upright and at most `ReconImaging.storedLongSide` px.
    var fileName: String
    var pixelWidth: Double
    var pixelHeight: Double
    var layout: ReconLayout = .single
    var splitFraction: Double = 0.5

    var pixelSize: CGSize { CGSize(width: pixelWidth, height: pixelHeight) }
}

struct ReconPage: Codable, Identifiable, Equatable {
    var id: UUID
    var sourceID: UUID
    var side: ReconSide
    var status: ReconPageStatus = .pending
    /// Fragment as stored (model output or the student's edit); always passed through `ReconHTML.renderable`.
    var html: String = ""
    var model: String?
    var errorMessage: String?
    var truncated: Bool = false
    var unbalancedMath: Bool = false
    var callCount: Int = 0
    var updatedAt: Date?

    var unknownMarks: Int { ReconHTML.unknownMarkCount(html) }
    var figureSlots: Int { ReconHTML.figureSlotCount(html) }
}

enum ReconTarget: Codable, Equatable {
    case newBook
    case append(bookID: UUID)

    var appendBookID: UUID? {
        if case .append(let id) = self { return id }
        return nil
    }
}

struct ReconJob: Codable, Identifiable, Equatable {
    var id: UUID
    var createdAt: Date
    var target: ReconTarget
    var sources: [ReconSource] = []
    var pages: [ReconPage] = []
    /// Optional note appended to every page's scope (e.g. "문제 번호 옆 난이도 표식은 무시").
    var scopeNote: String = ""
    var started: Bool = false

    init(id: UUID = UUID(), createdAt: Date = Date(), target: ReconTarget) {
        self.id = id
        self.createdAt = createdAt
        self.target = target
    }

    /// One page per single photo, two per spread (left then right), in photo order. Pages that already exist
    /// for the same photo and side keep their result.
    mutating func rebuildPages() {
        var rebuilt: [ReconPage] = []
        for source in sources {
            for side in ReconSplit.sides(for: source.layout) {
                if let existing = pages.first(where: { $0.sourceID == source.id && $0.side == side }) {
                    rebuilt.append(existing)
                } else {
                    rebuilt.append(ReconPage(id: UUID(), sourceID: source.id, side: side))
                }
            }
        }
        pages = rebuilt
    }

    func source(for page: ReconPage) -> ReconSource? {
        sources.first { $0.id == page.sourceID }
    }

    func pageIndex(_ id: UUID) -> Int? {
        pages.firstIndex { $0.id == id }
    }

    /// "사진 3 · 왼쪽" style label for lists.
    func label(for page: ReconPage) -> String {
        let photoNumber = (sources.firstIndex { $0.id == page.sourceID } ?? 0) + 1
        return page.side == .full ? "사진 \(photoNumber)" : "사진 \(photoNumber) · \(page.side.label)"
    }

    /// A run that was interrupted (app killed mid-call) restarts those pages.
    mutating func resetInterruptedPages() {
        for index in pages.indices where pages[index].status == .running {
            pages[index].status = .pending
        }
    }
}

enum ReconJobStore {
    static let jobFileName = "job.json"

    static var defaultRoot: URL {
        FileStore.cacheRootURL.appendingPathComponent("Recon", isDirectory: true)
    }

    static func folder(for jobID: UUID, root: URL = defaultRoot) -> URL {
        root.appendingPathComponent(jobID.uuidString, isDirectory: true)
    }

    static func fileURL(jobID: UUID, fileName: String, root: URL = defaultRoot) -> URL {
        folder(for: jobID, root: root).appendingPathComponent(fileName, isDirectory: false)
    }

    static func save(_ job: ReconJob, root: URL = defaultRoot) throws {
        let folder = folder(for: job.id, root: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        let data = try encoder.encode(job)
        try data.write(to: folder.appendingPathComponent(jobFileName), options: .atomic)
    }

    static func load(jobID: UUID, root: URL = defaultRoot) -> ReconJob? {
        let url = fileURL(jobID: jobID, fileName: jobFileName, root: root)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        return try? decoder.decode(ReconJob.self, from: data)
    }

    /// Saved jobs, newest first. Folders without a readable job file are skipped.
    static func list(root: URL = defaultRoot) -> [ReconJob] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
            .compactMap { load(jobID: $0, root: root) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    static func delete(jobID: UUID, root: URL = defaultRoot) {
        try? FileManager.default.removeItem(at: folder(for: jobID, root: root))
    }
}
