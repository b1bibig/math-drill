import Foundation

var failures = 0
var passes = 0

func check(_ condition: Bool, _ message: String, line: UInt = #line) {
    if condition {
        passes += 1
    } else {
        failures += 1
        print("FAIL [\(line)] \(message)")
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: UInt = #line) {
    if actual == expected {
        passes += 1
    } else {
        failures += 1
        print("FAIL [\(line)] \(message)\n  expected: \(expected)\n  actual:   \(actual)")
    }
}

func decodeUpdate(_ json: String) -> RawPlanUpdate? {
    try? PlanUpdateParser.decode(json)
}

// MARK: - Fixtures (today = 2026-12-01 Tue, math exam 2026-12-18 Fri)

let calendar = Calendar.current
let today = DayKey.date(from: "2026-12-01")!.addingTimeInterval(10 * 3600)
let examDate = DayKey.date(from: "2026-12-18")!
let honeyID = UUID()
let drillID = UUID()

func makeTelemetry(now: Date = today,
                   budget: Int = 120,
                   schedule: DailySchedule? = nil) -> CurriculumTelemetry {
    let honey = CurriculumTelemetry.Book(alias: "B1", bookID: honeyID, title: "학교 허니팟", role: .honeypot,
                                         roleIsSet: true, pageCount: 40, hasTOC: false,
                                         scopeRanges: [0...19], targetSeconds: 90)
    var drill = CurriculumTelemetry.Book(alias: "B2", bookID: drillID, title: "쎈 공통수학2", role: .drill,
                                         roleIsSet: true, pageCount: 200, hasTOC: false,
                                         scopeRanges: [0...99], targetSeconds: nil)
    drill.untouchedInScope = Array(10...99)
    drill.minutesPerPage = 10
    var telemetry = CurriculumTelemetry(now: now,
                                        planTitle: "2학기 기말",
                                        examDate: examDate,
                                        dDay: 17,
                                        dailyBudgetMinutes: CurriculumTelemetry.effectiveBudget(base: budget,
                                                                                                schedule: schedule,
                                                                                                now: now),
                                        notes: "",
                                        examProfileSummary: nil,
                                        scopeIsActive: true,
                                        books: [honey, drill],
                                        recentErrors: [],
                                        review: CurriculumTelemetry.ReviewSummary(),
                                        activity: CurriculumTelemetry.Activity(),
                                        previousPlanLine: nil)
    telemetry.baseBudgetMinutes = budget
    telemetry.dailySchedule = schedule
    return telemetry
}

func makeQueueItem(_ id: String, minutes: Int = 30) -> CurriculumPlan.QueueItem {
    CurriculumPlan.QueueItem(id: id, kind: .pages, bookID: drillID, startIndex: 10, endIndex: 11,
                             numberLabel: nil, targetMinutes: minutes, goal: "g", reason: "r")
}

func makePlan(createdAt: Date, queue: [CurriculumPlan.QueueItem]) -> CurriculumPlan {
    CurriculumPlan(source: "ai", createdAtEpoch: createdAt.timeIntervalSince1970, model: "old-model",
                   headline: "기존 헤드라인", diagnosis: "기존 진단",
                   weaknesses: [CurriculumPlan.Weakness(unit: "삼각함수", evidence: "e", action: "a")],
                   phases: [CurriculumPlan.Phase(name: "기존 단계", fromDday: 17, toDday: 10, focus: "f")],
                   todayQueue: queue, skips: [], notes: ["기존 메모"])
}

func makeState(latestPlan: CurriculumPlan?, schedule: DailySchedule? = nil) -> ExamPlanState {
    ExamPlanState(examDate: examDate, dailyBudgetMinutes: 120, scheduleNotes: "기존 메모",
                  dailySchedule: schedule, latestPlan: latestPlan)
}

func day(_ date: String, _ minutes: Int, label: String = "", tasks: [String] = []) -> DailySchedule.Day {
    DailySchedule.Day(date: date, label: label, budgetMinutes: minutes, focus: "", tasks: tasks)
}

// MARK: - DayKey

do {
    checkEqual(DayKey.string(from: today), "2026-12-01", "day key of today")
    check(DayKey.date(from: "2026-02-30") == nil, "impossible date is rejected")
    check(DayKey.date(from: "2026-12") == nil, "partial key is rejected")
    checkEqual(DayKey.parse("2026-12-14", today: today), "2026-12-14", "iso date")
    checkEqual(DayKey.parse("2026.12.14", today: today), "2026-12-14", "dotted date")
    checkEqual(DayKey.parse("2026년 12월 14일", today: today), "2026-12-14", "korean date")
    checkEqual(DayKey.parse("12/14(월)", today: today), "2026-12-14", "month/day infers this year")
    checkEqual(DayKey.parse("1/5", today: today), "2027-01-05", "month/day long past rolls to next year")
    check(DayKey.parse("다음 주", today: today) == nil, "text without digits is unreadable")
    check(DayKey.parse("13/40", today: today) == nil, "invalid month/day is unreadable")
    checkEqual(DayKey.label("2026-12-14"), "12/14(월)", "label with weekday (Mon)")
    checkEqual(DayKey.label("2026-12-18"), "12/18(금)", "label with weekday (Fri)")
}

// MARK: - <plan_update> split

do {
    let (display, payload) = PlanUpdateParser.split("그냥 질문에 대한 답입니다.")
    checkEqual(display, "그냥 질문에 대한 답입니다.", "plain text untouched")
    checkEqual(payload, .none, "no block")
}

do {
    let text = "좋아요, 이렇게 바꿔요.\n<plan_update>{\"daily_budget_minutes\": 90}</plan_update>"
    let (display, payload) = PlanUpdateParser.split(text)
    checkEqual(display, "좋아요, 이렇게 바꿔요.", "block removed from display")
    checkEqual(payload, .json("{\"daily_budget_minutes\": 90}"), "json extracted")
}

do {
    let text = "A <plan_update>{\"a\":1}</plan_update> B <PLAN_UPDATE>{\"b\":2}</Plan_Update> C"
    let (display, payload) = PlanUpdateParser.split(text)
    checkEqual(payload, .json("{\"b\":2}"), "last block wins, tags case-insensitive")
    check(!display.contains("{") && display.contains("A") && display.contains("C"), "all blocks stripped: \(display)")
}

do {
    let (display, payload) = PlanUpdateParser.split("설명\n<plan_update>{\"plan\": {\"today_queue\": [")
    checkEqual(payload, .truncated, "open tag without close is truncated")
    checkEqual(display, "설명", "display keeps text before the cut block")
}

// MARK: - Presence (key absent vs empty)

do {
    let raw = decodeUpdate("{\"plan\": {\"phases\": [{\"name\":\"마무리\"}]}}")
    checkEqual(raw?.plan?.fields, [.phases], "only phases present")
    check(raw?.dailyBudgetMinutes == nil && raw?.examDate == nil, "absent top-level keys stay nil")
    check(raw?.hasScheduleNotes == false, "absent schedule_notes")
}

do {
    let raw = decodeUpdate("{\"plan\": {\"today_queue\": []}, \"schedule_notes\": \"\"}")
    checkEqual(raw?.plan?.fields, [.todayQueue], "empty array still counts as present")
    check(raw?.hasScheduleNotes == true, "empty schedule_notes is present (clear)")
}

do {
    let raw = decodeUpdate("{\"schedule_notes\": null, \"plan\": {\"headline\": null}}")
    check(raw?.hasScheduleNotes == false, "null schedule_notes counts as absent")
    checkEqual(raw?.plan?.fields, [], "null plan key counts as absent")
}

do {
    let raw = decodeUpdate("""
    ```json
    {"plan": {"daily_schedule": [{"date": "2026-12-02", "budget_minutes": 60}]}}
    ```
    """)
    checkEqual(raw?.dailySchedule?.count, 1, "daily_schedule inside plan is lifted (and fences tolerated)")
    checkEqual(raw?.plan?.fields, [], "daily_schedule is not a plan field")
}

// MARK: - Builder: aliases, plan validation, today's budget

do {
    let raw = decodeUpdate("""
    {"plan": {"today_queue": [
      {"id":"q1","book":"B2","kind":"pages","start_page":12,"end_page":13,"target_minutes":20,"goal":"g","reason":"r"},
      {"id":"q2","book":"B9","kind":"pages","start_page":1,"target_minutes":20},
      {"id":"q3","book":"b1","kind":"pages","start_page":30,"target_minutes":20}
    ]}}
    """)!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(), currentExamDate: examDate,
                                             model: "sonnet", variantsEnabled: true)
    let queue = proposal.planPatch?.todayQueue ?? []
    checkEqual(queue.count, 1, "unknown alias and out-of-scope page dropped")
    checkEqual(queue.first?.bookID, drillID, "alias B2 resolved to the real book id")
    checkEqual(queue.first?.startIndex, 11, "1-based page 12 → index 11")
    checkEqual(proposal.planFields, [.todayQueue], "only the queue is patched")
    check(proposal.notes.contains { $0.contains("2번 항목") && $0.contains("3번 항목") }, "dropped items are noted: \(proposal.notes)")
    checkEqual(proposal.dayKey, "2026-12-01", "proposal remembers its day")
    check(!proposal.isEmpty, "not empty")
}

