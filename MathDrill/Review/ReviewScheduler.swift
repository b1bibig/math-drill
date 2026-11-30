import Foundation
import SwiftData

/// Spaced review for page problems, keyed by `problemKey` (book#page#number).
/// A failure (X, △, unfinished, or O that was uneasy / overtime / needed the level-3 hint) queues the problem
/// for tomorrow; solving a due item cleanly moves it 1d → 3d → 7d → graduated; any failure resets it to 1d.
enum ReviewScheduler {
    static func failureReason(for result: PageProblemResult) -> ReviewReason? {
        guard result.attempted, let verdict = result.displayVerdict else { return nil }
        switch verdict {
        case .wrong: return .wrong
        case .partial: return .partial
        case .unfinished: return .unfinished
        case .correct: break
        case .unattempted, .pending: return nil
        }
        if result.markedUneasy { return .uneasy }
        if result.isOvertime { return .overtime }
        if result.hintsUsed >= PageHintService.maxLevel { return .hinted }
        return nil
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

    static func activeItem(problemKey: String, in context: ModelContext) -> ReviewItem? {
        let key: String? = problemKey
        let descriptor = FetchDescriptor<ReviewItem>(
            predicate: #Predicate<ReviewItem> { item in item.problemKey == key && item.isGraduated == false }
        )
        return (try? context.fetch(descriptor))?.min { $0.createdAt < $1.createdAt }
    }

    /// Idempotent per result: calling again for the same result (e.g. after the student changes △ or the
    /// verdict) re-evaluates it without counting a second review or advancing twice.
    @discardableResult
    static func apply(result: PageProblemResult, in context: ModelContext, now: Date = Date()) -> ReviewItem? {
        guard result.attempted, !result.isPending else { return nil }
        let active = activeItem(problemKey: result.problemKey, in: context)
        let isSameResult = active?.lastResultID == result.id
        let wasDue = active.map { $0.dueAt <= result.createdAt } ?? false

        if let reason = failureReason(for: result) {
            let firstDue = dueDate(afterDays: ReviewItem.intervalsInDays[0], from: now)
            if let active {
                if wasDue && !isSameResult {
                    active.lastReviewedAt = now
                    active.reviewCount += 1
                }
                active.reasonRaw = reason.rawValue
                active.stage = 0
                active.dueAt = firstDue
                active.lastResultID = result.id
                active.diagnosisSnippet = snippet(of: result)
                return active
            }
            let item = ReviewItem(reason: reason, dueAt: firstDue)
            context.insert(item)
            item.bookID = result.bookID
            item.pageIndex = result.pageIndex
            item.numberLabel = result.numberLabel
            item.problemKey = result.problemKey
            item.lastResultID = result.id
            item.diagnosisSnippet = snippet(of: result)
            return item
        }

        guard let active else { return nil }
        if isSameResult {
            // The student overrode this very result to "correct": an item it alone queued goes away.
            if active.reviewCount == 0 && active.problem == nil {
                context.delete(active)
                return nil
            }
            return active
        }
        guard wasDue else { return active }
        active.lastReviewedAt = now
        active.reviewCount += 1
        active.lastResultID = result.id
        let next = active.stage + 1
        if next >= ReviewItem.intervalsInDays.count {
            active.isGraduated = true
        } else {
            active.stage = next
            active.dueAt = dueDate(afterDays: ReviewItem.intervalsInDays[next], from: now)
        }
        return active
    }

    private static func snippet(of result: PageProblemResult) -> String? {
        let source = result.diagnosis ?? result.errorLine ?? ""
        let firstLine = source.split(separator: "\n").first.map(String.init) ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > 60 ? String(trimmed.prefix(60)) + "…" : trimmed
    }
}
