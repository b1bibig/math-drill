import Foundation
import SwiftData

@Model
final class AttemptRecord {
    @Attribute(.unique) var id: UUID
    var problem: ProblemItem?
    var openedAt: Date
    var closedAt: Date?
    var firstStrokeAt: Date?
    var lastStrokeAt: Date?
    var readSeconds: Double = 0
    var solveSeconds: Double = 0
    var stallCount: Int = 0
    var stallSeconds: Double = 0
    var strokeCount: Int = 0
    var pausedSeconds: Double = 0
    var overtimeLimitSeconds: Double = 0
    var isOvertime: Bool = false
    var markedUneasy: Bool = false
    var hintsUsed: Int = 0
    var drawingSnapshotRelativePath: String?

    // Grading (M2)
    var verdictRaw: String?
    var errorLine: String?
    var diagnosis: String?
    var shortcutSolution: String?
    var conceptTagsJSON: String?
    var timeFeedback: String?
    var gradedAt: Date?
    var gradingModel: String?
    /// `GradingTier` raw value (fast / tutor / deep); nil for attempts graded before v0.3.0 (tutor).
    var gradingTierRaw: String?

    init(openedAt: Date, overtimeLimitSeconds: Double) {
        self.id = UUID()
        self.openedAt = openedAt
        self.overtimeLimitSeconds = overtimeLimitSeconds
    }

    var verdict: Verdict? {
        get { verdictRaw.flatMap(Verdict.init(rawValue:)) }
        set { verdictRaw = newValue?.rawValue }
    }

    var gradingTier: GradingTier? {
        get { gradingTierRaw.flatMap(GradingTier.init(rawValue:)) }
        set { gradingTierRaw = newValue?.rawValue }
    }

    var conceptTags: [String] {
        get { JSONStringCoding.decodeStrings(conceptTagsJSON) }
        set { conceptTagsJSON = JSONStringCoding.encode(newValue) }
    }

    var totalWorkSeconds: Double {
        readSeconds + solveSeconds
    }
}