do {
    // Today's schedule entry (40 min) caps the queue even though the default budget is 120.
    let raw = decodeUpdate("""
    {"daily_budget_minutes": 150,
     "daily_schedule": [{"date":"2026-12-01","budget_minutes":40,"focus":"B1 노힌트"}],
     "plan": {"today_queue": [
      {"book":"B2","kind":"pages","start_page":12,"target_minutes":30},
      {"book":"B2","kind":"pages","start_page":14,"target_minutes":30},
      {"book":"B2","kind":"pages","start_page":16,"target_minutes":30}
    ]}}
    """)!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(), currentExamDate: examDate,
                                             model: nil, variantsEnabled: true)
    checkEqual(proposal.planPatch?.todayQueue.count, 1, "queue cut at today's 40-minute budget (×1.3 slack)")
    checkEqual(PlanProposalBuilder.todayBudget(proposal: proposal, telemetry: makeTelemetry(), todayKey: "2026-12-01"),
               40, "today's schedule entry wins over daily_budget_minutes")
    checkEqual(proposal.dailyBudgetMinutes, 150, "default budget still updated")
}

do {
    // The stored schedule already has today (50 min); a new default budget alone does not override it.
    let stored = DailySchedule(days: [day("2026-12-01", 50)])
    let telemetry = makeTelemetry(schedule: stored)
    checkEqual(telemetry.dailyBudgetMinutes, 50, "telemetry uses today's stored entry")
    let raw = decodeUpdate("{\"daily_budget_minutes\": 200}")!
    let proposal = PlanProposalBuilder.build(raw, telemetry: telemetry, currentExamDate: examDate, model: nil,
                                             variantsEnabled: true)
    checkEqual(PlanProposalBuilder.todayBudget(proposal: proposal, telemetry: telemetry, todayKey: "2026-12-01"),
               50, "stored today entry kept")
    let noEntry = makeTelemetry()
    let proposal2 = PlanProposalBuilder.build(raw, telemetry: noEntry, currentExamDate: examDate, model: nil,
                                              variantsEnabled: true)
    checkEqual(PlanProposalBuilder.todayBudget(proposal: proposal2, telemetry: noEntry, todayKey: "2026-12-01"),
               200, "without a today entry the new default applies")
}

