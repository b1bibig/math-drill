import Foundation

// Foundation-only logic of the curriculum coach chat: the `<plan_update>` block, its validation against the
// telemetry the prompt was built from, the partial merge into the exam plan, and the chat transcript.

// MARK: - Transcript (stored as `CurriculumChat/<planID>/history.json`, never in SwiftData)

struct ChatTranscript: Codable, Equatable {
    var v: Int = 1
    var messages: [ChatEntry] = []

    static let messageLimit = 80
}

struct ChatEntry: Codable, Equatable, Identifiable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    var id: UUID = UUID()
    var role: Role
    var text: String
    /// FileStore-relative JPEG paths (user turns only). Sent to the model only in the turn they were attached.
    var imagePaths: [String] = []
    var createdAtEpoch: Double
    var model: String?
    var proposal: PlanProposal?
    /// The reply had a `<plan_update>` block that could not be used.
    var proposalError: String?
    /// The reply hit max_tokens.
    var truncated: Bool = false
    /// A failed call (network, configuration); not sent back to the model.
    var isError: Bool = false
    var appliedAtEpoch: Double?

    var createdAt: Date { Date(timeIntervalSince1970: createdAtEpoch) }
    var appliedAt: Date? { appliedAtEpoch.map { Date(timeIntervalSince1970: $0) } }
}

// MARK: - `<plan_update>` block

enum PlanUpdateParser {
    enum Payload: Equatable {
        case none
        case json(String)
        /// An opening tag without its closing tag (the reply was cut off).
        case truncated
    }

    static let openTag = "<plan_update>"
    static let closeTag = "</plan_update>"

