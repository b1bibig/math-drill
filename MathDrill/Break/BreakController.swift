import Foundation
import Observation
import SwiftData

/// Counts finished problems (or pages) and starts a timed break every N.
/// The end time lives in UserDefaults so the countdown keeps going across backgrounding and relaunch.
@Observable
final class BreakController {
    static let shared = BreakController()

    private(set) var endsAt: Date?
    private(set) var reportAttemptIDs: [UUID] = []
    /// `PageWork.id`s finished in the cycle that ended with the current break (v1.0 workbook).
    private(set) var reportPageIDs: [UUID] = []

    @ObservationIgnored private var completedProblems = 0
    @ObservationIgnored private var completedPages = 0
    @ObservationIgnored private var recentAttemptIDs: [UUID] = []
    /// A page counts once per cycle, however often the student flips back to it.
    @ObservationIgnored private var cyclePageKeys: Set<String> = []
    @ObservationIgnored private var cyclePageIDs: [UUID] = []

    private static let recentLimit = 50

    var isOnBreak: Bool { endsAt != nil }

    init() {
        let defaults = UserDefaults.standard
        let stored = defaults.double(forKey: PrefKey.breakEndsAt)
        guard stored > 0 else { return }
        let date = Date(timeIntervalSince1970: stored)
        if date > Date() {
            endsAt = date
            reportAttemptIDs = (defaults.stringArray(forKey: PrefKey.breakReportAttemptIDs) ?? [])
                .compactMap(UUID.init(uuidString:))
            reportPageIDs = (defaults.stringArray(forKey: PrefKey.breakReportPageIDs) ?? [])
                .compactMap(UUID.init(uuidString:))
        } else {
            clearStoredBreak()
        }
    }

    func remainingSeconds(now: Date = Date()) -> Double {
        guard let endsAt else { return 0 }
        return max(0, endsAt.timeIntervalSince(now))
    }

    /// Call once per finished (non-browsing) attempt. `nextPageKey` is nil when leaving the solve screen.
    func recordCompletion(attemptID: UUID, pageKey: String, nextPageKey: String?) {
        guard AppPreferences.breakEnabled, !isOnBreak else { return }
        recentAttemptIDs.append(attemptID)
        if recentAttemptIDs.count > BreakController.recentLimit {
            recentAttemptIDs.removeFirst(recentAttemptIDs.count - BreakController.recentLimit)
        }

        let interval = AppPreferences.breakInterval
        switch AppPreferences.breakUnit {
        case .problems:
            completedProblems += 1
            if completedProblems >= interval { startBreak() }
        case .pages:
            if nextPageKey != pageKey { completedPages += 1 }
            if completedPages >= interval { startBreak() }
        }
    }

    /// Call when the student leaves a workbook page that met the completion rule.
    /// Always counts pages (the v0.x `breakUnit` setting does not apply to the workbook).
    /// Returns true when this page started a break.
    @discardableResult
    func recordPageCompletion(pageKey: String, pageWorkID: UUID) -> Bool {
        guard AppPreferences.breakEnabled, !isOnBreak else { return false }
        guard cyclePageKeys.insert(pageKey).inserted else { return false }
        cyclePageIDs.append(pageWorkID)
        guard cyclePageKeys.count >= AppPreferences.breakInterval else { return false }
        startBreak()
        return true
    }

    func startBreak(now: Date = Date()) {
        let end = now.addingTimeInterval(Double(AppPreferences.breakMinutes) * 60)
        let ids = Array(recentAttemptIDs.suffix(AppPreferences.breakReportCount))
        let pageIDs = Array(cyclePageIDs.suffix(AppPreferences.breakReportCount))
        endsAt = end
        reportAttemptIDs = ids
        reportPageIDs = pageIDs
        completedProblems = 0
        completedPages = 0
        recentAttemptIDs = []
        cyclePageKeys = []
        cyclePageIDs = []

        let defaults = UserDefaults.standard
        defaults.set(end.timeIntervalSince1970, forKey: PrefKey.breakEndsAt)
        defaults.set(ids.map { $0.uuidString }, forKey: PrefKey.breakReportAttemptIDs)
        defaults.set(pageIDs.map { $0.uuidString }, forKey: PrefKey.breakReportPageIDs)
    }

