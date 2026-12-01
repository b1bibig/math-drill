import Foundation
import SwiftData
import Observation

/// Builds today's curriculum with the planner model (v1.1 요구 2): telemetry text in, validated
/// `CurriculumPlan` JSON out. The deep model (Opus) is used when set, else the tutor model (Sonnet).
/// A failed run never overwrites the stored plan; the tab falls back to the local queue meanwhile.
@MainActor
@Observable
final class CurriculumService {
    static let shared = CurriculumService()

    /// Variant tests ship in M2; until then the planner is told not to schedule them and the validator drops them.
    static let variantTestsEnabled = true
    /// Thinking (always on for Opus 5.5) counts against this, so it is generous.
    static let maxTokens = 16_000

    enum PlanError: LocalizedError {
        case truncated
        case encoding

        var errorDescription: String? {
            switch self {
            case .truncated: return "커리 응답이 너무 길어 잘렸습니다. 다시 시도해 주세요."
            case .encoding: return "커리 결과를 저장하지 못했습니다."
            }
        }
    }

    /// The plan being re-planned right now (one run at a time, app-wide).
    private(set) var planningPlanID: UUID?

    var isPlanning: Bool { planningPlanID != nil }

    private init() {}

    // MARK: - Prompt

    static var systemPrompt: String {
        let kinds = variantTestsEnabled
            ? "\"pages\", \"review\" or \"variant\""
            : "\"pages\" or \"review\""
        let variantRule = variantTestsEnabled
            ? """
            - kind "variant": a blank-page test on an AI-made twin of ONE honeypot problem (book, start_page and \
            "number" = the printed problem number are required). Use it for honeypot problems the student got right \
            earlier, to check that the method transfers rather than the memorized answer.
            """
            : "- Do not use kind \"variant\" (not available yet)."
        return """
        You are a Korean high-school math 내신 coach. You plan one student's study until a school exam, using \
        telemetry the study app measured automatically from the student's own work (handwriting time, AI grading, \
        hints, spaced review). Nothing in it is self-reported.

        Return ONLY one JSON object, no code fences:
        {"headline":"","diagnosis":{"summary":"","weaknesses":[{"unit":"","evidence":"","action":""}]},
        "phases":[{"name":"","from_dday":20,"to_dday":14,"focus":""}],
        "today_queue":[{"id":"q1","book":"B1","kind":"pages","start_page":12,"end_page":15,"number":"",
        "target_minutes":40,"goal":"","reason":""}],
        "skip_recommendations":[{"book":"B2","start_page":30,"end_page":44,"reason":""}]}

        Rules
        - Refer to books only by their alias (B1, B2, ...). Page numbers are the app's PDF page numbers exactly as in \
        the telemetry (p.1 = first PDF page), never the printed page numbers.
        - today_queue is TODAY's ordered to-do list. kind is \(kinds). "pages" = solve start_page..end_page of one \
        book; size each item with that book's measured minutes per page. "review" = clear the due spaced-review \
        problems ("book" optional; empty = all books).
        \(variantRule)
        - The sum of target_minutes should be close to, and not above, the daily budget. At most 8 items.
        - Book roles: honeypot (필수 출제풀) is where exam problems come from, as written or slightly changed: every \
        in-scope honeypot page must be done before the exam and then solved correctly without hints within the \
        target time. drill (유형서) trains speed and problem types, aimed at weak units. pastExam (학교 기출) calibrates \
        difficulty and time; reference is support only. Follow the student's notes and the past-exam profile.
        - Stay inside the exam scope. Do not schedule pages that are already done unless re-solving a weak unit is the \
        point, and then say so in reason.
        - diagnosis.summary: 2-3 sentences on where the student stands for this exam. weaknesses: at most 3, each \
        citing numbers from the telemetry as evidence, with one concrete action. If there is little data, say so and \
        plan conservatively.
        - phases: a roadmap from today to the exam day, 2-5 phases; from_dday/to_dday count down (20 then 14).
        - skip_recommendations: page ranges to skip or postpone given the time left (e.g. a unit already solid: high \
        accuracy, no hints, within time). [] when none.
        - [날짜별 수학 일정] (when present) was agreed with the student and is read-only: build today_queue from \
        today's line (★: its focus and tasks) and keep the phases consistent with it. The daily budget shown is already \
        today's math budget from that schedule. Never plan other subjects; their exam days only shrink math time. \
        Respect [시간표·제약 메모].
        - Keep the plan consistent with the previous plan unless the data says otherwise.
        - Write in Korean, short sentences. goal: one measurable target (e.g. "노힌트 8/10, 문항당 1:30 이내"). reason: \
        why this now, citing numbers. Math in $...$.
        """
    }

