import Foundation
import SwiftData

/// One "이 페이지 채점" run (M3). Results are per problem found on the page.
@Model
final class PageGrading {
    @Attribute(.unique) var id: UUID
    var pageWork: PageWork?
    var createdAt: Date
    var finishedAt: Date?
    /// `PageGradingStatus` raw value.
    var statusRaw: String
    /// `PageGradingPipeline` raw value.
    var pipelineRaw: String
    /// Ink at grading time (Snapshots/…drawing).
    var snapshotDrawingRelativePath: String?
    /// Strokes created up to this instant were graded; later strokes belong to the next grading.
    var strokeCutoff: Date?
    var printedPage: String?
    var extractModel: String?
    var tutorModel: String?
    var errorMessage: String?

    @Relationship(deleteRule: .cascade, inverse: \PageProblemResult.grading)
    var results: [PageProblemResult]? = []

    init(pipeline: PageGradingPipeline, status: PageGradingStatus = .running) {
        self.id = UUID()
        self.createdAt = Date()
        self.statusRaw = status.rawValue
        self.pipelineRaw = pipeline.rawValue
    }

    var status: PageGradingStatus {
        get { PageGradingStatus(rawValue: statusRaw) ?? .failed }
        set { statusRaw = newValue.rawValue }
    }

    var pipeline: PageGradingPipeline {
        get { PageGradingPipeline(rawValue: pipelineRaw) ?? .keyed }
        set { pipelineRaw = newValue.rawValue }
    }

    var sortedResults: [PageProblemResult] {
        (results ?? []).sorted { lhs, rhs in
            let a = lhs.bbox.map { ProblemItem.makeSortKey(pageIndex: lhs.pageIndex, bbox: $0) } ?? Double.greatestFiniteMagnitude
            let b = rhs.bbox.map { ProblemItem.makeSortKey(pageIndex: rhs.pageIndex, bbox: $0) } ?? Double.greatestFiniteMagnitude
            if a != b { return a < b }
            return lhs.createdAt < rhs.createdAt
        }
    }
}

/// One problem of one page grading.
@Model
final class PageProblemResult {
    @Attribute(.unique) var id: UUID
    var grading: PageGrading?
    var bookID: UUID
    var pageIndex: Int
    /// As printed, e.g. "12(1)".
    var numberLabel: String
    /// `AnswerKey.normalizeNumber(numberLabel)`, e.g. "12-1".
    var normalizedNumber: String
    var problemKey: String
    var bboxJSON: String?
    var inkBBoxJSON: String?
    /// `ProblemKind` raw value.
    var kindRaw: String?
    var attempted: Bool = true
    /// `PageVerdict` raw value.
    var verdictRaw: String?
    /// `PageGradingTier` raw value.
    var tierRaw: String?
    var studentAnswer: String?
    var officialAnswer: String?
    /// "high" / "low" as returned by the extractor.
    var confidenceRaw: String?
    var errorLine: String?
    var diagnosis: String?
    var shortcutSolution: String?
    var conceptTagsJSON: String?
    var timeFeedback: String?
    var answerKeySuspect: Bool = false
    var attributionIssue: Bool = false
    var solveSeconds: Double = 0
    var stallSeconds: Double = 0
    var stallCount: Int = 0
    var firstStrokeAt: Date?
    var hintsUsed: Int = 0
    var isOvertime: Bool = false
    var markedUneasy: Bool = false
    /// `PageVerdict` raw value chosen by the student; wins over `verdictRaw` when set.
    var userOverrideRaw: String?
    var deepModel: String?
    var deepAt: Date?
    var createdAt: Date

    init(bookID: UUID, pageIndex: Int, numberLabel: String) {
        self.id = UUID()
        self.bookID = bookID
        self.pageIndex = pageIndex
        self.numberLabel = numberLabel
        self.normalizedNumber = AnswerKey.normalizeNumber(numberLabel)
        self.problemKey = PageWork.problemKey(bookID: bookID, pageIndex: pageIndex, number: numberLabel)
        self.createdAt = Date()
    }

    var verdict: PageVerdict? {
        get { verdictRaw.flatMap(PageVerdict.init(rawValue:)) }
        set { verdictRaw = newValue?.rawValue }
    }

    /// The verdict to display and schedule reviews with (student override first).
    var effectiveVerdict: PageVerdict? {
        userOverrideRaw.flatMap(PageVerdict.init(rawValue:)) ?? verdict
    }

    var tier: PageGradingTier? {
        get { tierRaw.flatMap(PageGradingTier.init(rawValue:)) }
        set { tierRaw = newValue?.rawValue }
    }

    var kind: ProblemKind? {
        get { kindRaw.flatMap(ProblemKind.init(rawValue:)) }
        set { kindRaw = newValue?.rawValue }
    }

    var bbox: NormalizedRect? {
        get { bboxJSON.flatMap(NormalizedRect.decode) }
        set { bboxJSON = newValue?.jsonString }
    }

    var inkBBox: NormalizedRect? {
        get { inkBBoxJSON.flatMap(NormalizedRect.decode) }
        set { inkBBoxJSON = newValue?.jsonString }
    }

    var conceptTags: [String] {
        get { JSONStringCoding.decodeStrings(conceptTagsJSON) }
        set { conceptTagsJSON = JSONStringCoding.encode(newValue) }
    }

    var displayTitle: String {
        "p.\(pageIndex + 1) · \(numberLabel)번"
    }
}
