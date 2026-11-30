import Foundation
import SwiftData

/// Spaced review: a failed attempt (wrong / partial / uneasy △ / overtime) puts the problem in the queue for tomorrow.
/// Solving a due item correctly, within the time limit and without △, moves it 1d → 3d → 7d → graduated;
/// any failure resets it to 1d.
enum ReviewScheduler {
    static func failureReason(for attempt: AttemptRecord) -> ReviewReason? {
        switch attempt.verdict {
        case .wrong: return .wrong
        case .partial: return .partial
        case .correct, .none: break
        }
        if attempt.markedUneasy { return .uneasy }
        if attempt.isOvertime { return .overtime }
        return nil
    }

    static func activeItem(for problem: ProblemItem) -> ReviewItem? {
        problem.reviewItems
            .filter { !$0.isGraduated }
            .min { $0.createdAt < $1.createdAt }
    }

    /// Due dates fall on local midnight so "today's reviews" don't depend on the hour the problem was solved.
    static func dueDate(afterDays days: Int, from date: Date) -> Date {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: days, to: start) ?? date.addingTimeInterval(Double(days) * 86_400)
    }

    static func isDue(_ item: ReviewItem, at date: Date) -> Bool {
        !item.isGraduated && item.dueAt <= date
    }

    /// Safe to call more than once for the same attempt: once an item moves forward its due date is in the future,
    /// so a repeated call neither advances it again nor double-counts the review.
    @discardableResult
    static func apply(_ attempt: AttemptRecord, in context: ModelContext, now: Date = Date()) -> ReviewItem? {
        guard let problem = attempt.problem else { return nil }
        let active = activeItem(for: problem)
        let wasDue = active.map { $0.dueAt <= attempt.openedAt } ?? false

        if let reason = failureReason(for: attempt) {
            let firstDue = dueDate(afterDays: ReviewItem.intervalsInDays[0], from: now)
            if let active {
                if wasDue {
                    active.lastReviewedAt = now
                    active.reviewCount += 1
                }
                active.reasonRaw = reason.rawValue
                active.stage = 0
                active.dueAt = firstDue
                return active
            }
            let item = ReviewItem(reason: reason, dueAt: firstDue)
            context.insert(item)
            item.problem = problem
            item.fillPageFields(from: problem)
            return item
        }

        guard attempt.verdict == .correct, let active, wasDue else { return active }
        active.lastReviewedAt = now
        active.reviewCount += 1
        let next = active.stage + 1
        if next >= ReviewItem.intervalsInDays.count {
            active.isGraduated = true
        } else {
            active.stage = next
            active.dueAt = dueDate(afterDays: ReviewItem.intervalsInDays[next], from: now)
        }
        return active
    }
}