    /// Text to show (every block removed) and the last complete block's JSON.
    static func split(_ text: String) -> (display: String, payload: Payload) {
        var remaining = text
        var display = ""
        var payload = Payload.none
        while let open = remaining.range(of: openTag, options: .caseInsensitive) {
            display += remaining[..<open.lowerBound]
            let rest = remaining[open.upperBound...]
            guard let close = rest.range(of: closeTag, options: .caseInsensitive) else {
                payload = .truncated
                remaining = ""
                break
            }
            payload = .json(String(rest[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
            remaining = String(rest[close.upperBound...])
        }
        display += remaining
        return (display.trimmingCharacters(in: .whitespacesAndNewlines), payload)
    }

    static func decode(_ json: String) throws -> RawPlanUpdate {
        try LenientJSON.decode(RawPlanUpdate.self, from: json)
    }
}

/// Parts of a `CurriculumPlan` a chat update may replace.
enum CurriculumPlanField: String, Codable, CaseIterable {
    case headline
    case diagnosis
    case phases
    case todayQueue
    case skips

    var label: String {
        switch self {
        case .headline: return "헤드라인"
        case .diagnosis: return "진단·약점"
        case .phases: return "로드맵"
        case .todayQueue: return "오늘 큐"
        case .skips: return "스킵 권고"
        }
    }
}

/// The `plan` object: the planner's shapes, plus which keys were actually present (absent = keep the current value,
/// present but empty = replace with empty).
struct RawPlanPatch: Decodable {
    var reply: RawPlanReply
    var fields: Set<CurriculumPlanField>
    var dailySchedule: [RawScheduleDay]?

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private static let fieldKeys: [String: CurriculumPlanField] = [
        "headline": .headline,
        "diagnosis": .diagnosis,
        "phases": .phases,
        "today_queue": .todayQueue,
        "todayQueue": .todayQueue,
        "skip_recommendations": .skips,
        "skipRecommendations": .skips
    ]

    init(from decoder: Decoder) throws {
        reply = try RawPlanReply(from: decoder)
        let container = try decoder.container(keyedBy: AnyKey.self)
        var present = Set<CurriculumPlanField>()
        for key in container.allKeys {
            guard let field = Self.fieldKeys[key.stringValue] else { continue }
            // `null` counts as absent.
            if (try? container.decodeNil(forKey: key)) == true { continue }
            present.insert(field)
        }
        fields = present
        dailySchedule = RawScheduleDay.list(container, AnyKey(stringValue: "daily_schedule"))
            ?? RawScheduleDay.list(container, AnyKey(stringValue: "dailySchedule"))
    }
}

struct RawPlanUpdate: Decodable {
    var examDate: String?
    var dailyBudgetMinutes: Int?
    var hasScheduleNotes = false
    var scheduleNotes: String?
    var dailySchedule: [RawScheduleDay]?
    var replaceSchedule = false
    var plan: RawPlanPatch?

    private enum CodingKeys: String, CodingKey {
        case examDate = "exam_date"
        case dailyBudgetMinutes = "daily_budget_minutes"
        case scheduleNotes = "schedule_notes"
        case dailySchedule = "daily_schedule"
        case replaceSchedule = "replace_schedule"
        case plan
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        examDate = LenientField.string(container, .examDate)
        dailyBudgetMinutes = LenientField.int(container, .dailyBudgetMinutes).map(abs)
        if container.contains(.scheduleNotes), (try? container.decodeNil(forKey: .scheduleNotes)) != true {
            hasScheduleNotes = true
            scheduleNotes = LenientField.string(container, .scheduleNotes) ?? ""
        }
        replaceSchedule = LenientField.bool(container, .replaceSchedule)
        plan = try? container.decodeIfPresent(RawPlanPatch.self, forKey: .plan)
        dailySchedule = RawScheduleDay.list(container, .dailySchedule) ?? plan?.dailySchedule
    }
}

struct RawScheduleDay: Decodable {
    var date: String?
    var label: String?
    var budgetMinutes: Int?
    var focus: String?
    var tasks: [String]

    private enum CodingKeys: String, CodingKey {
        case date, label, focus, tasks
        case budgetMinutes = "budget_minutes"
        case budgetCamel = "budgetMinutes"
        case mathMinutes = "math_minutes"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = LenientField.string(container, .date)
        label = LenientField.string(container, .label)
        budgetMinutes = (LenientField.int(container, .budgetMinutes)
            ?? LenientField.int(container, .budgetCamel)
            ?? LenientField.int(container, .mathMinutes)).map(abs)
        focus = LenientField.string(container, .focus)
        let raw = (try? container.decodeIfPresent([RawTask].self, forKey: .tasks)) ?? nil
        tasks = (raw ?? []).map(\.text).filter { !$0.isEmpty }
        if raw == nil {
            tasks = LenientField.strings(container, .tasks)
        }
    }

    /// nil when the key is missing (or null); `[]` when present but empty or unreadable.
    static func list<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> [RawScheduleDay]? {
        guard container.contains(key), (try? container.decodeNil(forKey: key)) != true else { return nil }
        return (try? container.decode([RawScheduleDay].self, forKey: key)) ?? []
    }
}

/// A task: a plain string, or `{"text","book","start_page","end_page","minutes"}` flattened to one line.
struct RawTask: Decodable {
    var text: String

    private enum CodingKeys: String, CodingKey {
        case text, goal, book, minutes
        case startPage = "start_page"
        case endPage = "end_page"
        case targetMinutes = "target_minutes"
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let string = try? single.decode(FlexibleString.self) {
            if !string.value.isEmpty {
                text = string.value.trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
        }
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            text = ""
            return
        }
        var parts: [String] = []
        if let book = LenientField.string(container, .book) { parts.append(book) }
        if let start = LenientField.int(container, .startPage).map(abs) {
            let end = LenientField.int(container, .endPage).map(abs) ?? start
            parts.append(end > start ? "p.\(start)–\(end)" : "p.\(start)")
        }
        if let body = LenientField.string(container, .text) ?? LenientField.string(container, .goal) {
            parts.append(body)
        }
        if let minutes = (LenientField.int(container, .minutes) ?? LenientField.int(container, .targetMinutes)).map(abs) {
            parts.append("\(minutes)분")
        }
        text = parts.joined(separator: " ")
    }
}

// MARK: - Validated proposal (stored with the assistant message)

struct PlanProposal: Codable, Equatable {
    var v: Int = 1
    var createdAtEpoch: Double
    /// Local day the proposal was made (`DayKey`); a today_queue from an earlier day is not applied.
    var dayKey: String
    var model: String?
    /// `DayKey` of the math exam.
    var examDate: String?
    var dailyBudgetMinutes: Int?
    var scheduleNotesChanged: Bool = false
    /// Empty = clear the memo.
    var scheduleNotes: String?
    /// nil = schedule unchanged.
    var scheduleDays: [DailySchedule.Day]?
    var replaceSchedule: Bool = false
    /// Validated against the prompt's telemetry: book ids are real, pages 0-based. Only `planFields` are used.
    var planPatch: CurriculumPlan?
    var planFields: [CurriculumPlanField] = []
    /// What validation changed or dropped.
    var notes: [String] = []

    var isEmpty: Bool {
        examDate == nil && dailyBudgetMinutes == nil && !scheduleNotesChanged && scheduleDays == nil
            && (planPatch == nil || planFields.isEmpty)
    }
}

enum PlanProposalBuilder {
    static let budgetRange: ClosedRange<Int> = 20...720
    static let dayBudgetRange: ClosedRange<Int> = 0...720
    static let maxDays = 60
    static let maxTasksPerDay = 8
    static let scheduleNotesLimit = 1500

    static func build(_ raw: RawPlanUpdate,
                      telemetry: CurriculumTelemetry,
                      currentExamDate: Date?,
                      model: String?,
                      variantsEnabled: Bool,
                      calendar: Calendar = .current) -> PlanProposal {
        let now = telemetry.now
        let todayKey = DayKey.string(from: now, calendar: calendar)
        var proposal = PlanProposal(createdAtEpoch: now.timeIntervalSince1970, dayKey: todayKey, model: model)

        // Exam date (the math exam day).
        if let text = raw.examDate {
            if let key = DayKey.parse(text, today: now, calendar: calendar) {
                if key < todayKey {
                    proposal.notes.append("시험일 \(DayKey.label(key, calendar: calendar))은 지난 날짜라 반영하지 않았습니다.")
                } else {
                    proposal.examDate = key
                }
            } else {
                proposal.notes.append("시험일 \"\(text)\"을 날짜로 읽지 못했습니다.")
            }
        }

        if let minutes = raw.dailyBudgetMinutes {
            let clamped = min(max(minutes, budgetRange.lowerBound), budgetRange.upperBound)
            if clamped != minutes { proposal.notes.append("하루 기본 시간을 \(clamped)분으로 맞췄습니다.") }
            proposal.dailyBudgetMinutes = clamped
        }

        if raw.hasScheduleNotes {
            proposal.scheduleNotesChanged = true
            proposal.scheduleNotes = CurriculumPlanValidator.clip(raw.scheduleNotes ?? "", scheduleNotesLimit)
        }

        let examKey = proposal.examDate ?? currentExamDate.map { DayKey.string(from: $0, calendar: calendar) }
        if let rawDays = raw.dailySchedule {
            let defaultBudget = proposal.dailyBudgetMinutes ?? telemetry.baseBudgetMinutes ?? telemetry.dailyBudgetMinutes
            let (days, notes) = validateDays(rawDays, todayKey: todayKey, examKey: examKey, defaultBudget: defaultBudget,
                                             telemetry: telemetry, calendar: calendar)
            proposal.notes += notes
            proposal.replaceSchedule = raw.replaceSchedule
            // An empty list only means something when it replaces the schedule (clears it).
            if !days.isEmpty || raw.replaceSchedule {
                proposal.scheduleDays = days
            }
        }

        if let patch = raw.plan, !patch.fields.isEmpty {
            var planTelemetry = telemetry
            planTelemetry.dailyBudgetMinutes = todayBudget(proposal: proposal, telemetry: telemetry, todayKey: todayKey)
            var validated = CurriculumPlanValidator.validate(patch.reply,
                                                             telemetry: planTelemetry,
                                                             model: model,
                                                             variantsEnabled: variantsEnabled,
                                                             fallback: LocalQueueBuilder.build(from: planTelemetry))
            // The validator's notes are all about the queue.
            if patch.fields.contains(.todayQueue) {
                proposal.notes += validated.notes
            } else {
                validated.notes = []
            }
            proposal.planPatch = validated
            proposal.planFields = CurriculumPlanField.allCases.filter { patch.fields.contains($0) }
        }
        return proposal
    }

    /// The budget today's queue is checked against: the proposal's own day entry, else the current schedule's
    /// (already in the telemetry), else the proposal's new default.
    static func todayBudget(proposal: PlanProposal, telemetry: CurriculumTelemetry, todayKey: String) -> Int {
        if let day = proposal.scheduleDays?.first(where: { $0.date == todayKey }) {
            return max(CurriculumTelemetry.minimumDayBudget, day.budgetMinutes)
        }
        if proposal.replaceSchedule || telemetry.dailySchedule?.day(forKey: todayKey) == nil,
           let budget = proposal.dailyBudgetMinutes {
            return budget
        }
        return telemetry.dailyBudgetMinutes
    }

    static func validateDays(_ rawDays: [RawScheduleDay],
                             todayKey: String,
                             examKey: String?,
                             defaultBudget: Int,
                             telemetry: CurriculumTelemetry,
                             calendar: Calendar = .current) -> ([DailySchedule.Day], [String]) {
        var byDate: [String: DailySchedule.Day] = [:]
        var unreadable = 0, past = 0, afterExam = 0, duplicates = 0
        for raw in rawDays {
            guard let text = raw.date, let key = DayKey.parse(text, today: telemetry.now, calendar: calendar) else {
                unreadable += 1
                continue
            }
            if key < todayKey { past += 1; continue }
            if let examKey, key > examKey { afterExam += 1; continue }
            if byDate[key] != nil { duplicates += 1 }
            let budget = min(max(raw.budgetMinutes ?? defaultBudget, dayBudgetRange.lowerBound), dayBudgetRange.upperBound)
            let tasks = raw.tasks.prefix(maxTasksPerDay).map {
                CurriculumPlanValidator.clip(resolveAliases($0, telemetry: telemetry), 120)
            }
            byDate[key] = DailySchedule.Day(date: key,
                                            label: CurriculumPlanValidator.clip(raw.label ?? "", 30),
                                            budgetMinutes: budget,
                                            focus: CurriculumPlanValidator.clip(resolveAliases(raw.focus ?? "", telemetry: telemetry), 160),
                                            tasks: tasks.filter { !$0.isEmpty })
        }
        var days = byDate.values.sorted { $0.date < $1.date }
        var notes: [String] = []
        if days.count > maxDays {
            notes.append("날짜별 일정은 앞에서부터 \(maxDays)일만 남겼습니다.")
            days = Array(days.prefix(maxDays))
        }
        if unreadable > 0 { notes.append("날짜를 읽지 못한 일정 \(unreadable)개를 뺐습니다.") }
        if past > 0 { notes.append("지난 날짜 일정 \(past)개를 뺐습니다.") }
        if afterExam > 0 { notes.append("시험일 뒤 일정 \(afterExam)개를 뺐습니다.") }
        if duplicates > 0 { notes.append("같은 날짜가 겹친 일정 \(duplicates)개는 마지막 것만 남겼습니다.") }
        return (days, notes)
    }

    /// "B1 p.12" → "「쎈 공통수학2」 p.12": aliases are renumbered on every telemetry build, titles are not.
    static func resolveAliases(_ text: String, telemetry: CurriculumTelemetry) -> String {
        guard !text.isEmpty,
              let regex = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9])[Bb]([0-9]{1,2})(?![0-9])") else { return text }
        let source = text as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let alias = "B" + source.substring(with: match.range(at: 1))
            guard let id = telemetry.aliasMap[alias], let book = telemetry.book(id) else { continue }
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += "「\(CurriculumTelemetry.clip(book.title, 16))」"
            cursor = match.range.location + match.range.length
        }
        result += source.substring(from: cursor)
        return result
    }
}

