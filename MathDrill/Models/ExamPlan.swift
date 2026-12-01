import Foundation
import SwiftData

/// One school exam the curriculum plans toward (v1.1). Several may exist (midterm / final); one is active.
/// Books are referenced by `bookID` inside `scopeJSON` only — no relationship to `StudyBook`, so deleting a book
/// never touches this model's schema (stale ids are ignored and cleaned up on delete).
@Model
final class ExamPlan {
    @Attribute(.unique) var id: UUID
    /// e.g. "2학기 기말".
    var title: String
    /// Local calendar date of the exam (the time of day is ignored; D-day counts local midnights).
    var examDate: Date
    var dailyBudgetMinutes: Int
    /// Free text from the student, e.g. "허니팟 10문제 중 6문제 출제 / 나머지 랜덤".
    var notes: String = ""
    var isActive: Bool = true
    /// `ExamScope` JSON: which books and which units / page ranges are on the exam.
    var scopeJSON: String?
    /// Short summary of the past-exam profiles (≤ 800 chars), injected into the curriculum prompt (M2 fills it).
    var examProfileSummary: String?
    /// Validated `CurriculumPlan` JSON (only ever written after validation).
    var latestPlanJSON: String?
    /// The plan before the latest one (stability context and one-step rollback).
    var previousPlanJSON: String?
    var lastPlannedAt: Date?
    var lastPlanModel: String?
    var lastPlanError: String?
    /// Re-plan automatically the first time the curriculum tab opens on a new day.
    var autoReplanDaily: Bool = true
    /// Timetable / per-day constraints for math (other subjects' exam days etc.), from the coach chat or the editor.
    var scheduleNotes: String?
    /// `DailySchedule` JSON: the date-by-date math plan agreed in the coach chat. Kept apart from `latestPlanJSON`
    /// because re-plans rebuild that every day; the planner reads this one as fixed input.
    var dailyScheduleJSON: String?
    var createdAt: Date
    var updatedAt: Date

    init(title: String, examDate: Date, dailyBudgetMinutes: Int) {
        let now = Date()
        self.id = UUID()
        self.title = title
        self.examDate = examDate
        self.dailyBudgetMinutes = dailyBudgetMinutes
        self.createdAt = now
        self.updatedAt = now
    }

    var scope: ExamScope {
        get { ExamScope.decode(scopeJSON) ?? ExamScope() }
        set { scopeJSON = newValue.jsonString }
    }

    var latestPlan: CurriculumPlan? {
        CurriculumPlan.decode(latestPlanJSON)
    }

    var previousPlan: CurriculumPlan? {
        CurriculumPlan.decode(previousPlanJSON)
    }

    var dailySchedule: DailySchedule? {
        DailySchedule.decode(dailyScheduleJSON)
    }

    /// Days from today's local midnight to the exam day's local midnight (0 = exam today, negative = past).
    func dDay(from now: Date = Date()) -> Int {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let exam = calendar.startOfDay(for: examDate)
        return calendar.dateComponents([.day], from: today, to: exam).day ?? 0
    }

    var dDayLabel: String {
        let days = dDay()
        if days > 0 { return "D-\(days)" }
        if days == 0 { return "D-Day" }
        return "시험 종료"
    }
}

enum ExamPlanStore {
    /// The active plan; when several are flagged (should not happen) the newest wins.
    static func active(in context: ModelContext) -> ExamPlan? {
        let descriptor = FetchDescriptor<ExamPlan>(
            predicate: #Predicate<ExamPlan> { plan in plan.isActive == true },
            sortBy: [SortDescriptor(\ExamPlan.updatedAt, order: .reverse)]
        )
        return try? context.fetch(descriptor).first
    }

    /// Makes `plan` the only active plan.
    static func activate(_ plan: ExamPlan, in context: ModelContext) {
        let all = (try? context.fetch(FetchDescriptor<ExamPlan>())) ?? []
        for other in all where other.id != plan.id && other.isActive {
            other.isActive = false
        }
        plan.isActive = true
        plan.updatedAt = Date()
        try? context.save()
    }

    /// Removes a deleted book from every plan's scope.
    static func removeBook(_ bookID: UUID, in context: ModelContext) {
        let all = (try? context.fetch(FetchDescriptor<ExamPlan>())) ?? []
        for plan in all {
            var scope = plan.scope
            let before = scope.books.count
            scope.books.removeAll { $0.bookID == bookID }
            if scope.books.count != before {
                plan.scope = scope
                plan.updatedAt = Date()
            }
        }
    }
}
