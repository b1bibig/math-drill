import Foundation
import SwiftData

/// One PDF page of one book: its ink file, stroke-based timing totals and gradings.
/// Exactly one per (book, page), enforced by the unique `pageKey` (iOS 17 has no compound `#Unique`).
@Model
final class PageWork {
    @Attribute(.unique) var id: UUID
    /// `"<bookID>#<pageIndex>"`, see `PageWork.key(bookID:pageIndex:)`.
    @Attribute(.unique) var pageKey: String
    var book: StudyBook?
    /// Denormalized so `#Predicate` never has to traverse the optional relationship.
    var bookID: UUID
    var pageIndex: Int
    /// Drawing coordinate system version. 1 = canonical page width 1000pt (`WorkbookGeometry`).
    var coordVersion: Int = 1
    var drawingRelativePath: String?
    var createdAt: Date
    var updatedAt: Date
    var lastOpenedAt: Date?

    // Stroke-based timing (a cache: recomputable from the drawing's stroke timestamps + pauses).
    var strokeCount: Int = 0
    var firstStrokeAt: Date?
    var lastStrokeAt: Date?
    var writingSeconds: Double = 0
    var stallCount: Int = 0
    var stallSeconds: Double = 0
    /// `[[start, end], ...]` in seconds since 1970 (background / break), newest 50 kept.
    var pausesJSON: String?
    /// First time this page counted as "done" for break pacing.
    var completedAt: Date?

    var lastGradedAt: Date?
    var latestGradingID: UUID?

    @Relationship(deleteRule: .cascade, inverse: \PageGrading.pageWork)
    var gradings: [PageGrading]? = []

    @Relationship(deleteRule: .cascade, inverse: \PageHint.pageWork)
    var hints: [PageHint]? = []

    init(bookID: UUID, pageIndex: Int) {
        let now = Date()
        self.id = UUID()
        self.pageKey = PageWork.key(bookID: bookID, pageIndex: pageIndex)
        self.bookID = bookID
        self.pageIndex = pageIndex
        self.createdAt = now
        self.updatedAt = now
    }

    static func key(bookID: UUID, pageIndex: Int) -> String {
        "\(bookID.uuidString)#\(pageIndex)"
    }

    /// `"<bookID>#<pageIndex>#<normalized number>"`; shared by results, hints and review items.
    static func problemKey(bookID: UUID, pageIndex: Int, number: String) -> String {
        "\(bookID.uuidString)#\(pageIndex)#\(AnswerKey.normalizeNumber(number))"
    }

    /// Deterministic ink path, so a drawing written just before a crash is still found.
    static func drawingPath(bookID: UUID, pageIndex: Int) -> String {
        "\(FileStore.Folder.drawings.rawValue)/\(bookID.uuidString)/p\(pageIndex).drawing"
    }

    static func drawingFolder(bookID: UUID) -> String {
        "\(FileStore.Folder.drawings.rawValue)/\(bookID.uuidString)"
    }

    static let maxStoredPauses = 50

    var pauses: [DateInterval] {
        get {
            guard let json = pausesJSON, let data = json.data(using: .utf8),
                  let pairs = try? JSONDecoder().decode([[Double]].self, from: data) else { return [] }
            return pairs.compactMap { pair in
                guard pair.count == 2, pair[1] >= pair[0] else { return nil }
                return DateInterval(start: Date(timeIntervalSince1970: pair[0]),
                                    end: Date(timeIntervalSince1970: pair[1]))
            }
        }
        set {
            let kept = newValue.sorted { $0.start < $1.start }.suffix(PageWork.maxStoredPauses)
            let pairs = kept.map { [$0.start.timeIntervalSince1970, $0.end.timeIntervalSince1970] }
            guard let data = try? JSONEncoder().encode(pairs) else { return }
            pausesJSON = String(decoding: data, as: UTF8.self)
        }
    }

    var sortedGradings: [PageGrading] {
        (gradings ?? []).sorted { $0.createdAt < $1.createdAt }
    }

    var latestGrading: PageGrading? {
        if let latestGradingID, let match = (gradings ?? []).first(where: { $0.id == latestGradingID }) {
            return match
        }
        return sortedGradings.last
    }
}

enum PageWorkStore {
    static func fetch(bookID: UUID, pageIndex: Int, context: ModelContext) -> PageWork? {
        let key = PageWork.key(bookID: bookID, pageIndex: pageIndex)
        var descriptor = FetchDescriptor<PageWork>(predicate: #Predicate<PageWork> { work in work.pageKey == key })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    static func fetchOrCreate(book: StudyBook, pageIndex: Int, context: ModelContext) -> PageWork {
        if let existing = fetch(bookID: book.id, pageIndex: pageIndex, context: context) {
            return existing
        }
        let work = PageWork(bookID: book.id, pageIndex: pageIndex)
        context.insert(work)
        work.book = book
        return work
    }
}
