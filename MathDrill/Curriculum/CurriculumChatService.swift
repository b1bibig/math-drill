import Foundation
import SwiftData
import Observation

/// The 커리 coach chat (v1.1): a math-only planning conversation. Every call carries the measured telemetry, the
/// current curriculum and the date-by-date schedule; photos go out only with the turn they were attached to.
/// Replies may end in a `<plan_update>` block, validated the moment it arrives (aliases → book ids) and applied to
/// the exam plan with one tap. Runs on a shared instance so a reply that lands after the screen closed is kept.
@MainActor
@Observable
final class CurriculumChatService {
    static let shared = CurriculumChatService()

    static let tutorMaxTokens = 8_000
    /// Thinking (always on for Opus 5.5) counts against this.
    static let deepMaxTokens = 16_000
    static let maxImages = 3

    static let shorterInstruction = """
    [재요청] 방금 답이 길이 제한으로 잘렸습니다. 설명은 3문장 이내로 줄이고, plan_update에는 바뀌는 키만 짧게 넣어 \
    다시 답하세요.
    """
    static let formatInstruction = """
    [재요청] 방금 plan_update를 읽지 못했습니다. 설명은 짧게, <plan_update>{...}</plan_update> 안에 올바른 JSON \
    하나만 넣어 다시 답하세요.
    """

    enum ChatError: LocalizedError {
        case missingModel

        var errorDescription: String? {
            "설정에서 튜터(또는 정밀) 모델 이름을 입력하세요."
        }
    }

    private(set) var transcripts: [UUID: ChatTranscript] = [:]
    /// The plan whose reply is being waited for (one call at a time, app-wide).
    private(set) var sendingPlanID: UUID?
    /// Plans deleted while a reply was in flight: the reply is dropped instead of recreating their folder.
    private var forgottenPlanIDs = Set<UUID>()

    var isSending: Bool { sendingPlanID != nil }

    private init() {}

    func messages(for planID: UUID) -> [ChatEntry] {
        transcripts[planID]?.messages ?? []
    }

    func loadIfNeeded(_ planID: UUID) {
        guard transcripts[planID] == nil else { return }
        transcripts[planID] = CurriculumChatStore.load(planID: planID)
    }

    // MARK: - Models

    static var hasDeepModel: Bool { APIConfiguration.deepModelIfSet() != nil }

    /// API address, key and at least one chat model (tutor or deep) are set.
    static var isConfigured: Bool {
        guard (try? APIConfiguration.current()) != nil else { return false }
        return model(useDeep: false) != nil
    }

    /// Sonnet (tutor) by default; the deep model only when asked for (or when it is the only one set).
    static func model(useDeep: Bool) -> String? {
        let deep = APIConfiguration.deepModelIfSet()
        if useDeep, let deep { return deep }
        let tutor = AppPreferences.tutorModel
        return tutor.isEmpty ? deep : tutor
    }

    // MARK: - Send / retry

    func send(text: String, images: [Data], useDeep: Bool, plan: ExamPlan, context: ModelContext) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSending, !trimmed.isEmpty || !images.isEmpty else { return }
        let planID = plan.id
        loadIfNeeded(planID)
        forgottenPlanIDs.remove(planID)

