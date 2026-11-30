import Foundation

// v1.0 page-based workflow. Persisted as raw String columns; never persist the enum type itself.

/// Verdict of one problem on a graded page. Separate from `Verdict` so legacy exhaustive switches stay valid.
enum PageVerdict: String, CaseIterable {
    case correct
    case partial
    case wrong
    case unfinished
    case unattempted
    case pending

    /// O / △ / X / – used for badges and summaries.
    var mark: String {
        switch self {
        case .correct: return "O"
        case .partial, .unfinished: return "△"
        case .wrong: return "X"
        case .unattempted: return "–"
        case .pending: return "…"
        }
    }
}

/// Which path produced a page problem result.
enum PageGradingTier: String, CaseIterable {
    /// Blind extraction matched the answer key locally; the work itself was not reviewed.
    case fast
    /// Tutor model graded it with the official answer.
    case tutor
    /// Tutor model graded it without an answer key (reference only).
    case tutorNoKey
    case deep
    /// The student overrode the verdict.
    case user
}

enum PageGradingStatus: String, CaseIterable {
    case running
    case done
    case partial
    case failed
}

enum PageGradingPipeline: String, CaseIterable {
    /// Haiku blind extraction → local answer-key match → tutor for flagged problems.
    case keyed
    /// Tutor grades the whole page (no answer key, or extraction failed).
    case tutorOnly
    /// Review mode: only the queued problem numbers.
    case review
}

enum ProblemKind: String, CaseIterable {
    case choice
    case short
    case essay
}
