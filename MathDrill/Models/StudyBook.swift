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

    // v1.1 curriculum metadata. All optional (no defaults needed) → lightweight migration.
    /// `BookRole` raw value; nil = not set yet (curriculum treats it as `.drill`).
    var roleRaw: String?
    /// `BookTOC` JSON (`{"v":1,"pageOffset":N?,"units":[...]}`).
    var tocJSON: String?
    /// Per-book target seconds per problem; nil = the global overtime setting.
    var targetSecondsPerProblem: Double?
    /// `ExamProfile` JSON (past-exam books only, filled by the exam analysis in M2).
    var examProfileJSON: String?

    @Relationship(deleteRule: .cascade, inverse: \ProblemItem.book)
    var problems: [ProblemItem] = []

    /// v1.0 page work (ink, timing, gradings, hints). Optional so the v0.3 store migrates lightly.
    @Relationship(deleteRule: .cascade, inverse: \PageWork.book)
    var pages: [PageWork]? = []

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

    /// nil = not set by the student.
    var role: BookRole? {
        get { roleRaw.flatMap(BookRole.init(rawValue:)) }
        set { roleRaw = newValue?.rawValue }
    }

    /// The role curriculum logic uses (unset books count as drill books).
    var effectiveRole: BookRole { role ?? .drill }

    var toc: BookTOC? {
        get { BookTOC.decode(tocJSON) }
        set { tocJSON = newValue?.jsonString }
    }

    var examProfile: ExamProfile? {
        get { ExamProfile.decode(examProfileJSON) }
        set { examProfileJSON = newValue?.jsonString }
    }

    var sortedProblems: [ProblemItem] {
        problems.sorted { $0.sortKey < $1.sortKey }
    }

    /// Page indexes that already have ink.
    var pageIndexesWithInk: Set<Int> {
        Set((pages ?? []).filter { $0.strokeCount > 0 }.map { $0.pageIndex })
    }

    func problems(onPage pageIndex: Int) -> [ProblemItem] {
        problems.filter { $0.pageIndex == pageIndex }.sorted { $0.sortKey < $1.sortKey }
    }
}