        let attached = Array(images.prefix(Self.maxImages))
        var paths: [String] = []
        for data in attached {
            if let path = try? CurriculumChatStore.writeImage(data, planID: planID) {
                paths.append(path)
            }
        }
        append(ChatEntry(role: .user,
                         text: trimmed.isEmpty ? "(사진)" : trimmed,
                         imagePaths: paths,
                         createdAtEpoch: Date().timeIntervalSince1970),
               planID: planID)
        await run(plan: plan, context: context, useDeep: useDeep, images: attached, instruction: nil)
    }

    /// Re-asks the last user turn (with its photos) after a cut-off, unreadable or failed reply.
    func retry(plan: ExamPlan, useDeep: Bool, instruction: String?, context: ModelContext) async {
        guard !isSending else { return }
        let planID = plan.id
        loadIfNeeded(planID)
        guard var transcript = transcripts[planID],
              let lastUser = transcript.messages.lastIndex(where: { $0.role == .user }) else { return }
        let dropped = transcript.messages[(lastUser + 1)...]
        guard !dropped.contains(where: { $0.appliedAtEpoch != nil }) else { return }
        transcript.messages.removeSubrange((lastUser + 1)...)
        transcripts[planID] = CurriculumChatStore.save(transcript, planID: planID)
        let images = transcript.messages[lastUser].imagePaths.compactMap { FileStore.read($0) }
        await run(plan: plan, context: context, useDeep: useDeep, images: images, instruction: instruction)
    }

    private func run(plan: ExamPlan, context: ModelContext, useDeep: Bool, images: [Data], instruction: String?) async {
        let planID = plan.id
        sendingPlanID = planID
        defer { sendingPlanID = nil }

        let reply: ChatEntry
        do {
            guard let model = Self.model(useDeep: useDeep) else { throw ChatError.missingModel }
            let client = try OpenAIClient.fromSettings(timeout: OpenAIClient.deepTimeout)
            let now = Date()
            let telemetry = CurriculumTelemetry.build(context: context, plan: plan, now: now)
            let examDate = plan.examDate
            let system = CurriculumChatPrompt.system + "\n\n"
                + CurriculumChatPrompt.stateText(currentPlan: plan.latestPlan, telemetry: telemetry)
            let messages = CurriculumChatPrompt.messages(system: system,
                                                         turns: CurriculumChatContext.turns(self.messages(for: planID)),
                                                         images: images,
                                                         instruction: instruction)
            let maxTokens = model == APIConfiguration.deepModelIfSet() ? Self.deepMaxTokens : Self.tutorMaxTokens
            let chat = try await client.chat(model: model, messages: messages, maxTokens: maxTokens)
            UsageRecorder.record(chat, purpose: .curriculumChat, in: context)
            reply = Self.makeReply(chat,
                                   telemetry: telemetry,
                                   currentExamDate: examDate,
                                   variantsEnabled: CurriculumService.variantTestsEnabled,
                                   now: Date())
        } catch {
            reply = ChatEntry(role: .assistant,
                              text: error.localizedDescription,
                              createdAtEpoch: Date().timeIntervalSince1970,
                              isError: true)
        }
        guard !forgottenPlanIDs.contains(planID) else { return }
        append(reply, planID: planID)
    }

    /// The assistant message for a reply: text without the block, plus the validated proposal (or why there is none).
    /// Validation uses the telemetry the prompt was built from, so B1/B2 mean what the model saw.
    nonisolated static func makeReply(_ chat: ChatResult,
                                      telemetry: CurriculumTelemetry,
                                      currentExamDate: Date?,
                                      variantsEnabled: Bool,
                                      now: Date) -> ChatEntry {
        let (display, payload) = PlanUpdateParser.split(chat.text)
        var entry = ChatEntry(role: .assistant, text: display, createdAtEpoch: now.timeIntervalSince1970)
        entry.model = chat.model
        entry.truncated = chat.wasTruncated
        switch payload {
        case .none:
            break
        case .truncated:
            entry.truncated = true
            entry.proposalError = "플랜 제안이 길이 제한으로 잘렸습니다."
        case .json(let json):
            do {
                let raw = try PlanUpdateParser.decode(json)
                let proposal = PlanProposalBuilder.build(raw,
                                                         telemetry: telemetry,
                                                         currentExamDate: currentExamDate,
                                                         model: chat.model,
                                                         variantsEnabled: variantsEnabled)
                if proposal.isEmpty {
                    let why = proposal.notes.isEmpty ? "" : " (" + proposal.notes.joined(separator: " ") + ")"
                    entry.proposalError = "제안에 적용할 변경이 없습니다." + why
                } else {
                    entry.proposal = proposal
                }
            } catch {
                entry.proposalError = "플랜 제안 형식 오류: \(error.localizedDescription)"
            }
        }
        if entry.text.isEmpty {
            entry.text = entry.proposal != nil ? "플랜 변경을 제안합니다." : "(빈 답변)"
        }
        return entry
    }

    // MARK: - Apply / reset

    /// Writes a message's proposal into the exam plan. Returns a message to show when it could not be applied.
    @discardableResult
    func apply(messageID: UUID, plan: ExamPlan, context: ModelContext) -> String? {
        guard !CurriculumService.shared.isPlanning else { return "커리 재계산이 끝난 뒤에 적용하세요." }
        guard !isSending else { return "코치 답변을 받는 중입니다. 잠시 뒤에 적용하세요." }
        let planID = plan.id
        loadIfNeeded(planID)
        guard var transcript = transcripts[planID],
              let index = transcript.messages.firstIndex(where: { $0.id == messageID }),
              let proposal = transcript.messages[index].proposal else { return "제안을 찾지 못했습니다." }
        guard transcript.messages[index].appliedAtEpoch == nil else { return nil }

        let now = Date()
        let telemetry = CurriculumTelemetry.build(context: context, plan: plan, now: now)
        let state = ExamPlanState(examDate: plan.examDate,
                                  dailyBudgetMinutes: plan.dailyBudgetMinutes,
                                  scheduleNotes: plan.scheduleNotes,
                                  dailySchedule: plan.dailySchedule,
                                  latestPlan: plan.latestPlan)
        let result = PlanProposalApplier.apply(proposal,
                                               to: state,
                                               fallbackPlan: LocalQueueBuilder.build(from: telemetry),
                                               now: now)

        plan.examDate = result.state.examDate
        plan.dailyBudgetMinutes = result.state.dailyBudgetMinutes
        plan.scheduleNotes = result.state.scheduleNotes
        plan.dailyScheduleJSON = result.state.dailySchedule?.jsonString
        if result.planChanged, let merged = result.state.latestPlan, let json = merged.jsonString {
            if let current = plan.latestPlanJSON {
                plan.previousPlanJSON = current
            }
            plan.latestPlanJSON = json
            plan.lastPlanModel = merged.model ?? proposal.model
            plan.lastPlanError = nil
            // Only a queue made today stands in for today's automatic re-plan.
            if result.queueIsFresh {
                plan.lastPlannedAt = now
            }
        }
        plan.updatedAt = now
        try? context.save()

        transcript.messages[index].appliedAtEpoch = now.timeIntervalSince1970
        transcript.messages[index].proposal?.notes += result.notes
        transcripts[planID] = CurriculumChatStore.save(transcript, planID: planID)
        return nil
    }

    /// Clears the conversation and its photos (the exam plan itself is untouched).
    func reset(planID: UUID) {
        guard sendingPlanID != planID else { return }
        CurriculumChatStore.deleteAll(planID: planID)
        transcripts[planID] = ChatTranscript()
    }

    /// The plan is being deleted: remove its chat folder and drop a reply still in flight.
    func forget(planID: UUID) {
        forgottenPlanIDs.insert(planID)
        CurriculumChatStore.deleteAll(planID: planID)
        transcripts[planID] = nil
    }

    private func append(_ entry: ChatEntry, planID: UUID) {
        var transcript = transcripts[planID] ?? CurriculumChatStore.load(planID: planID)
        transcript.messages.append(entry)
        transcripts[planID] = CurriculumChatStore.save(transcript, planID: planID)
    }
}