// MARK: - Applying a proposal

/// The `ExamPlan` columns a proposal touches, as plain values.
struct ExamPlanState: Equatable {
    var examDate: Date
    var dailyBudgetMinutes: Int
    var scheduleNotes: String?
    var dailySchedule: DailySchedule?
    var latestPlan: CurriculumPlan?
}

enum PlanProposalApplier {
    struct Result: Equatable {
        var state: ExamPlanState
        var planChanged: Bool
        /// The merged plan's today_queue was made today (so the day's automatic re-plan can be skipped).
        var queueIsFresh: Bool
        var notes: [String]
    }

    static func apply(_ proposal: PlanProposal,
                      to current: ExamPlanState,
                      fallbackPlan: CurriculumPlan,
                      now: Date,
                      calendar: Calendar = .current) -> Result {
        var state = current
        var notes: [String] = []
        let todayKey = DayKey.string(from: now, calendar: calendar)

        if let key = proposal.examDate, let date = DayKey.date(from: key, calendar: calendar) {
            state.examDate = date
        }
        if let minutes = proposal.dailyBudgetMinutes {
            state.dailyBudgetMinutes = minutes
        }
        if proposal.scheduleNotesChanged {
            let text = proposal.scheduleNotes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            state.scheduleNotes = text.isEmpty ? nil : text
        }

        // Schedule: upsert by date (or replace), then keep today...exam day only.
        var days = proposal.replaceSchedule && proposal.scheduleDays != nil ? [] : (current.dailySchedule?.days ?? [])
        for day in proposal.scheduleDays ?? [] {
            days.removeAll { $0.date == day.date }
            days.append(day)
        }
        let examKey = DayKey.string(from: state.examDate, calendar: calendar)
        days = days.filter { $0.date >= todayKey && $0.date <= examKey }.sorted { $0.date < $1.date }
        state.dailySchedule = days.isEmpty ? nil : DailySchedule(days: days)

        // Plan parts.
        var fields = Set(proposal.planFields)
        if fields.contains(.todayQueue), proposal.dayKey != todayKey {
            fields.remove(.todayQueue)
            notes.append("이전 날짜의 제안이라 오늘 큐는 적용하지 않았습니다.")
        }
        var planChanged = false
        var queueIsFresh = false
        if let patch = proposal.planPatch, !fields.isEmpty {
            let base = current.latestPlan ?? fallbackPlan
            let baseIsToday = base.createdAt >= calendar.startOfDay(for: now)
            queueIsFresh = fields.contains(.todayQueue) || baseIsToday
            var merged = base
            merged.source = "ai"
            merged.model = patch.model ?? base.model
            merged.createdAtEpoch = queueIsFresh ? now.timeIntervalSince1970 : base.createdAtEpoch
            if fields.contains(.headline) { merged.headline = patch.headline }
            if fields.contains(.diagnosis) {
                merged.diagnosis = patch.diagnosis
                merged.weaknesses = patch.weaknesses
            }
            if fields.contains(.phases) { merged.phases = patch.phases }
            if fields.contains(.skips) { merged.skips = patch.skips }
            if fields.contains(.todayQueue) {
                merged.todayQueue = patch.todayQueue
                merged.notes = patch.notes
            }
            let labels = CurriculumPlanField.allCases.filter { fields.contains($0) }.map(\.label)
            merged.notes.removeAll { $0.hasPrefix(appliedNotePrefix) }
            merged.notes.append(appliedNotePrefix + labels.joined(separator: "·"))
            state.latestPlan = merged
            planChanged = true
        }
        return Result(state: state, planChanged: planChanged, queueIsFresh: queueIsFresh, notes: notes)
    }