do {
    let raw = decodeUpdate("{\"exam_date\": \"2026-11-20\", \"daily_budget_minutes\": 5}")!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(), currentExamDate: examDate, model: nil,
                                             variantsEnabled: true)
    check(proposal.examDate == nil, "past exam date ignored")
    checkEqual(proposal.dailyBudgetMinutes, 20, "budget clamped to 20")
    checkEqual(proposal.notes.count, 2, "both changes noted: \(proposal.notes)")

    let bad = PlanProposalBuilder.build(decodeUpdate("{\"exam_date\": \"언젠가\"}")!, telemetry: makeTelemetry(),
                                        currentExamDate: examDate, model: nil, variantsEnabled: true)
    check(bad.isEmpty, "unreadable exam date alone makes an empty proposal")
    check(bad.notes.first?.contains("언젠가") == true, "unreadable date noted")

    let moved = PlanProposalBuilder.build(decodeUpdate("{\"exam_date\": \"12/14\"}")!, telemetry: makeTelemetry(),
                                          currentExamDate: examDate, model: nil, variantsEnabled: true)
    checkEqual(moved.examDate, "2026-12-14", "lenient exam date")
}

do {
    check(PlanProposalBuilder.build(decodeUpdate("{}")!, telemetry: makeTelemetry(), currentExamDate: examDate,
                                    model: nil, variantsEnabled: true).isEmpty, "{} is empty")
    check(PlanProposalBuilder.build(decodeUpdate("{\"plan\": {}}")!, telemetry: makeTelemetry(),
                                    currentExamDate: examDate, model: nil, variantsEnabled: true).isEmpty,
          "empty plan object is empty")
    let cleared = PlanProposalBuilder.build(decodeUpdate("{\"daily_schedule\": [], \"replace_schedule\": true}")!,
                                            telemetry: makeTelemetry(), currentExamDate: examDate, model: nil,
                                            variantsEnabled: true)
    checkEqual(cleared.scheduleDays, [], "replace with [] clears the schedule")
    let noop = PlanProposalBuilder.build(decodeUpdate("{\"daily_schedule\": []}")!, telemetry: makeTelemetry(),
                                         currentExamDate: examDate, model: nil, variantsEnabled: true)
    check(noop.scheduleDays == nil && noop.isEmpty, "[] without replace changes nothing")
}