    func endBreak() {
        endsAt = nil
        reportAttemptIDs = []
        reportPageIDs = []
        clearStoredBreak()
    }

    private func clearStoredBreak() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: PrefKey.breakEndsAt)
        defaults.removeObject(forKey: PrefKey.breakReportAttemptIDs)
        defaults.removeObject(forKey: PrefKey.breakReportPageIDs)
    }
}

/// "방금 N장" report for workbook pages: verdict counts of each page's latest grading, total writing time,
/// and the slowest problem (or page, before any grading exists).
struct PageBreakReport {
    let pageCount: Int
    let correctCount: Int
    let partialCount: Int
    let wrongCount: Int
    let writingSeconds: Double
    let longestTitle: String?
    let longestSeconds: Double

    var gradedCount: Int { correctCount + partialCount + wrongCount }

    var verdictText: String {
        guard gradedCount > 0 else { return "채점 전" }
        return "O \(correctCount) · △ \(partialCount) · X \(wrongCount)"
    }

    static func make(pageIDs: [UUID], context: ModelContext) -> PageBreakReport? {
        guard !pageIDs.isEmpty else { return nil }
        let ids = pageIDs
        let descriptor = FetchDescriptor<PageWork>(
            predicate: #Predicate<PageWork> { work in ids.contains(work.id) }
        )
        guard let pages = try? context.fetch(descriptor), !pages.isEmpty else { return nil }

        var correct = 0, partial = 0, wrong = 0
        var longestProblem: PageProblemResult?
        for page in pages {
            for result in page.latestGrading?.results ?? [] {
                switch result.effectiveVerdict ?? .pending {
                case .correct: correct += 1
                case .partial, .unfinished: partial += 1
                case .wrong: wrong += 1
                default: break
                }
                if result.solveSeconds > (longestProblem?.solveSeconds ?? 0) {
                    longestProblem = result
                }
            }
        }

        let longestTitle: String?
        let longestSeconds: Double
        if let longestProblem {
            longestTitle = longestProblem.displayTitle
            longestSeconds = longestProblem.solveSeconds
        } else if let longestPage = pages.max(by: { $0.writingSeconds < $1.writingSeconds }), longestPage.writingSeconds > 0 {
            longestTitle = "p.\(longestPage.pageIndex + 1)"
            longestSeconds = longestPage.writingSeconds
        } else {
            longestTitle = nil
            longestSeconds = 0
        }

        return PageBreakReport(pageCount: pages.count,
                               correctCount: correct,
                               partialCount: partial,
                               wrongCount: wrong,
                               writingSeconds: pages.reduce(0) { $0 + $1.writingSeconds },
                               longestTitle: longestTitle,
                               longestSeconds: longestSeconds)
    }
}

/// Mini report of the attempts just before a break.
struct BreakReport {
    let attemptCount: Int
    let gradedCount: Int
    let correctCount: Int
    let averageSeconds: Double
    let longestTitle: String?
    let longestSeconds: Double

    var accuracyText: String {
        guard gradedCount > 0 else { return "채점 전" }
        let percent = Int((Double(correctCount) / Double(gradedCount) * 100).rounded())
        return "\(percent)% (\(correctCount)/\(gradedCount))"
    }

    static func make(attemptIDs: [UUID], context: ModelContext) -> BreakReport? {
        guard !attemptIDs.isEmpty else { return nil }
        let ids = attemptIDs
        let descriptor = FetchDescriptor<AttemptRecord>(
            predicate: #Predicate<AttemptRecord> { attempt in ids.contains(attempt.id) }
        )
        guard let attempts = try? context.fetch(descriptor), !attempts.isEmpty else { return nil }

        let graded = attempts.filter { $0.verdict != nil }
        let correct = graded.filter { $0.verdict == .correct }
        let total = attempts.reduce(0) { $0 + $1.totalWorkSeconds }
        let longest = attempts.max { $0.totalWorkSeconds < $1.totalWorkSeconds }
        return BreakReport(attemptCount: attempts.count,
                           gradedCount: graded.count,
                           correctCount: correct.count,
                           averageSeconds: total / Double(attempts.count),
                           longestTitle: longest?.problem?.displayTitle,
                           longestSeconds: longest?.totalWorkSeconds ?? 0)
    }
}
