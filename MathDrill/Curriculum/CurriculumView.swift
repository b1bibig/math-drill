import SwiftUI
import SwiftData

/// The 커리 tab (v1.1): exam D-day, today's queue (AI plan, or the local rule-based queue until one exists),
/// weaknesses, skip advice and the roadmap. Queue items open the PDF page or the review directly, and their
/// completion is read back from page work / review records — nothing is ticked by hand.
struct CurriculumView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ExamPlan.updatedAt, order: .reverse) private var plans: [ExamPlan]
    @Query(sort: \StudyBook.createdAt) private var books: [StudyBook]

    @State private var editorTarget: EditorTarget?
    @State private var localPlan: CurriculumPlan?
    @State private var progress: [String: QueueProgress] = [:]
    @State private var reviewTargets: [String: ReviewItem] = [:]
    @State private var now = Date()

    private var service: CurriculumService { CurriculumService.shared }

    private enum EditorTarget: Identifiable {
        case new
        case edit(ExamPlan)

        var id: String {
            switch self {
            case .new: return "new"
            case .edit(let plan): return plan.id.uuidString
            }
        }

        var plan: ExamPlan? {
            if case .edit(let plan) = self { return plan }
            return nil
        }
    }

    private var activePlan: ExamPlan? {
        plans.first { $0.isActive }
    }

    private var aiPlan: CurriculumPlan? {
        activePlan?.latestPlan
    }

    /// The AI plan when there is one, else the local queue.
    private var shownPlan: CurriculumPlan? {
        aiPlan ?? localPlan
    }

    private var booksByID: [UUID: StudyBook] {
        Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var isPlanningActive: Bool {
        guard let activePlan else { return false }
        return service.planningPlanID == activePlan.id
    }

    var body: some View {
        let books = booksByID
        List {
            planSection
            if let plan = shownPlan {
                headlineSection(plan)
                if !plan.weaknesses.isEmpty {
                    weaknessSection(plan)
                }
                queueSection(plan, books: books)
                if let activePlan {
                    dailyScheduleSection(activePlan)
                }
                if !plan.skips.isEmpty {
                    skipSection(plan, books: books)
                }
                if !plan.phases.isEmpty {
                    roadmapSection(plan)
                }
                if !plan.notes.isEmpty {
                    Section("참고") {
                        ForEach(plan.notes, id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("커리")
        .toolbar { toolbarContent }
        .sheet(item: $editorTarget) { target in
            ExamPlanEditor(plan: target.plan)
        }
        .onAppear {
            refresh()
            if let activePlan {
                service.autoReplanIfNeeded(activePlan, context: modelContext)
            }
        }
        .onChange(of: activePlan?.id) { _, _ in
            refresh()
            if let activePlan {
                service.autoReplanIfNeeded(activePlan, context: modelContext)
            }
        }
        .onChange(of: activePlan?.lastPlannedAt) { _, _ in
            refresh()
        }
        .onChange(of: activePlan?.updatedAt) { _, _ in
            refresh()
        }
        .onChange(of: service.isPlanning) { _, planning in
            if !planning { refresh() }
        }
        .refreshable {
            refresh()
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let activePlan {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    CurriculumChatView(plan: activePlan)
                } label: {
                    Label("코치", systemImage: "bubble.left.and.text.bubble.right")
                }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if !plans.isEmpty {
                    Section("시험 계획") {
                        ForEach(plans) { plan in
                            Button {
                                ExamPlanStore.activate(plan, in: modelContext)
                            } label: {
                                if plan.isActive {
                                    Label("\(plan.title) · \(plan.dDayLabel)", systemImage: "checkmark")
                                } else {
                                    Text("\(plan.title) · \(plan.dDayLabel)")
                                }
                            }
                        }
                    }
                }
                Button {
                    editorTarget = .new
                } label: {
                    Label("새 시험 계획", systemImage: "plus")
                }
                if let activePlan {
                    Button {
                        editorTarget = .edit(activePlan)
                    } label: {
                        Label("현재 계획 편집", systemImage: "pencil")
                    }
                }
            } label: {
                Label("시험 계획", systemImage: "calendar")
            }
        }
    }

    // MARK: - Plan card

    @ViewBuilder
    private var planSection: some View {
        Section {
            if let plan = activePlan {
                Button {
                    editorTarget = .edit(plan)
                } label: {
                    ExamPlanCard(plan: plan, bookCount: plan.scope.books.count)
                }
                .buttonStyle(.plain)
                NavigationLink {
                    CurriculumChatView(plan: plan)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("수학 코치와 일정 조율", systemImage: "bubble.left.and.text.bubble.right")
                            .font(.callout.bold())
                        Text("시간표 사진을 보내거나 말로 조율하면 날짜별 수학 플랜을 짜 줍니다.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("시험 계획이 없습니다")
                        .font(.headline)
                    Text("시험 날짜, 하루 공부 시간, 시험 범위를 정하면 AI가 그날 할 일을 짭니다. 그 전까지는 아래 기본 큐를 보여 줍니다.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button {
                        editorTarget = .new
                    } label: {
                        Label("시험 계획 만들기", systemImage: "calendar.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Headline / re-plan

    private func headlineSection(_ plan: CurriculumPlan) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TagLabel(text: plan.isAI ? "AI 커리" : "기본 큐(규칙)", color: plan.isAI ? .accentColor : .secondary)
                    if plan.isAI, !isFromToday(plan) {
                        TagLabel(text: "\(plan.createdAt.formatted(.dateTime.month().day())) 계획", color: .orange)
                    }
                    Spacer()
                }
                Text(plan.headline)
                    .font(.title3.bold())
                if !plan.diagnosis.isEmpty {
                    Text(plan.diagnosis)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)

            replanRow
        }
    }

    @ViewBuilder
    private var replanRow: some View {
        if let activePlan {
            HStack(spacing: 12) {
                Button {
                    let plan = activePlan
                    Task {
                        await service.replan(plan, context: modelContext)
                    }
                } label: {
                    Label("커리 재계산", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(service.isPlanning || !CurriculumService.isConfigured)

                if isPlanningActive {
                    ProgressView()
                    Text("텔레메트리 분석 중… (최대 몇 분)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let last = activePlan.lastPlannedAt {
                    Text("마지막 계산 \(last.formatted(.dateTime.month().day().hour().minute()))"
                         + (activePlan.lastPlanModel.map { " · \($0)" } ?? ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if !CurriculumService.isConfigured {
                Text("설정에서 API 주소·키와 튜터(또는 정밀) 모델을 입력하면 AI 커리를 만들 수 있습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let name = CurriculumService.plannerModelName, activePlan.lastPlannedAt == nil, !isPlanningActive {
                Text("계산 모델: \(name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = activePlan.lastPlanError, !isPlanningActive {
                Label("마지막 재계산 실패: \(error)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
    }

    // MARK: - Weaknesses

    private func weaknessSection(_ plan: CurriculumPlan) -> some View {
        Section("약점 TOP \(plan.weaknesses.count)") {
            ForEach(Array(plan.weaknesses.enumerated()), id: \.offset) { index, weakness in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(index + 1). \(weakness.unit)")
                        .font(.headline)
                    if !weakness.evidence.isEmpty {
                        Text(weakness.evidence)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if !weakness.action.isEmpty {
                        Label(weakness.action, systemImage: "arrow.right.circle")
                            .font(.callout)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Today's queue

    private func queueSection(_ plan: CurriculumPlan, books: [UUID: StudyBook]) -> some View {
        let doneCount = plan.todayQueue.filter { progress[$0.id]?.isDone == true }.count
        return Section {
            if plan.todayQueue.isEmpty {
                Text("오늘 할 일이 없습니다. 시험 범위와 책 역할을 확인해 보세요.")
                    .foregroundStyle(.secondary)
            }
            ForEach(plan.todayQueue) { item in
                queueRow(item, books: books)
            }
        } header: {
            Text("오늘의 큐 · \(doneCount)/\(plan.todayQueue.count) 완료 · 총 \(ExamPlanEditor.budgetText(plan.totalMinutes))")
        } footer: {
            Text("완료 표시는 오늘 0시 이후의 필기·채점·복습 기록으로 자동으로 매겨집니다.")
        }
    }

    @ViewBuilder
    private func queueRow(_ item: CurriculumPlan.QueueItem, books: [UUID: StudyBook]) -> some View {
        let book = item.bookID.flatMap { books[$0] }
        let row = QueueRowView(item: item,
                               bookTitle: book?.title,
                               bookMissing: item.bookID != nil && book == nil,
                               progress: progress[item.id])
        switch item.kind {
        case .pages:
            if let book, let start = item.startIndex {
                NavigationLink {
                    PDFWorkbookView(book: book, startPageIndex: start)
                } label: {
                    row
                }
            } else {
                row
            }
        case .review:
            if let target = reviewTargets[item.id], let bookID = target.bookID, let reviewBook = books[bookID] {
                NavigationLink {
                    PDFWorkbookView(book: reviewBook, mode: .review(target))
                } label: {
                    row
                }
            } else {
                row
            }
        case .variant:
            if let book, let start = item.startIndex {
                NavigationLink {
                    VariantLaunchView(book: book, pageIndex: start, numberLabel: item.numberLabel)
                } label: {
                    row
                }
            } else {
                row
            }
        }
    }

    // MARK: - Date-by-date schedule

    @ViewBuilder
    private func dailyScheduleSection(_ examPlan: ExamPlan) -> some View {
        let todayKey = DayKey.string(from: now)
        let days = examPlan.dailySchedule?.days(from: todayKey) ?? []
        if !days.isEmpty {
            Section {
                ForEach(days) { day in
                    DailyPlanRow(day: day, isToday: day.date == todayKey)
                        .listRowBackground(day.date == todayKey ? Color.accentColor.opacity(0.12) : nil)
                }
            } header: {
                Text("날짜별 수학 플랜 · \(days.count)일")
            } footer: {
                Text("코치 대화에서 정한 일정입니다. 오늘 예산은 오늘 줄의 수학 시간을 따르고, 커리 재계산도 이 일정을 기준으로 합니다.")
            }
        }
    }

    // MARK: - Skips / roadmap

    private func skipSection(_ plan: CurriculumPlan, books: [UUID: StudyBook]) -> some View {
        Section("스킵·미루기 권고") {
            ForEach(plan.skips) { skip in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(books[skip.bookID]?.title ?? "삭제된 책") · \(PageRanges.label([skip.startIndex...skip.endIndex]))")
                        .font(.callout.bold())
                    if !skip.reason.isEmpty {
                        Text(skip.reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func roadmapSection(_ plan: CurriculumPlan) -> some View {
        Section("로드맵") {
            ForEach(plan.phases) { phase in
                HStack(alignment: .top, spacing: 12) {
                    Text(Self.phaseRange(phase))
                        .font(.caption.monospacedDigit().bold())
                        .frame(width: 92, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(phase.name)
                            .font(.callout.bold())
                        if !phase.focus.isEmpty {
                            Text(phase.focus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private static func phaseRange(_ phase: CurriculumPlan.Phase) -> String {
        switch (phase.fromDday, phase.toDday) {
        case let (from?, to?): return "D-\(from) ~ D-\(to)"
        case let (from?, nil): return "D-\(from) ~"
        case let (nil, to?): return "~ D-\(to)"
        default: return "–"
        }
    }

    // MARK: - Refresh

    private func isFromToday(_ plan: CurriculumPlan) -> Bool {
        plan.createdAt >= Calendar.current.startOfDay(for: now)
    }

    /// Rebuilds the local queue and the automatic completion marks. Runs on appear / after a re-plan,
    /// never inside `body`.
    private func refresh() {
        let current = Date()
        now = current
        let telemetry = CurriculumTelemetry.build(context: modelContext, plan: activePlan, now: current)
        localPlan = LocalQueueBuilder.build(from: telemetry)

        guard let plan = shownPlan else {
            progress = [:]
            reviewTargets = [:]
            return
        }
        let dayStart = Calendar.current.startOfDay(for: current)
        var marks: [String: QueueProgress] = [:]
        var targets: [String: ReviewItem] = [:]
        for item in plan.todayQueue {
            marks[item.id] = CurriculumProgress.evaluate(item, dayStart: dayStart, now: current, context: modelContext)
            if item.kind == .review,
               let target = CurriculumProgress.firstDueReview(bookID: item.bookID, now: current, context: modelContext) {
                targets[item.id] = target
            }
        }
        progress = marks
        reviewTargets = targets
    }
}

// MARK: - Rows / cards

private struct ExamPlanCard: View {
    let plan: ExamPlan
    let bookCount: Int

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Text(plan.dDayLabel)
                .font(.system(size: 34, weight: .heavy, design: .rounded).monospacedDigit())
                .foregroundStyle(plan.dDay() <= 7 ? Color.red : Color.accentColor)
                .frame(minWidth: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(plan.title)
                    .font(.headline)
                Text("\(plan.examDate.formatted(.dateTime.year().month().day().weekday())) · 하루 \(ExamPlanEditor.budgetText(plan.dailyBudgetMinutes))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text((bookCount == 0 ? "범위: 전체 책" : "범위: 책 \(bookCount)권")
                     + (plan.examProfileSummary?.isEmpty == false ? " · 기출 경향 반영" : ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                let memo = plan.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if !memo.isEmpty {
                    Text(memo)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

private struct DailyPlanRow: View {
    let day: DailySchedule.Day
    let isToday: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(DayKey.label(day.date))
                    .font(.callout.monospacedDigit().bold())
                if isToday {
                    TagLabel(text: "오늘", color: .accentColor)
                }
                if !day.label.isEmpty {
                    Text(day.label)
                        .font(.callout)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(day.budgetMinutes == 0 ? "수학 쉼" : ExamPlanEditor.budgetText(day.budgetMinutes))
                    .font(.callout.monospacedDigit().bold())
                    .foregroundStyle(day.budgetMinutes == 0 ? Color.secondary : Color.primary)
            }
            if !day.focus.isEmpty {
                Text(day.focus)
                    .font(.callout)
            }
            ForEach(Array(day.tasks.enumerated()), id: \.offset) { _, task in
                Label(task, systemImage: "circle.fill")
                    .labelStyle(BulletLabelStyle())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon
                .font(.system(size: 4))
            configuration.title
        }
    }
}

private struct QueueRowView: View {
    let item: CurriculumPlan.QueueItem
    let bookTitle: String?
    let bookMissing: Bool
    let progress: QueueProgress?

    private var isDone: Bool { progress?.isDone == true }

    private var title: String {
        switch item.kind {
        case .pages:
            let range = item.pageRange.map { PageRanges.label([$0]) } ?? ""
            return "\(bookTitle ?? "책") · \(range)"
        case .review:
            return bookTitle.map { "복습 · \($0)" } ?? "복습 · 전체"
        case .variant:
            let range = item.pageRange.map { PageRanges.label([$0]) } ?? ""
            let number = item.numberLabel.map { " \($0)번" } ?? ""
            return "변형 테스트 · \(bookTitle ?? "책") \(range)\(number)"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isDone ? "checkmark.circle.fill" : item.kind.systemImage)
                .font(.title3)
                .foregroundStyle(isDone ? Color.green : Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .strikethrough(isDone, color: .secondary)
                if bookMissing {
                    Text("삭제된 책입니다. 커리를 다시 계산하세요.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if !item.goal.isEmpty {
                    Text(item.goal)
                        .font(.callout)
                }
                if !item.reason.isEmpty {
                    Text(item.reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(item.targetMinutes)분")
                    .font(.callout.monospacedDigit().bold())
                if let progress, !progress.label.isEmpty {
                    Text(progress.label)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(progress.isDone ? Color.green : Color.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