// MARK: - Daily schedule validation

do {
    let raw = decodeUpdate("""
    {"daily_schedule": [
      {"date":"2026-12-03","label":"국어 시험 전날","budget_minutes":30,"focus":"B1 복습","tasks":["B1 p.12-15 노힌트","복습 전부"]},
      {"date":"2026-11-30","budget_minutes":60},
      {"date":"2026-12-25","budget_minutes":60},
      {"date":"모레","budget_minutes":60},
      {"date":"12/2","tasks":[{"book":"B2","start_page":20,"end_page":24,"text":"약점 단원","minutes":40}]},
      {"date":"2026-12-03","label":"덮어씀","budget_minutes":999,"tasks":["a","b","c","d","e","f","g","h","i","j"]}
    ]}
    """)!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(budget: 100), currentExamDate: examDate,
                                             model: nil, variantsEnabled: true)
    let days = proposal.scheduleDays ?? []
    checkEqual(days.map(\.date), ["2026-12-02", "2026-12-03"], "past, after-exam, unreadable dropped; sorted")
    checkEqual(days.first?.budgetMinutes, 100, "missing budget falls back to the default")
    check(days.first?.tasks.first?.contains("「쎈 공통수학2」") == true, "task object flattened with title: \(days.first?.tasks ?? [])")
    check(days.first?.tasks.first?.contains("p.20–24") == true, "task pages kept")
    check(days.first?.tasks.first?.contains("40분") == true, "task minutes kept")
    checkEqual(days.last?.label, "덮어씀", "duplicate date: last wins")
    checkEqual(days.last?.budgetMinutes, 720, "budget clamped to 720")
    checkEqual(days.last?.tasks.count, PlanProposalBuilder.maxTasksPerDay, "tasks capped")
    check(proposal.notes.contains { $0.contains("읽지 못한") }, "unreadable noted")
    check(proposal.notes.contains { $0.contains("지난 날짜") }, "past noted")
    check(proposal.notes.contains { $0.contains("시험일 뒤") }, "after exam noted")
    check(proposal.notes.contains { $0.contains("겹친") }, "duplicate noted")
}

do {
    let resolved = PlanProposalBuilder.resolveAliases("B1 p.12와 B2 p.3, AB1은 그대로, B12도 그대로", telemetry: makeTelemetry())
    check(resolved.hasPrefix("「학교 허니팟」 p.12와 「쎈 공통수학2」 p.3"), "aliases replaced: \(resolved)")
    check(resolved.contains("AB1") && resolved.contains("B12"), "non-alias tokens untouched: \(resolved)")
}

do {
    // The exam date proposed in the same update bounds the schedule.
    let raw = decodeUpdate("""
    {"exam_date":"2026-12-14","daily_schedule":[{"date":"2026-12-13","budget_minutes":90},{"date":"2026-12-16","budget_minutes":90}]}
    """)!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(), currentExamDate: examDate, model: nil,
                                             variantsEnabled: true)
    checkEqual(proposal.scheduleDays?.map(\.date), ["2026-12-13"], "days after the new exam date dropped")
}

// MARK: - Applying (partial merge)

