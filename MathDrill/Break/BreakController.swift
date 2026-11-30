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

    @ObservationIgnored private var completedProblems = 0
    @ObservationIgnored private var completedPages = 0
    @ObservationIgnored private var recentAttemptIDs: [UUID] = []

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

    func startBreak(now: Date = Date()) {
        let end = now.addingTimeInterval(Double(AppPreferences.breakMinutes) * 60)
        let ids = Array(recentAttemptIDs.suffix(AppPreferences.breakReportCount))
        endsAt = end
        reportAttemptIDs = ids
        completedProblems = 0
        completedPages = 0
        recentAttemptIDs = []

        let defaults = UserDefaults.standard
        defaults.set(end.timeIntervalSince1970, forKey: PrefKey.breakEndsAt)
        defaults.set(ids.map { $0.uuidString }, forKey: PrefKey.breakReportAttemptIDs)
    }

    func endBreak() {
        endsAt = nil
        reportAttemptIDs = []
        clearStoredBreak()
    }

    private func clearStoredBreak() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: PrefKey.breakEndsAt)
        defaults.removeObject(forKey: PrefKey.breakReportAttemptIDs)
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
