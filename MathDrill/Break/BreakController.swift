import Foundation
import Observation
import SwiftData

/// Counts finished workbook pages and starts a timed break every N pages.
/// The end time lives in UserDefaults so the countdown keeps going across backgrounding and relaunch.
@Observable
final class BreakController {
    static let shared = BreakController()

    private(set) var endsAt: Date?
    /// `PageWork.id`s finished in the cycle that ended with the current break.
    private(set) var reportPageIDs: [UUID] = []

    /// A page counts once per cycle, however often the student flips back to it.
    @ObservationIgnored private var cyclePageKeys: Set<String> = []
    @ObservationIgnored private var cyclePageIDs: [UUID] = []

    var isOnBreak: Bool { endsAt != nil }

    init() {
        let defaults = UserDefaults.standard
        // v0.x per-problem report IDs are no longer shown.
        defaults.removeObject(forKey: PrefKey.breakReportAttemptIDs)
        let stored = defaults.double(forKey: PrefKey.breakEndsAt)
        guard stored > 0 else { return }
        let date = Date(timeIntervalSince1970: stored)
        if date > Date() {
            endsAt = date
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

    /// Call when the student leaves a workbook page that met the completion rule.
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
        let pageIDs = Array(cyclePageIDs.suffix(AppPreferences.breakReportCount))
        endsAt = end
        reportPageIDs = pageIDs
        cyclePageKeys = []
        cyclePageIDs = []

        let defaults = UserDefaults.standard
        defaults.set(end.timeIntervalSince1970, forKey: PrefKey.breakEndsAt)
        defaults.set(pageIDs.map { $0.uuidString }, forKey: PrefKey.breakReportPageIDs)
    }

    func endBreak() {
        endsAt = nil
        reportPageIDs = []
        clearStoredBreak()
    }

    private func clearStoredBreak() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: PrefKey.breakEndsAt)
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
            for result in page.latestGrading?.results ?? [] where result.attempted {
                switch result.displayVerdict ?? .pending {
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
