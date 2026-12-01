import SwiftUI
import SwiftData
import PencilKit

/// Where a variant test starts (v1.1 요구 3): pick the honeypot problem, generate (Sonnet, or Opus with [정밀 생성]),
/// then solve it in place. Unfinished variants of the same problem can be resumed; a new one is always fresh.
struct VariantLaunchView: View {
    let book: StudyBook
    let pageIndex: Int

    @Environment(\.modelContext) private var modelContext

    @State private var numberText: String
    @State private var count = 1
    @State private var isGenerating = false
    @State private var stage: String?
    @State private var errorMessage: String?
    @State private var current: VariantAttempt?
    @State private var history: [VariantAttempt] = []

    init(book: StudyBook, pageIndex: Int, numberLabel: String?) {
        self.book = book
        self.pageIndex = pageIndex
        _numberText = State(initialValue: numberLabel ?? "")
    }

    private var numberLabel: String {
        numberText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Printed numbers of the latest page grading, for quick picking.
    private var gradedNumbers: [String] {
        let key = PageWork.key(bookID: book.id, pageIndex: pageIndex)
        let work = (book.pages ?? []).first { $0.pageKey == key }
        return (work?.latestPageGrading?.sortedResults ?? []).filter { $0.attempted }.map { $0.numberLabel }
    }

    private var resumable: [VariantAttempt] {
        history.filter { $0.status == .ready }
    }

    private var graded: [VariantAttempt] {
        history.filter { $0.status == .graded }
    }

    var body: some View {
        Group {
            if let current {
                VariantTestView(attempt: current, onNewVariant: { startNew() })
                    .id(current.id)
            } else {
                launcher
            }
        }
        .navigationTitle(current == nil ? "변형 테스트" : "변형 · \(numberLabel)번")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onAppear { reload() }
        .alert("변형 문제를 만들지 못했습니다", isPresented: Binding(get: { errorMessage != nil },
                                                          set: { if !$0 { errorMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Launcher

    private var launcher: some View {
        Form {
            Section {
                LabeledContent("책", value: book.title)
                LabeledContent("쪽", value: "p.\(pageIndex + 1)")
                TextField("문항 번호 (예: 12, 12(1))", text: $numberText)
                    .disabled(isGenerating)
                if !gradedNumbers.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(gradedNumbers, id: \.self) { number in
                                Button("\(number)번") { numberText = number; reload() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .tint(number == numberLabel ? .accentColor : .secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("원본 문항")
            } footer: {
                Text("숫자·조건만 바꾼 쌍둥이 문제를 만들어 백지에 다시 풉니다. 원문 답을 외웠는지, 풀이 방법을 아는지 가려 줍니다.")
            }

            Section {
                Stepper("한 번에 \(count)문제", value: $count, in: 1...VariantService.maxCount)
                    .disabled(isGenerating)
                Button {
                    generate(precise: false)
                } label: {
                    Label("변형 만들기 (튜터 모델)", systemImage: "shuffle")
                }
                .disabled(isGenerating || numberLabel.isEmpty)
                if APIConfiguration.deepModelIfSet() != nil {
                    Button {
                        generate(precise: true)
                    } label: {
                        Label("정밀 생성 (정밀 모델, 비용 큼)", systemImage: "sparkles")
                    }
                    .disabled(isGenerating || numberLabel.isEmpty)
                }
                if isGenerating {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(stage ?? "만드는 중…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text(AppPreferences.variantVerifyAnswers
                     ? "만든 뒤 튜터 모델이 정답을 모르는 채로 한 번 더 풀어 정답을 검산합니다(설정에서 끌 수 있음)."
                     : "정답 검산이 꺼져 있어 변형 정답은 참고용입니다(설정 → 변형 정답 검산).")
            }

            if !resumable.isEmpty {
                Section("이어 풀기") {
                    ForEach(resumable) { attempt in
                        Button {
                            current = attempt
                        } label: {
                            VariantHistoryRow(attempt: attempt)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !graded.isEmpty {
                Section("이 문항의 변형 기록") {
                    ForEach(graded) { attempt in
                        Button {
                            current = attempt
                        } label: {
                            VariantHistoryRow(attempt: attempt)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func reload() {
        VariantService.abandonStale(in: modelContext)
        let number = AnswerKey.normalizeNumber(numberLabel)
        history = VariantStore.attempts(bookID: book.id, in: modelContext)
            .filter { $0.pageIndex == pageIndex && AnswerKey.normalizeNumber($0.sourceNumberLabel) == number }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func generate(precise: Bool) {
        guard !numberLabel.isEmpty, !isGenerating else { return }
        isGenerating = true
        stage = nil
        let wanted = count
        Task {
            defer {
                isGenerating = false
                stage = nil
            }
            do {
                let source = VariantService.resolve(book: book, pageIndex: pageIndex, numberLabel: numberLabel,
                                                    context: modelContext)
                let made = try await VariantService.generate(source: source,
                                                             book: book,
                                                             count: wanted,
                                                             precise: precise,
                                                             context: modelContext) { text in
                    stage = text
                }
                reload()
                current = made.first
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// From a finished test: the next unfinished variant of this problem, else back to the launcher.
    private func startNew() {
        reload()
        current = resumable.first
    }
}

private struct VariantHistoryRow: View {
    let attempt: VariantAttempt

    var body: some View {
        HStack(spacing: 10) {
            Text(attempt.status == .graded ? (attempt.effectiveVerdict?.mark ?? "–") : "…")
                .font(.title3.bold())
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(attempt.changeNote ?? "변형 문제")
                    .font(.callout)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VariantVerifyBadge(status: attempt.verifyStatus)
        }
        .contentShape(Rectangle())
    }

    private var detail: String {
        var parts = [attempt.createdAt.formatted(.dateTime.month().day().hour().minute())]
        if attempt.status == .graded {
            parts.append("풀이 \(ElapsedTimeBadge.format(attempt.solveSeconds)) / 목표 \(ElapsedTimeBadge.format(attempt.targetSeconds))")
            if let passed = attempt.passed { parts.append(passed ? "통과" : "미통과") }
        } else {
            parts.append("아직 안 풂")
        }
        return parts.joined(separator: " · ")
    }
}

struct VariantVerifyBadge: View {
    let status: VariantVerifyStatus

    var body: some View {
        switch status {
        case .verified: TagLabel(text: "정답 검산됨", color: .green)
        case .mismatch: TagLabel(text: "정답 미검증·참고용", color: .orange)
        case .skipped: TagLabel(text: "검산 안 함", color: .secondary)
        case .pending: TagLabel(text: "검산 중", color: .secondary)
        }
    }
}

// MARK: - The test

/// One variant on a blank page: the problem (KaTeX) on top, a blank canvas below, a wall-clock timer against the
/// target cut, two-step grading, and the student's own O/X override afterwards.
struct VariantTestView: View {
    @Bindable var attempt: VariantAttempt
    var onNewVariant: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    @State private var canvas = VariantCanvasController()
    @State private var problemHeight: CGFloat = 60
    @State private var feedbackHeight: CGFloat = 40
    /// Seconds counted before `activeSince`.
    @State private var elapsed: Double = 0
    @State private var activeSince: Date?
    @State private var isGrading = false
    @State private var stage: String?
    @State private var errorMessage: String?
    @State private var showsSolution = false

    private var breaks: BreakController { BreakController.shared }
    private var isGraded: Bool { attempt.status == .graded }

    var body: some View {
        let isOnBreak = breaks.isOnBreak
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                KaTeXView(text: attempt.problemLaTeX, height: $problemHeight)
                    .frame(height: max(40, problemHeight))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .frame(maxHeight: min(280, max(60, problemHeight + 16)))
            Divider()
            toolRow
            Divider()
            ZStack(alignment: .top) {
                VariantCanvasView(controller: canvas)
                if isGrading {
                    Label(stage ?? "채점 중…", systemImage: "hourglass")
                        .font(.callout.bold())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                }
            }
            if isGraded {
                Divider()
                resultPanel
            }
        }
        .onAppear { appear() }
        .onDisappear { disappear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && !breaks.isOnBreak { resume() } else if phase != .active { pause(); saveInk() }
        }
        .onChange(of: isOnBreak) { _, onBreak in
            if onBreak { pause() } else if scenePhase == .active { resume() }
        }
        .alert("채점 실패", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Header / tools

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "shuffle")
                .foregroundStyle(Color.accentColor)
            Text("p.\(attempt.pageIndex + 1) · \(attempt.sourceNumberLabel)번 변형")
                .font(.callout.bold())
            VariantVerifyBadge(status: attempt.verifyStatus)
            if let note = attempt.changeNote, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = isGraded ? attempt.solveSeconds : currentElapsed(at: context.date)
                let over = seconds > attempt.targetSeconds
                Text("⏱ \(ElapsedTimeBadge.format(seconds)) / \(ElapsedTimeBadge.format(attempt.targetSeconds))")
                    .font(.callout.monospacedDigit().bold())
                    .foregroundStyle(over ? Color.red : Color.primary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.06))
    }

    private var toolRow: some View {
        HStack(spacing: 8) {
            ForEach([PenColor.black, .blue], id: \.self) { color in
                Button {
                    canvas.select(.pen(color))
                } label: {
                    Image(systemName: canvas.tool == .pen(color) ? "pencil.circle.fill" : "pencil.circle")
                        .font(.title2)
                        .foregroundStyle(color.color)
                }
            }
            Button {
                canvas.select(.eraser)
            } label: {
                Image(systemName: canvas.tool == .eraser ? "eraser.fill" : "eraser")
                    .font(.title2)
            }
            Button {
                canvas.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.title3)
            }
            Button(role: .destructive) {
                canvas.clear()
            } label: {
                Image(systemName: "trash")
                    .font(.title3)
            }
            Spacer()
            if !isGraded {
                Button {
                    grade()
                } label: {
                    Label("채점", systemImage: "checkmark.seal")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isGrading || canvas.strokeCount == 0)
            } else if let onNewVariant {
                Button {
                    onNewVariant()
                } label: {
                    Label("다음 변형", systemImage: "arrow.right.circle")
                }
                .buttonStyle(.bordered)
            }
        }
        .disabled(isGraded && onNewVariant == nil)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Result

    private var resultPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(attempt.effectiveVerdict?.mark ?? "–")
                        .font(.system(size: 40, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color(uiColor: (attempt.effectiveVerdict ?? .pending).uiTint))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(passLine)
                            .font(.headline)
                        Text("내 답: \(attempt.studentAnswer ?? "(판독 안 됨)") · 정답: \(attempt.officialAnswer)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                if attempt.verifyStatus == .mismatch {
                    Text("⚠︎ 독립 검산 답(\(attempt.verifyAnswer ?? "?"))이 변형 정답과 달라 채점은 참고용입니다. 직접 판정해 주세요.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack(spacing: 8) {
                    overrideButton(.correct, title: "맞았어요", icon: "checkmark.circle", tint: .green)
                    overrideButton(.wrong, title: "틀렸어요", icon: "xmark.circle", tint: .red)
                    Spacer()
                    Toggle(isOn: $showsSolution) {
                        Label("풀이 보기", systemImage: "text.book.closed")
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                }
                KaTeXView(text: feedbackText, height: $feedbackHeight)
                    .frame(height: max(30, feedbackHeight))
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(12)
        }
        .frame(maxHeight: 320)
        .background(Color(.secondarySystemBackground))
    }

    private var passLine: String {
        let time = "\(ElapsedTimeBadge.format(attempt.solveSeconds)) / 목표 \(ElapsedTimeBadge.format(attempt.targetSeconds))"
        switch attempt.passed {
        case true?: return "통과 · \(time)"
        case false?:
            if attempt.effectiveVerdict == .correct { return "정답이지만 시간 초과 · \(time)" }
            return "미통과 · \(time)"
        case nil: return time
        }
    }

    private var feedbackText: String {
        var lines: [String] = []
        if let error = attempt.errorLine, !error.isEmpty {
            lines.append("틀린 줄: \(error)")
        }
        if let diagnosis = attempt.diagnosis, !diagnosis.isEmpty {
            lines.append(diagnosis)
        }
        if showsSolution, let solution = attempt.solutionLaTeX, !solution.isEmpty {
            lines.append("[모범 풀이]\n\(solution)")
        }
        return lines.isEmpty ? "추가 피드백이 없습니다." : lines.joined(separator: "\n\n")
    }

    private func overrideButton(_ verdict: PageVerdict, title: String, icon: String, tint: Color) -> some View {
        let isOn = attempt.userOverrideRaw == verdict.rawValue
        return Button {
            VariantGrader.setOverride(isOn ? nil : verdict, on: attempt, context: modelContext)
        } label: {
            Label(title, systemImage: isOn ? icon + ".fill" : icon)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(tint)
    }

    // MARK: - Lifecycle / timer

    private func currentElapsed(at date: Date) -> Double {
        elapsed + (activeSince.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    private func appear() {
        UIApplication.shared.isIdleTimerDisabled = true
        if let path = attempt.drawingRelativePath, let data = FileStore.read(path),
           let drawing = try? PKDrawing(data: data) {
            canvas.load(drawing)
        }
        canvas.setEditable(!isGraded)
        guard !isGraded else { return }
        if attempt.startedAt == nil {
            attempt.startedAt = Date()
            try? modelContext.save()
        }
        // Resumed variants keep the time already spent on them.
        elapsed = attempt.solveSeconds
        if scenePhase == .active && !breaks.isOnBreak {
            resume()
        }
    }

    private func disappear() {
        UIApplication.shared.isIdleTimerDisabled = false
        pause()
        saveInk()
    }

    private func resume() {
        guard !isGraded, !isGrading, activeSince == nil else { return }
        activeSince = Date()
    }

    private func pause() {
        guard let start = activeSince else { return }
        elapsed += max(0, Date().timeIntervalSince(start))
        activeSince = nil
        if !isGraded {
            attempt.solveSeconds = elapsed
        }
    }

    private func saveInk() {
        let drawing = canvas.drawing
        guard !drawing.strokes.isEmpty || attempt.drawingRelativePath != nil else { return }
        let path = attempt.drawingRelativePath ?? VariantAttempt.drawingPath(id: attempt.id)
        try? FileStore.write(drawing.dataRepresentation(), to: path)
        attempt.drawingRelativePath = path
        try? modelContext.save()
    }

    private func grade() {
        guard !isGrading else { return }
        let drawing = canvas.drawing
        guard !drawing.strokes.isEmpty else {
            errorMessage = VariantGrader.GradeError.noInk.localizedDescription
            return
        }
        pause()
        attempt.solveSeconds = elapsed
        saveInk()
        isGrading = true
        canvas.setEditable(false)
        Task {
            defer {
                isGrading = false
                stage = nil
            }
            do {
                try await VariantGrader.grade(attempt, drawing: drawing, context: modelContext) { text in
                    stage = text
                }
            } catch {
                errorMessage = error.localizedDescription
                canvas.setEditable(true)
                isGrading = false
                if scenePhase == .active && !breaks.isOnBreak {
                    resume()
                }
            }
        }
    }
}