// MARK: - Prompt

enum CurriculumChatPrompt {
    static let system = """
    You are a Korean high-school math 내신 coach inside a study app, talking with one student in Korean. You plan \
    MATH study only. Never plan other subjects; their exam days and load only shrink the math time of those days \
    (e.g. the day before and the day of another subject's exam).

    [현재 상태] below is measured by the app from the student's own work (handwriting time, AI grading, hints, spaced \
    review; nothing self-reported), plus the current curriculum and the date-by-date math schedule. Use its numbers; \
    do not ask for data it already has. Book aliases (B1, B2, ...) and PDF page numbers (p.1 = first PDF page) are \
    exactly as listed there.

    Photos are usually an exam timetable or a school calendar. Read dates and subjects carefully (the year is the \
    coming one relative to today). Later turns will NOT see the photo again, so put what matters for math planning \
    into schedule_notes as short text, e.g. "12/14(월) 국어·통합사회 / 12/18(금) 2교시 공통수학2".

    Reply: a short coaching answer in Korean (at most about 8 sentences, math in $...$). Only when you propose a \
    change to the plan, end the reply with exactly one block:
    <plan_update>{JSON}</plan_update>
    Include ONLY the keys that change:
    - "exam_date": "yyyy-MM-dd" = the MATH exam day (not the first day of the exam period).
    - "daily_budget_minutes": the default math minutes per day.
    - "schedule_notes": text that replaces the timetable / constraint memo ("" clears it).
    - "daily_schedule": [{"date":"yyyy-MM-dd","label":"국어 시험 전날","budget_minutes":60,"focus":"",\
    "tasks":["B1 p.12-15 노힌트 재풀이","복습 due 전부"]}] — dates from today to exam_date; budget_minutes = \
    math minutes that day (0 allowed); at most 6 short tasks per day, using book aliases and PDF pages.
    - "replace_schedule": true when daily_schedule is the whole schedule; otherwise the listed dates overwrite the \
    same dates and the other days stay.
    - "plan": only the parts of the curriculum that change, in the planner's shapes: {"headline":"",\
    "diagnosis":{"summary":"","weaknesses":[{"unit":"","evidence":"","action":""}]},\
    "phases":[{"name":"","from_dday":20,"to_dday":14,"focus":""}],\
    "today_queue":[{"id":"q1","book":"B1","kind":"pages","start_page":12,"end_page":15,"number":"",\
    "target_minutes":40,"goal":"","reason":""}],\
    "skip_recommendations":[{"book":"B2","start_page":30,"end_page":44,"reason":""}]}. today_queue is TODAY's \
    ordered list (kind "pages", "review" or "variant"; variant needs a honeypot book, start_page and "number"); its \
    target_minutes total must fit today's math budget. When you change today's daily_schedule line, send a \
    matching today_queue too.
    Do not send plan_update for questions or small talk, and no JSON outside the block.
    """

