import SwiftUI
import SwiftData

/// Past-exam tendency analysis for one book (v1.1 요구 4): choose the pages of each exam paper, run the
/// map-reduce analysis, and read the result. Papers analyzed before are reused unless "모두 다시" is on.
struct ExamAnalysisView: View {
    @Bindable var book: StudyBook

    @Environment(\.modelContext) private var modelContext

    @State private var rangesText: String
    @State private var forceAll = false
    @State private var isRunning = false
    @State private var progressText: String?
    @State private var errorMessage: String?

    init(book: StudyBook) {
        _book = Bindable(book)
        let exams = book.examProfile?.exams ?? []
        let initial: [ClosedRange<Int>] = exams.isEmpty
            ? ExamAnalysisService.defaultRanges(pageCount: book.pageCount)
            : exams.map { $0.startIndex...$0.endIndex }
        _rangesText = State(initialValue: ExamAnalysisService.editText(initial))
    }

    private var parsedRanges: [ClosedRange<Int>]? {
        ExamAnalysisService.examRanges(from: rangesText, pageCount: book.pageCount)
    }

    private var cachedExams: [String: ExamProfile.Exam] {
        Dictionary((book.examProfile?.exams ?? []).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        Form {
            rangeSection
            runSection
            if let profile = book.examProfile {
                resultSections(profile)
            }
        }
        .navigationTitle("기출 경향 분석")
        .navigationBarTitleDisplayMode(.inline)
        .alert("분석 실패", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Input

    private var rangeSection: some View {
        Section {
            TextField("예: 1-4, 5-8, 9-12", text: $rangesText)
                .keyboardType(.numbersAndPunctuation)
                .disabled(isRunning)
            if let ranges = parsedRanges {
                if ranges.isEmpty {
                    Text("분석할 쪽을 입력하세요.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(ranges.enumerated()), id: \.offset) { index, range in
                        HStack {
                            Text("시험지 \(index + 1)")
                            Spacer()
                            Text(PageRanges.label([range]))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            statusIcon(for: range)
                        }
                    }
                }
            } else {
                Text("쪽 범위를 읽지 못했습니다. 1~\(book.pageCount) 사이로 \"1-4, 5-8\"처럼 적어 주세요.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("시험지별 쪽 범위 (PDF 쪽)")
        } footer: {
            Text("""
            쉼표로 구분한 한 묶음이 시험지 한 회분입니다. 한 회분은 최대 \(ExamAnalysisService.maxPagesPerExam)쪽씩 \
            나눠 보냅니다. 시험지마다 튜터 모델을 1번, 마지막에 종합 요약을 1번 호출합니다(정밀 모델이 있으면 요약은 정밀 모델).
            """)
        }
    }

    @ViewBuilder
    private func statusIcon(for range: ClosedRange<Int>) -> some View {
        let key = ExamProfile.Exam.key(startIndex: range.lowerBound, endIndex: range.upperBound)
        if let exam = cachedExams[key] {
            if exam.succeeded {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        } else {
            Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }

    private var runSection: some View {
        Section {
            Toggle("이미 분석한 시험지도 모두 다시", isOn: $forceAll)
                .disabled(isRunning)
            Button {
                run()
            } label: {
                HStack {
                    if isRunning {
                        ProgressView()
                    }
                    Text(isRunning ? (progressText ?? "분석 중…") : "분석 시작")
                }
            }
            .disabled(isRunning || (parsedRanges ?? []).isEmpty || !CurriculumService.isConfigured)
            if !CurriculumService.isConfigured {
                Text("설정에서 API 주소·키와 튜터 모델을 먼저 입력하세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func run() {
        guard let ranges = parsedRanges, !ranges.isEmpty, !isRunning else { return }
        isRunning = true
        progressText = nil
        let force = forceAll
        Task {
            defer {
                isRunning = false
                progressText = nil
            }
            do {
                _ = try await ExamAnalysisService.analyze(book: book,
                                                          ranges: ranges,
                                                          force: force,
                                                          context: modelContext) { text in
                    progressText = text
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Result

    @ViewBuilder
    private func resultSections(_ profile: ExamProfile) -> some View {
        if let summary = profile.summary, !summary.isEmpty {
            Section {
                Text(summary)
                    .font(.callout)
            } header: {
                Text("요약 (커리에 자동 반영)")
            } footer: {
                if let analyzedAt = profile.analyzedAt {
                    Text("분석: \(Date(timeIntervalSince1970: analyzedAt).formatted(.dateTime.month().day().hour().minute()))"
                         + (profile.model.map { " · \($0)" } ?? ""))
                }
            }
        }
        if let detail = profile.profile {
            Section("경향") {
                if let difficulty = detail.difficulty, !difficulty.isEmpty {
                    LabeledContent("난이도", value: difficulty)
                }
                if let weights = detail.unitWeights, !weights.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("단원 비중").font(.callout.bold())
                        ForEach(Array(weights.enumerated()), id: \.offset) { _, share in
                            HStack {
                                Text(share.unit)
                                Spacer()
                                Text("\(Int((share.value * 100).rounded()))%")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        }
                    }
                }
                if let killers = detail.killerPatterns, !killers.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("킬러 패턴").font(.callout.bold())
                        ForEach(killers, id: \.self) { Text("• \($0)").font(.callout) }
                    }
                }
                if let essay = detail.essay, !essay.isEmpty {
                    LabeledContent("서술형", value: essay)
                }
                if let strategy = detail.timeStrategy, !strategy.isEmpty {
                    LabeledContent("시간 전략", value: strategy)
                }
            }
        }
        if let exams = profile.exams, !exams.isEmpty {
            Section("시험지별 결과") {
                ForEach(exams) { exam in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(exam.title ?? "제목 없음")
                                .font(.callout.bold())
                                .lineLimit(1)
                            Spacer()
                            Text(PageRanges.label([exam.startIndex...exam.endIndex]))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if let error = exam.error {
                            Text("실패: \(error)")
                                .font(.caption)
                                .foregroundStyle(.red)
                        } else {
                            Text("문항 \(exam.problemCount ?? 0)"
                                 + ((exam.killerPatterns ?? []).first.map { " · 킬러: \($0)" } ?? ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
    }
}