do {
    let current = makePlan(createdAt: today.addingTimeInterval(-3600), queue: [makeQueueItem("q1"), makeQueueItem("q2")])
    let raw = decodeUpdate("{\"plan\": {\"phases\": [{\"name\":\"새 단계\",\"from_dday\":17,\"to_dday\":1,\"focus\":\"허니팟\"}]}}")!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(), currentExamDate: examDate,
                                             model: "coach", variantsEnabled: true)
    let fallback = LocalQueueBuilder.build(from: makeTelemetry())
    let result = PlanProposalApplier.apply(proposal, to: makeState(latestPlan: current), fallbackPlan: fallback, now: today)
    let merged = result.state.latestPlan
    check(result.planChanged, "plan changed")
    checkEqual(merged?.todayQueue.map(\.id), ["q1", "q2"], "absent today_queue keeps the current queue")
    checkEqual(merged?.phases.map(\.name), ["새 단계"], "phases replaced")
    checkEqual(merged?.headline, "기존 헤드라인", "absent headline kept")
    checkEqual(merged?.weaknesses.count, 1, "absent diagnosis keeps weaknesses")
    check(result.queueIsFresh, "today's base queue stays fresh")
    checkEqual(merged?.model, "coach", "model updated")
    check(merged?.notes.contains("기존 메모") == true, "queue notes kept when queue untouched")
    check(merged?.notes.last?.hasPrefix(PlanProposalApplier.appliedNotePrefix) == true, "applied note added")
    checkEqual(result.state.scheduleNotes, "기존 메모", "untouched schedule notes kept")
    checkEqual(result.state.dailyBudgetMinutes, 120, "untouched budget kept")
}

do {
    let current = makePlan(createdAt: today, queue: [makeQueueItem("q1")])
    let raw = decodeUpdate("{\"plan\": {\"today_queue\": []}, \"schedule_notes\": \"  \"}")!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(), currentExamDate: examDate, model: nil,
                                             variantsEnabled: true)
    let fallback = LocalQueueBuilder.build(from: makeTelemetry())
    let result = PlanProposalApplier.apply(proposal, to: makeState(latestPlan: current), fallbackPlan: fallback, now: today)
    check(result.state.latestPlan?.todayQueue.contains { $0.id == "q1" } == false, "present [] replaces the queue")
    check(result.state.latestPlan?.todayQueue.isEmpty == false, "replaced by the app's fallback queue")
    check(result.state.scheduleNotes == nil, "blank schedule notes clear the memo")
}

do {
    // Yesterday's proposal: its today_queue must not land on today.
    let yesterday = today.addingTimeInterval(-86400)
    let raw = decodeUpdate("""
    {"plan": {"headline": "새 헤드라인", "today_queue": [{"book":"B2","kind":"pages","start_page":12,"target_minutes":20}]}}
    """)!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(now: yesterday), currentExamDate: examDate,
                                             model: nil, variantsEnabled: true)
    let current = makePlan(createdAt: yesterday, queue: [makeQueueItem("old")])
    let result = PlanProposalApplier.apply(proposal, to: makeState(latestPlan: current),
                                           fallbackPlan: LocalQueueBuilder.build(from: makeTelemetry()), now: today)
    checkEqual(result.state.latestPlan?.todayQueue.map(\.id), ["old"], "stale queue not applied")
    checkEqual(result.state.latestPlan?.headline, "새 헤드라인", "other fields still applied")
    check(!result.queueIsFresh, "yesterday's base queue is not fresh")
    checkEqual(result.state.latestPlan?.createdAtEpoch, current.createdAtEpoch, "stale base keeps its date")
    check(!result.notes.isEmpty, "skipped queue noted")
}