    static let appliedNotePrefix = "코치 대화에서 적용: "
}

// MARK: - Summaries and history

enum PlanProposalSummary {
    /// One line per change, for the card under the message and for the history sent back to the model.
    static func lines(_ proposal: PlanProposal, current: ExamPlanState?, calendar: Calendar = .current) -> [String] {
        var lines: [String] = []
        if let key = proposal.examDate {
            let new = DayKey.label(key, calendar: calendar)
            if let current {
                let old = DayKey.string(from: current.examDate, calendar: calendar)
                lines.append(old == key ? "수학 시험일 \(new) (변경 없음)" : "수학 시험일 \(DayKey.label(old, calendar: calendar)) → \(new)")
            } else {
                lines.append("수학 시험일 → \(new)")
            }
        }
        if let minutes = proposal.dailyBudgetMinutes {
            if let current, current.dailyBudgetMinutes != minutes {
                lines.append("하루 기본 수학 시간 \(current.dailyBudgetMinutes)분 → \(minutes)분")
            } else {
                lines.append("하루 기본 수학 시간 \(minutes)분")
            }
        }
        if proposal.scheduleNotesChanged {
            let text = proposal.scheduleNotes ?? ""
            lines.append(text.isEmpty ? "시간표 메모 지우기" : "시간표 메모: \(CurriculumTelemetry.clip(text.replacingOccurrences(of: "\n", with: " / "), 60))")
        }
        if let days = proposal.scheduleDays {
            if days.isEmpty {
                lines.append("날짜별 일정 지우기")
            } else {
                let range = days.count == 1
                    ? DayKey.label(days[0].date, calendar: calendar)
                    : "\(DayKey.label(days[0].date, calendar: calendar))~\(DayKey.label(days[days.count - 1].date, calendar: calendar))"
                lines.append("날짜별 일정 \(days.count)일 (\(range))" + (proposal.replaceSchedule ? " · 전체 교체" : ""))
            }
        }
        if let patch = proposal.planPatch, !proposal.planFields.isEmpty {
            for field in proposal.planFields {
                switch field {
                case .headline: lines.append("헤드라인: \(patch.headline)")
                case .diagnosis: lines.append("진단·약점 \(patch.weaknesses.count)개")
                case .phases: lines.append("로드맵 \(patch.phases.count)단계")
                case .todayQueue: lines.append("오늘 큐 \(patch.todayQueue.count)개 · 총 \(patch.totalMinutes)분")
                case .skips: lines.append("스킵 권고 \(patch.skips.count)개")
                }
            }
        }
        return lines
    }
}