    static let shorterInstruction = """
    [재요청] 이전 응답이 길이 제한으로 잘렸습니다. today_queue는 최대 6개, 모든 문장은 짧게, phases는 최대 3개로 \
    줄여서 JSON 하나만 다시 답하세요.
    """

    // MARK: - Run

    /// Re-plans `plan` now. Errors are stored on the plan (`lastPlanError`); the previous plan stays.
    func replan(_ plan: ExamPlan, context: ModelContext) async {
        guard planningPlanID == nil else { return }
        planningPlanID = plan.id
        defer { planningPlanID = nil }

        do {
            let model = try APIConfiguration.deepModelIfSet() ?? APIConfiguration.requireTutorModel()
            let client = try OpenAIClient.fromSettings(timeout: OpenAIClient.deepTimeout)
            let now = Date()
            let telemetry = CurriculumTelemetry.build(context: context, plan: plan, now: now)
            let userText = telemetry.promptText() + "\n\nJSON으로만 답하세요."

            var chat = try await client.chat(model: model,
                                             messages: [.system(Self.systemPrompt), .user([.text(userText)])],
                                             maxTokens: Self.maxTokens)
            UsageRecorder.record(chat, purpose: .curriculumPlan, in: context)
            if chat.wasTruncated {
                chat = try await client.chat(model: model,
                                             messages: [.system(Self.systemPrompt),
                                                        .user([.text(userText), .text(Self.shorterInstruction)])],
                                             maxTokens: Self.maxTokens)
                UsageRecorder.record(chat, purpose: .curriculumPlan, in: context)
                guard !chat.wasTruncated else { throw PlanError.truncated }
            }

            let raw = try LenientJSON.decode(RawPlanReply.self, from: chat.text)
            let validated = CurriculumPlanValidator.validate(raw,
                                                             telemetry: telemetry,
                                                             model: chat.model,
                                                             variantsEnabled: Self.variantTestsEnabled,
                                                             fallback: LocalQueueBuilder.build(from: telemetry))
            guard let json = validated.jsonString else { throw PlanError.encoding }
            if let current = plan.latestPlanJSON {
                plan.previousPlanJSON = current
            }
            plan.latestPlanJSON = json
            plan.lastPlannedAt = now
            plan.lastPlanModel = chat.model
            plan.lastPlanError = nil
            plan.updatedAt = Date()
        } catch {
            plan.lastPlanError = error.localizedDescription
        }
        try? context.save()
    }

    /// Re-plans once per local day, the first time the tab appears. A failed automatic run is not retried the same
    /// day (the student can still tap [커리 재계산]), so a broken relay never costs more than one call a day.
    func autoReplanIfNeeded(_ plan: ExamPlan, context: ModelContext, now: Date = Date()) {
        guard plan.autoReplanDaily, !isPlanning, plan.dDay(from: now) >= 0 else { return }
        let today = Calendar.current.startOfDay(for: now)
        if let last = plan.lastPlannedAt, last >= today { return }
        guard Self.isConfigured else { return }

        let components = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let key = String(format: "%@|%04d-%02d-%02d", plan.id.uuidString,
                         components.year ?? 0, components.month ?? 0, components.day ?? 0)
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: PrefKey.curriculumLastAutoAttempt) != key else { return }
        defaults.set(key, forKey: PrefKey.curriculumLastAutoAttempt)

        Task {
            await self.replan(plan, context: context)
        }
    }

    /// API address, key and a planner model are all set.
    static var isConfigured: Bool {
        guard (try? APIConfiguration.current()) != nil else { return false }
        return APIConfiguration.deepModelIfSet() != nil || !AppPreferences.tutorModel.isEmpty
    }

    /// The model a re-plan would use, for display.
    static var plannerModelName: String? {
        APIConfiguration.deepModelIfSet() ?? (AppPreferences.tutorModel.isEmpty ? nil : AppPreferences.tutorModel)
    }
}