do {
    let current = DailySchedule(days: [day("2026-11-30", 60), day("2026-12-02", 60, label: "옛"), day("2026-12-03", 60)])
    let raw = decodeUpdate("""
    {"daily_schedule": [{"date":"2026-12-03","label":"새","budget_minutes":30},{"date":"2026-12-04","budget_minutes":0}]}
    """)!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(), currentExamDate: examDate, model: nil,
                                             variantsEnabled: true)
    let result = PlanProposalApplier.apply(proposal, to: makeState(latestPlan: nil, schedule: current),
                                           fallbackPlan: LocalQueueBuilder.build(from: makeTelemetry()), now: today)
    let days = result.state.dailySchedule?.days ?? []
    checkEqual(days.map(\.date), ["2026-12-02", "2026-12-03", "2026-12-04"], "upsert by date, past pruned")
    checkEqual(days.map(\.label), ["옛", "새", ""], "same date overwritten, others kept")
    checkEqual(days.last?.budgetMinutes, 0, "0-minute day allowed in the schedule")
    check(!result.planChanged, "schedule-only proposal leaves the plan alone")
    check(result.state.latestPlan == nil, "no plan created")

    let replace = PlanProposalBuilder.build(decodeUpdate("""
    {"replace_schedule": true, "exam_date": "2026-12-03", "daily_schedule": [{"date":"2026-12-02","budget_minutes":45}]}
    """)!, telemetry: makeTelemetry(), currentExamDate: examDate, model: nil, variantsEnabled: true)
    let replaced = PlanProposalApplier.apply(replace, to: makeState(latestPlan: nil, schedule: current),
                                             fallbackPlan: LocalQueueBuilder.build(from: makeTelemetry()), now: today)
    checkEqual(replaced.state.dailySchedule?.days.map(\.date), ["2026-12-02"], "replace_schedule drops the rest")
    checkEqual(DayKey.string(from: replaced.state.examDate), "2026-12-03", "exam date applied")
}

do {
    // Moving the exam earlier prunes stored days after it even without new days.
    let current = DailySchedule(days: [day("2026-12-02", 60), day("2026-12-10", 60)])
    let proposal = PlanProposalBuilder.build(decodeUpdate("{\"exam_date\": \"2026-12-05\"}")!, telemetry: makeTelemetry(),
                                             currentExamDate: examDate, model: nil, variantsEnabled: true)
    let result = PlanProposalApplier.apply(proposal, to: makeState(latestPlan: nil, schedule: current),
                                           fallbackPlan: LocalQueueBuilder.build(from: makeTelemetry()), now: today)
    checkEqual(result.state.dailySchedule?.days.map(\.date), ["2026-12-02"], "days after the moved exam pruned")
}

do {
    // No current plan: the local queue is the base.
    let raw = decodeUpdate("{\"plan\": {\"headline\": \"코치 플랜\"}}")!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(), currentExamDate: examDate, model: nil,
                                             variantsEnabled: true)
    let fallback = LocalQueueBuilder.build(from: makeTelemetry())
    let result = PlanProposalApplier.apply(proposal, to: makeState(latestPlan: nil), fallbackPlan: fallback, now: today)
    checkEqual(result.state.latestPlan?.todayQueue, fallback.todayQueue, "fallback queue used as base")
    checkEqual(result.state.latestPlan?.source, "ai", "applied plan is marked ai")
    checkEqual(result.state.latestPlan?.headline, "코치 플랜", "headline applied")
}

// MARK: - Summary

do {
    let raw = decodeUpdate("""
    {"exam_date":"2026-12-14","daily_budget_minutes":90,"schedule_notes":"12/14(월) 국어",
     "daily_schedule":[{"date":"2026-12-02","budget_minutes":60},{"date":"2026-12-03","budget_minutes":60}],
     "plan":{"phases":[{"name":"x"}]}}
    """)!
    let proposal = PlanProposalBuilder.build(raw, telemetry: makeTelemetry(), currentExamDate: examDate, model: nil,
                                             variantsEnabled: true)
    let lines = PlanProposalSummary.lines(proposal, current: makeState(latestPlan: nil))
    check(lines.contains { $0.contains("12/18(금)") && $0.contains("12/14(월)") }, "exam date before → after: \(lines)")
    check(lines.contains { $0.contains("120분") && $0.contains("90분") }, "budget before → after: \(lines)")
    check(lines.contains { $0.contains("12/2") && $0.contains("12/3") }, "schedule range: \(lines)")
    check(lines.contains { $0.contains("로드맵") }, "plan part listed: \(lines)")
}

// MARK: - History sent to the model