    /// The context block appended to the system prompt on every call.
    static func stateText(currentPlan: CurriculumPlan?, telemetry: CurriculumTelemetry) -> String {
        var lines = ["[현재 상태]", telemetry.promptText()]
        lines.append("")
        guard let plan = currentPlan else {
            lines.append("[현재 커리] 아직 AI 커리 없음 (앱 기본 큐 사용 중)")
            return lines.joined(separator: "\n")
        }
        let made = plan.createdAt.formatted(.dateTime.month().day())
        lines.append("[현재 커리] \(made) 작성 · \(plan.headline)")
        for phase in plan.phases {
            let range = "D-\(phase.fromDday.map(String.init) ?? "?")~D-\(phase.toDday.map(String.init) ?? "?")"
            lines.append("- 단계 \(phase.name) \(range): \(CurriculumTelemetry.clip(phase.focus, 80))")
        }
        for item in plan.todayQueue {
            let alias = item.bookID.flatMap { id in telemetry.books.first { $0.bookID == id }?.alias } ?? "전체"
            var line = "- 큐 \(item.id) \(item.kind.rawValue) \(alias)"
            if let range = item.pageRange {
                line += " p.\(range.lowerBound + 1)-\(range.upperBound + 1)"
            }
            if let number = item.numberLabel { line += " \(number)번" }
            line += " \(item.targetMinutes)분"
            if !item.goal.isEmpty { line += " · \(CurriculumTelemetry.clip(item.goal, 60))" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// System + history; photos and a retry instruction ride only on the last user turn.
    static func messages(system: String,
                         turns: [(role: ChatEntry.Role, text: String)],
                         images: [Data],
                         instruction: String?) -> [ChatMessage] {
        var messages: [ChatMessage] = [.system(system)]
        for (index, turn) in turns.enumerated() {
            if index == turns.count - 1 && turn.role == .user {
                var parts: [ChatContentPart] = [.text(turn.text)]
                parts += images.map { ChatContentPart.jpeg($0) }
                if let instruction { parts.append(.text(instruction)) }
                messages.append(.user(parts))
            } else {
                messages.append(ChatMessage(role: turn.role == .user ? .user : .assistant, parts: [.text(turn.text)]))
            }
        }
        return messages
    }
}
