import SwiftUI
import SwiftData

/// Creates or edits one exam plan: name, date, daily budget, notes and the exam scope (books → units / pages).
struct ExamPlanEditor: View {
    /// nil = create a new plan (it becomes the active one).
    let plan: ExamPlan?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \StudyBook.createdAt) private var books: [StudyBook]

    @State private var title: String
    @State private var examDate: Date
    @State private var budgetMinutes: Int
    @State private var notes: String
    @State private var autoReplanDaily: Bool
    @State private var scheduleNotes: String
    @State private var clearSchedule = false
    @State private var scope: [UUID: ScopeDraft]
    @State private var errorMessage: String?
    @State private var isConfirmingDelete = false

    struct ScopeDraft: Equatable {
        /// Indexes into the book's resolved TOC units.
        var units: Set<Int> = []
        /// 1-based PDF pages as typed, e.g. "12-40, 55".
        var rangesText: String = ""
    }

    static let budgetRange: ClosedRange<Int> = 20...720
    static let budgetStep = 10

    init(plan: ExamPlan?) {
        self.plan = plan
        let defaultDate = Calendar.current.date(byAdding: .day, value: 21, to: Date()) ?? Date()
        _title = State(initialValue: plan?.title ?? "")
        _examDate = State(initialValue: plan?.examDate ?? defaultDate)
        _budgetMinutes = State(initialValue: plan?.dailyBudgetMinutes ?? 120)
        _notes = State(initialValue: plan?.notes ?? "")
        _autoReplanDaily = State(initialValue: plan?.autoReplanDaily ?? true)
        _scheduleNotes = State(initialValue: plan?.scheduleNotes ?? "")
        var drafts: [UUID: ScopeDraft] = [:]
        for entry in plan?.scope.books ?? [] {
            let ranges: [ClosedRange<Int>] = (entry.ranges ?? []).compactMap { pair in
                guard pair.count == 2 else { return nil }
                return min(pair[0], pair[1])...max(pair[0], pair[1])
            }
            drafts[entry.bookID] = ScopeDraft(units: Set(entry.units ?? []),
                                              rangesText: PageRanges.editText(ranges))
        }
        _scope = State(initialValue: drafts)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("시험 이름 (예: 2학기 기말)", text: $title)
                    DatePicker("시험일", selection: $examDate, displayedComponents: .date)
                    Stepper("하루 공부 시간: \(Self.budgetText(budgetMinutes))",
                            value: $budgetMinutes, in: Self.budgetRange, step: Self.budgetStep)
                    Toggle("하루 한 번 자동 재계산", isOn: $autoReplanDaily)
                } header: {
                    Text("시험")
                } footer: {
                    Text("자동 재계산을 켜면 그날 처음 커리 탭을 열 때 한 번 AI 커리를 다시 짭니다(설정의 정밀 모델, 없으면 튜터 모델).")
                }

                Section {
                    TextField("예: 허니팟 10문제 중 6문제 그대로 출제, 나머지는 랜덤 / 서술형 4문항",
                              text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                } header: {
                    Text("출제 메모")
                } footer: {
                    Text("선생님이 알려 준 출제 방식, 서술형 비중, 시험 시간 등. 커리 생성에 그대로 들어갑니다.")
                }

                scheduleSection

                scopeSection

                if let summary = plan?.examProfileSummary, !summary.isEmpty {
                    Section("학교 기출 경향 (자동)") {
                        Text(summary)
                            .font(.callout)
                    }
                }

                if plan != nil {
                    Section {
                        Button("이 시험 계획 삭제", role: .destructive) {
                            isConfirmingDelete = true
                        }
                    }
                }
            }
            .navigationTitle(plan == nil ? "새 시험 계획" : "시험 계획")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("저장할 수 없습니다", isPresented: Binding(get: { errorMessage != nil },
                                                        set: { if !$0 { errorMessage = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .confirmationDialog("이 시험 계획을 삭제할까요?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("삭제", role: .destructive) { deletePlan() }
                Button("취소", role: .cancel) {}
            } message: {
                Text("커리 기록(계획)과 코치 대화·첨부 사진만 지워집니다. 풀이·채점 기록은 그대로입니다.")
            }
        }
    }

    // MARK: - Timetable / daily schedule

    private var scheduleSection: some View {
        Section {
            TextField("예: 12/14(월) 국어·통합사회, 12/18(금) 공통수학2 / 학원 화·목 저녁",
                      text: $scheduleNotes, axis: .vertical)
                .lineLimit(2...8)
            if let days = plan?.dailySchedule?.days, !days.isEmpty {
                Toggle("날짜별 수학 일정 \(days.count)일 지우기", isOn: $clearSchedule)
            }
        } header: {
            Text("시간표·제약 메모")
        } footer: {
            Text("커리 코치가 시간표 사진에서 채우거나 직접 고칩니다. 날짜별 수학 시간을 정할 때 쓰입니다(타과목 공부는 계획하지 않음).")
        }
    }

    // MARK: - Scope

    private var scopeSection: some View {
        Section {
            if books.isEmpty {
                Text("서재에 책이 없습니다.")
                    .foregroundStyle(.secondary)
            }
            ForEach(books) { book in
                scopeRow(book)
            }
        } header: {
            Text("시험 범위")
        } footer: {
            Text("""
            시험에 나오는 책을 켜고, 목차가 있으면 단원을 고르거나 PDF 쪽 범위(예: 12-40, 55)를 적으세요. \
            단원도 쪽도 비우면 그 책 전체가 범위입니다. 아무 책도 켜지 않으면 모든 책 전체를 범위로 봅니다. \
            쪽 번호는 앱에 표시되는 PDF 쪽(p.1 = 첫 쪽)입니다.
            """)
        }
    }

    @ViewBuilder
    private func scopeRow(_ book: StudyBook) -> some View {
        let isOn = Binding(get: { scope[book.id] != nil },
                           set: { scope[book.id] = $0 ? (scope[book.id] ?? ScopeDraft()) : nil })
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: isOn) {
                HStack(spacing: 6) {
                    Text(book.title)
                        .lineLimit(1)
                    if let role = book.role {
                        TagLabel(text: role.label, color: role.tint)
                    }
                }
            }
            if let draft = scope[book.id] {
                if let toc = book.toc, !toc.units.isEmpty {
                    NavigationLink {
                        ScopeUnitPicker(units: toc.resolved(pageCount: book.pageCount),
                                        selection: Binding(get: { scope[book.id]?.units ?? [] },
                                                           set: { scope[book.id]?.units = $0 }))
                    } label: {
                        Text(draft.units.isEmpty ? "단원 선택 (선택 안 함)" : "단원 \(draft.units.count)개 선택됨")
                            .font(.callout)
                    }
                }
                TextField("PDF 쪽 범위 (예: 12-40, 55)", text: Binding(
                    get: { scope[book.id]?.rangesText ?? "" },
                    set: { scope[book.id]?.rangesText = $0 }
                ))
                .keyboardType(.numbersAndPunctuation)
                .font(.callout)
                .textFieldStyle(.roundedBorder)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Save

    private func save() {
        var entries: [ExamScope.Entry] = []
        for book in books {
            guard let draft = scope[book.id] else { continue }
            guard let ranges = PageRanges.parse(draft.rangesText, pageCount: book.pageCount) else {
                errorMessage = "\(book.title): 쪽 범위를 읽지 못했습니다. 1~\(book.pageCount) 사이로 \"12-40, 55\"처럼 적어 주세요."
                return
            }
            entries.append(ExamScope.Entry(bookID: book.id,
                                           units: draft.units.isEmpty ? nil : draft.units.sorted(),
                                           ranges: ranges.isEmpty ? nil : ranges.map { [$0.lowerBound, $0.upperBound] }))
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let target: ExamPlan
        if let plan {
            target = plan
            target.title = trimmedTitle
            target.examDate = examDate
            target.dailyBudgetMinutes = budgetMinutes
        } else {
            target = ExamPlan(title: trimmedTitle, examDate: examDate, dailyBudgetMinutes: budgetMinutes)
            modelContext.insert(target)
        }
        target.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        target.autoReplanDaily = autoReplanDaily
        let trimmedSchedule = scheduleNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        target.scheduleNotes = trimmedSchedule.isEmpty ? nil : trimmedSchedule
        if clearSchedule {
            target.dailyScheduleJSON = nil
        }
        target.scope = ExamScope(books: entries)
        target.updatedAt = Date()
        if plan == nil {
            ExamPlanStore.activate(target, in: modelContext)
        } else {
            try? modelContext.save()
        }
        dismiss()
    }

    private func deletePlan() {
        guard let plan else { return }
        CurriculumChatService.shared.forget(planID: plan.id)
        modelContext.delete(plan)
        try? modelContext.save()
        dismiss()
    }

    static func budgetText(_ minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest)분" }
        return rest == 0 ? "\(hours)시간" : "\(hours)시간 \(rest)분"
    }
}

/// Checkmark list of a book's TOC units for the exam scope.
private struct ScopeUnitPicker: View {
    let units: [ResolvedTOCUnit]
    @Binding var selection: Set<Int>

    var body: some View {
        List {
            Section {
                Button(selection.count == units.count ? "모두 해제" : "모두 선택") {
                    selection = selection.count == units.count ? [] : Set(units.map(\.index))
                }
            }
            Section {
                ForEach(units) { unit in
                    Button {
                        if selection.contains(unit.index) {
                            selection.remove(unit.index)
                        } else {
                            selection.insert(unit.index)
                        }
                    } label: {
                        HStack {
                            Image(systemName: selection.contains(unit.index) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection.contains(unit.index) ? Color.accentColor : Color.secondary)
                            Text(unit.title)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(PageRanges.label([unit.range]))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("범위 단원")
        .navigationBarTitleDisplayMode(.inline)
    }
}
