import Foundation
import SwiftData

@Model
final class ReviewItem {
    @Attribute(.unique) var id: UUID
    var problem: ProblemItem?
    var reasonRaw: String
    /// Index into `ReviewItem.intervalsInDays`.
    var stage: Int = 0
    var dueAt: Date
    var createdAt: Date
    var lastReviewedAt: Date?
    var reviewCount: Int = 0
    var isGraduated: Bool = false

    // v1.0 page-based review (all optional for lightweight migration; no new relationships).
    var bookID: UUID?
    var pageIndex: Int?
    /// Problem number as printed ("12(1)").
    var numberLabel: String?
    /// `PageWork.problemKey(bookID:pageIndex:number:)`.
    var problemKey: String?
    /// `PageProblemResult.id` of the grading that queued or last updated this item.
    var lastResultID: UUID?
    var diagnosisSnippet: String?
    /// Separate ink layer for re-solving the page in review mode (original ink stays untouched).
    var reviewDrawingRelativePath: String?

    static let intervalsInDays: [Int] = [1, 3, 7]

    init(reason: ReviewReason, dueAt: Date) {
        self.id = UUID()
        self.reasonRaw = reason.rawValue
        self.dueAt = dueAt
        self.createdAt = Date()
    }

    var reason: ReviewReason {
        ReviewReason(rawValue: reasonRaw) ?? .wrong
    }
}

extension ReviewItem {
    var isPageBased: Bool { bookID != nil && pageIndex != nil }

    /// Copies the page location of a legacy cropped problem so the item can open its PDF page.
    /// Does nothing when the item is already page-based or the problem has no book.
    func fillPageFields(from problem: ProblemItem) {
        guard bookID == nil, let book = problem.book else { return }
        bookID = book.id
        pageIndex = problem.pageIndex
        numberLabel = problem.number
        problemKey = PageWork.problemKey(bookID: book.id, pageIndex: problem.pageIndex, number: problem.number)
    }
}