do {
    var proposalEntry = ChatEntry(role: .assistant, text: "제안", createdAtEpoch: 3)
    proposalEntry.proposal = PlanProposalBuilder.build(decodeUpdate("{\"daily_budget_minutes\": 90}")!,
                                                       telemetry: makeTelemetry(), currentExamDate: examDate,
                                                       model: nil, variantsEnabled: true)
    var failed = ChatEntry(role: .assistant, text: "HTTP 500", createdAtEpoch: 5)
    failed.isError = true
    let messages = [
        ChatEntry(role: .assistant, text: "고아 답", createdAtEpoch: 0),
        ChatEntry(role: .user, text: "시간표야", imagePaths: ["CurriculumChat/x/a.jpg", "CurriculumChat/x/b.jpg"], createdAtEpoch: 1),
        proposalEntry,
        ChatEntry(role: .user, text: "첫 질문", createdAtEpoch: 4),
        failed,
        ChatEntry(role: .user, text: "다시 물어봄", createdAtEpoch: 6)
    ]
    let turns = CurriculumChatContext.turns(messages)
    checkEqual(turns.map(\.role), [.user, .assistant, .user], "leading assistant dropped, errors skipped, users merged")
    check(turns[0].text.contains("사진 2장"), "photos mentioned as text only: \(turns[0].text)")
    check(turns[1].text.contains("아직 적용 안 함"), "proposal summarized with its state: \(turns[1].text)")
    check(turns[2].text.contains("첫 질문") && turns[2].text.contains("다시 물어봄"), "consecutive user turns merged")

    let many = (0..<40).map { ChatEntry(role: $0 % 2 == 0 ? .user : .assistant, text: "m\($0)", createdAtEpoch: Double($0)) }
    let limited = CurriculumChatContext.turns(many)
    check(limited.count <= CurriculumChatContext.historyMessageLimit, "message limit")
    checkEqual(limited.last?.text, "m39", "newest kept")
    checkEqual(limited.first?.role, .user, "starts with the user")

    let long = (0..<10).map { ChatEntry(role: $0 % 2 == 0 ? .user : .assistant,
                                        text: String(repeating: "가", count: 5000), createdAtEpoch: Double($0)) }
    let capped = CurriculumChatContext.turns(long)
    check(capped.reduce(0) { $0 + $1.text.count } <= CurriculumChatContext.historyCharLimit + 5000, "char cap")
    check(!capped.isEmpty, "at least the newest turn survives the cap")
}

do {
    let turns: [(role: ChatEntry.Role, text: String)] = [(.user, "이전 사진 턴"), (.assistant, "답"), (.user, "이번 턴")]
    let built = CurriculumChatPrompt.messages(system: "SYS", turns: turns, images: [Data([1, 2, 3])], instruction: "[재요청]")
    checkEqual(built.count, 4, "system + 3 turns")
    func jpegCount(_ message: ChatMessage) -> Int {
        message.parts.filter { if case .jpeg = $0 { return true } else { return false } }.count
    }
    checkEqual(jpegCount(built[1]), 0, "earlier turns carry no images")
    checkEqual(jpegCount(built[3]), 1, "images only on the newest user turn")
    checkEqual(built[2].role, .assistant, "assistant role kept")
    check(built[3].parts.contains { if case .text(let t) = $0 { return t == "[재요청]" } else { return false } },
          "retry instruction appended to the last turn")
}

// MARK: - Reply handling

do {
    let text = "오늘은 60분만.\n<plan_update>{\"daily_schedule\":[{\"date\":\"2026-12-01\",\"budget_minutes\":60}]}</plan_update>"
    let chat = ChatResult(text: text, model: "claude-sonnet", usage: nil, latencySeconds: 1, finishReason: "stop")
    let entry = CurriculumChatService.makeReply(chat, telemetry: makeTelemetry(), currentExamDate: examDate,
                                                variantsEnabled: true, now: today)
    checkEqual(entry.text, "오늘은 60분만.", "block stripped from the bubble")
    checkEqual(entry.proposal?.scheduleDays?.first?.budgetMinutes, 60, "proposal validated on receipt")
    check(entry.proposalError == nil && !entry.truncated, "clean reply")
    checkEqual(entry.model, "claude-sonnet", "model recorded")

    let cut = CurriculumChatService.makeReply(ChatResult(text: "설명 <plan_update>{\"plan\":", model: "m", usage: nil,
                                                         latencySeconds: 1, finishReason: "length"),
                                              telemetry: makeTelemetry(), currentExamDate: examDate,
                                              variantsEnabled: true, now: today)
    check(cut.truncated && cut.proposal == nil && cut.proposalError != nil, "cut block → truncated + error")

    let bad = CurriculumChatService.makeReply(ChatResult(text: "<plan_update>not json</plan_update>", model: "m",
                                                         usage: nil, latencySeconds: 1, finishReason: "stop"),
                                              telemetry: makeTelemetry(), currentExamDate: examDate,
                                              variantsEnabled: true, now: today)
    check(bad.proposal == nil && bad.proposalError != nil, "unparseable block → error, no proposal")
    check(!bad.text.isEmpty, "bubble never empty")

    let plain = CurriculumChatService.makeReply(ChatResult(text: "그냥 답", model: "m", usage: nil, latencySeconds: 1,
                                                           finishReason: "length"),
                                                telemetry: makeTelemetry(), currentExamDate: examDate,
                                                variantsEnabled: true, now: today)
    check(plain.truncated && plain.proposalError == nil, "finish_reason length marks truncation")
}

