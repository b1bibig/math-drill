import Foundation
import SwiftData

@Model
final class StudyBook {
    @Attribute(.unique) var id: UUID
    var title: String
    var sourceKindRaw: String
    var pdfRelativePath: String
    var pageCount: Int
    var createdAt: Date
    var lastOpenedAt: Date?
    var lastPageIndex: Int = 0
    var whitenByDefault: Bool = false
    /// Quick answer key (v0.3.0): `{"v":1,"pageOffset":N?,"entries":[...]}`. See `AnswerKey`.
    var answerKeyJSON: String?

    @Relationship(deleteRule: .cascade, inverse: \ProblemItem.book)
    var problems: [ProblemItem] = []

    init(title: String, sourceKind: BookSourceKind, pdfRelativePath: String, pageCount: Int) {
        self.id = UUID()
        self.title = title
        self.sourceKindRaw = sourceKind.rawValue
        self.pdfRelativePath = pdfRelativePath
        self.pageCount = pageCount
        self.createdAt = Date()
        self.whitenByDefault = sourceKind == .scannedPDF
    }

    var sourceKind: BookSourceKind {
        BookSourceKind(rawValue: sourceKindRaw) ?? .importedPDF
    }

    var sortedProblems: [ProblemItem] {
        problems.sorted { $0.sortKey < $1.sortKey }
    }

    func problems(onPage pageIndex: Int) -> [ProblemItem] {
        problems.filter { $0.pageIndex == pageIndex }.sorted { $0.sortKey < $1.sortKey }
    }
}
