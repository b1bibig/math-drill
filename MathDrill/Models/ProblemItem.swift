import Foundation
import SwiftData

@Model
final class ProblemItem {
    @Attribute(.unique) var id: UUID
    var book: StudyBook?
    var pageIndex: Int
    var number: String
    var sortKey: Double
    var bboxJSON: String
    var imageRelativePath: String
    var latexMarkdown: String?
    var sourceRaw: String
    var isMultiStep: Bool = false
    var hasDiagram: Bool = false
    var isReviewed: Bool = true
    var isUneasy: Bool = false
    var drawingRelativePath: String?
    var createdAt: Date
    var lastOpenedAt: Date?
    /// Bound from the book's quick answer key by `AnswerKeyBinder.rebindAll(book:)`; nil when unbound.
    var officialAnswer: String?

    @Relationship(deleteRule: .cascade, inverse: \AttemptRecord.problem)
    var attempts: [AttemptRecord] = []

    @Relationship(deleteRule: .cascade, inverse: \HintCache.problem)
    var hints: [HintCache] = []

    @Relationship(deleteRule: .cascade, inverse: \ReviewItem.problem)
    var reviewItems: [ReviewItem] = []

    init(
        pageIndex: Int,
        number: String,
        bbox: NormalizedRect,
        imageRelativePath: String,
        source: ProblemSource,
        latexMarkdown: String? = nil,
        isMultiStep: Bool = false,
        hasDiagram: Bool = false,
        isReviewed: Bool = true
    ) {
        self.id = UUID()
        self.pageIndex = pageIndex
        self.number = number
        self.sortKey = ProblemItem.makeSortKey(pageIndex: pageIndex, bbox: bbox)
        self.bboxJSON = bbox.jsonString
        self.imageRelativePath = imageRelativePath
        self.latexMarkdown = latexMarkdown
        self.sourceRaw = source.rawValue
        self.isMultiStep = isMultiStep
        self.hasDiagram = hasDiagram
        self.isReviewed = isReviewed
        self.createdAt = Date()
    }

    var source: ProblemSource {
        ProblemSource(rawValue: sourceRaw) ?? .manualCrop
    }

    var bbox: NormalizedRect {
        get { NormalizedRect.decode(bboxJSON) ?? NormalizedRect(x0: 0, y0: 0, x1: 1000, y1: 1000) }
        set {
            bboxJSON = newValue.jsonString
            sortKey = ProblemItem.makeSortKey(pageIndex: pageIndex, bbox: newValue)
        }
    }

    var displayTitle: String {
        "p.\(pageIndex + 1) · \(number)번"
    }

    /// Column-aware reading order: left column before right column, then top to bottom.
    static func makeSortKey(pageIndex: Int, bbox: NormalizedRect) -> Double {
        let column: Double = bbox.x0 >= 450 ? 1 : 0
        return Double(pageIndex) * 10_000 + column * 2_000 + bbox.y0
    }
}