// MARK: - Telemetry with a schedule

do {
    let schedule = DailySchedule(days: [day("2026-12-01", 0, label: "국어 시험"), day("2026-12-02", 90, tasks: ["B1 p.1-3"])])
    checkEqual(CurriculumTelemetry.effectiveBudget(base: 120, schedule: schedule, now: today),
               CurriculumTelemetry.minimumDayBudget, "0-minute day still gets the minimum queue budget")
    checkEqual(CurriculumTelemetry.effectiveBudget(base: 120, schedule: nil, now: today), 120, "no schedule → base")
    var telemetry = makeTelemetry(schedule: schedule)
    telemetry.scheduleNotes = "12/1 국어"
    let prompt = telemetry.promptText()
    check(prompt.contains("[날짜별 수학 일정"), "schedule in the planner prompt")
    check(prompt.contains("★ 12/1(화)"), "today starred: \(prompt)")
    check(prompt.contains("[시간표·제약 메모] 12/1 국어"), "schedule notes in the prompt")
    check(prompt.contains("기본 하루 120분"), "base budget shown next to today's")
    let state = CurriculumChatPrompt.stateText(currentPlan: makePlan(createdAt: today, queue: [makeQueueItem("q1")]),
                                               telemetry: telemetry)
    check(state.contains("B2"), "current queue shown with aliases: \(state)")
}

// MARK: - Storage shapes

do {
    var entry = ChatEntry(role: .assistant, text: "t", createdAtEpoch: 1)
    entry.proposal = PlanProposalBuilder.build(decodeUpdate("{\"daily_budget_minutes\": 90}")!, telemetry: makeTelemetry(),
                                               currentExamDate: examDate, model: nil, variantsEnabled: true)
    entry.appliedAtEpoch = 2
    let transcript = ChatTranscript(messages: [entry])
    let data = try! JSONEncoder().encode(transcript)
    let decoded = try? JSONDecoder().decode(ChatTranscript.self, from: data)
    checkEqual(decoded?.messages, transcript.messages, "transcript round-trips")

    let schedule = DailySchedule(days: [day("2026-12-02", 60)])
    checkEqual(DailySchedule.decode(schedule.jsonString), schedule, "schedule round-trips")
    check(DailySchedule.decode("{broken") == nil, "broken schedule reads as nil")

    let plan = ExamPlan(title: "t", examDate: examDate, dailyBudgetMinutes: 120)
    check(plan.scheduleNotes == nil && plan.dailyScheduleJSON == nil && plan.dailySchedule == nil, "new columns default to nil")
    plan.dailyScheduleJSON = schedule.jsonString
    checkEqual(plan.dailySchedule, schedule, "ExamPlan exposes the decoded schedule")

    checkEqual(APICallPurpose.curriculumChat.rawValue, "curriculumChat", "usage purpose raw value")
    checkEqual(APICallPurpose.curriculumChat.label, "커리 코치", "usage purpose label")
    check(CurriculumChatStore.folder(for: UUID()).hasPrefix("CurriculumChat/"), "chat folder under CurriculumChat/")
    check(CurriculumChatStore.newImagePath(for: honeyID) != CurriculumChatStore.newImagePath(for: honeyID), "image names unique")
}

// MARK: - Existing validator behaviour unchanged

do {
    let reply = RawPlanReply.empty
    let fallback = LocalQueueBuilder.build(from: makeTelemetry())
    let plan = CurriculumPlanValidator.validate(reply, telemetry: makeTelemetry(), model: nil, variantsEnabled: true,
                                                fallback: fallback)
    checkEqual(plan.todayQueue, fallback.todayQueue, "empty reply still falls back to the local queue")
}

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