enum CurriculumChatContext {
    static let historyMessageLimit = 16
    static let historyCharLimit = 16_000

    /// The recent turns as plain text, oldest first, starting with a user turn and alternating roles. Failed calls
    /// are skipped; proposals become one summary line; photos are only mentioned (never re-sent).
    static func turns(_ messages: [ChatEntry]) -> [(role: ChatEntry.Role, text: String)] {
        var collected: [(role: ChatEntry.Role, text: String)] = []
        var total = 0
        for entry in messages.reversed() where !entry.isError {
            guard collected.count < historyMessageLimit else { break }
            let text = turnText(entry)
            if total + text.count > historyCharLimit && !collected.isEmpty { break }
            total += text.count
            collected.append((entry.role, text))
        }
        collected.reverse()
        while let first = collected.first, first.role != .user {
            collected.removeFirst()
        }
        var merged: [(role: ChatEntry.Role, text: String)] = []
        for turn in collected {
            if let last = merged.last, last.role == turn.role {
                merged[merged.count - 1].text = last.text + "\n\n" + turn.text
            } else {
                merged.append(turn)
            }
        }
        return merged
    }

    static func turnText(_ entry: ChatEntry) -> String {
        var text = entry.text
        switch entry.role {
        case .user:
            if !entry.imagePaths.isEmpty {
                text += (text.isEmpty ? "" : "\n") + "[사진 \(entry.imagePaths.count)장 첨부]"
            }
        case .assistant:
            if entry.truncated { text += "\n(이 답은 길이 제한으로 잘렸음)" }
            if let proposal = entry.proposal {
                let summary = PlanProposalSummary.lines(proposal, current: nil).joined(separator: "; ")
                let state = entry.appliedAtEpoch != nil ? "학생이 적용함" : "아직 적용 안 함"
                text += "\n[플랜 제안 — \(state)] \(summary)"
            } else if let error = entry.proposalError {
                text += "\n[플랜 제안 실패: \(error)]"
            }
        }
        return text.isEmpty ? "(빈 메시지)" : text
    }
}
