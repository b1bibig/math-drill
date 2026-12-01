import SwiftUI
import SwiftData

extension BookRole {
    var tint: Color {
        switch self {
        case .honeypot: return .orange
        case .drill: return .blue
        case .pastExam: return .purple
        case .reference: return .gray
        }
    }
}

/// Per-book settings for the curriculum (v1.1): role, table of contents, target time per problem,
/// and (past-exam books) the exam-trend analysis summary.
struct BookSettingsSheet: View {
    @Bindable var book: StudyBook

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    private enum Route: Hashable {
        case extractTOC
        case editTOC
        case examAnalysis
    }

    @State private var path: [Route] = []
    @State private var tocDraft = BookTOC()
    @State private var isConfirmingTOCDelete = false

    static let targetRange: ClosedRange<Double> = 30...900
    static let targetStep: Double = 15
    static let defaultTarget: Double = 120

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                roleSection
                targetSection
                tocSection
                if book.role == .pastExam {
                    examProfileSection
                }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") {
                        try? modelContext.save()
                        dismiss()
                    }
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .extractTOC:
                    TOCPagePickerView(book: book) { draft in
                        tocDraft = draft
                        path.append(.editTOC)
                    }
                case .editTOC:
                    TOCEditorView(pageCount: book.pageCount, draft: $tocDraft) {
                        saveTOC()
                    }
                case .examAnalysis:
                    ExamAnalysisView(book: book)
                }
            }
            .confirmationDialog("목차를 삭제할까요?", isPresented: $isConfirmingTOCDelete, titleVisibility: .visible) {
                Button("삭제", role: .destructive) {
                    book.tocJSON = nil
                    try? modelContext.save()
                }
                Button("취소", role: .cancel) {}
            } message: {
                Text("커리 통계는 다시 10쪽 단위 구간으로 계산됩니다.")
            }
        }
    }

    // MARK: - Role

    private var roleSection: some View {
        Section {
            Picker("역할", selection: Binding<BookRole?>(
                get: { book.role },
                set: { book.role = $0 }
            )) {
                Text("미지정").tag(BookRole?.none)
                ForEach(BookRole.allCases, id: \.self) { role in
                    Text(role.label).tag(BookRole?.some(role))
                }
            }
        } header: {
            Text("책 역할")
        } footer: {
            Text(book.role?.detail ?? "역할을 정하지 않으면 커리에서는 유형서로 취급합니다.")
        }
    }

    // MARK: - Target time

    private var targetSection: some View {
        Section {
            Toggle("이 책만의 목표 시간 사용", isOn: Binding(
                get: { book.targetSecondsPerProblem != nil },
                set: { book.targetSecondsPerProblem = $0 ? (book.targetSecondsPerProblem ?? Self.defaultTarget) : nil }
            ))
            if let target = book.targetSecondsPerProblem {
                Stepper("문항당 \(ElapsedTimeBadge.format(target))",
                        value: Binding(
                            get: { target },
                            set: { book.targetSecondsPerProblem = min(max($0, Self.targetRange.lowerBound), Self.targetRange.upperBound) }
                        ),
                        in: Self.targetRange,
                        step: Self.targetStep)
            }
        } header: {
            Text("목표 시간 (시간초과 기준)")
        } footer: {
            let essay = AppPreferences.overtimeLimitSeconds(isMultiStep: true, bookTarget: book.targetSecondsPerProblem)
            Text("""
            켜면 이 책의 객관식·단답형은 이 시간이 시간초과 기준이 되고, 서술형은 \(ElapsedTimeBadge.format(essay))입니다 \
            (전역 서술형 기준과 목표의 2배 중 긴 쪽). 바꾼 기준은 다음 채점부터 적용되며, 커리 통계는 현재 기준으로 다시 계산합니다.
            """)
        }
    }

    // MARK: - Table of contents

    private var tocSection: some View {
        Section {
            if let toc = book.toc, !toc.units.isEmpty {
                let resolved = toc.resolved(pageCount: book.pageCount)
                LabeledContent("단원", value: "\(resolved.count)개")
                if let offset = toc.pageOffset {
                    LabeledContent("쪽 차이", value: "PDF = 인쇄 \(offset >= 0 ? "+" : "−") \(abs(offset))")
                }
                ForEach(resolved.prefix(4)) { unit in
                    HStack {
                        Text(unit.title)
                            .lineLimit(1)
                        Spacer()
                        Text(PageRanges.label([unit.range]))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if resolved.count > 4 {
                    Text("외 \(resolved.count - 4)개")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("목차가 없습니다. 없으면 커리는 10쪽 단위 구간으로 통계를 냅니다.")
                    .foregroundStyle(.secondary)
            }
            Button {
                path = [.extractTOC]
            } label: {
                Label("목차 페이지에서 자동 추출", systemImage: "text.viewfinder")
            }
            Button {
                tocDraft = book.toc ?? BookTOC(pageOffset: book.answerKey?.pageOffset)
                path = [.editTOC]
            } label: {
                Label(book.toc == nil ? "직접 입력" : "목차 편집", systemImage: "list.bullet.indent")
            }
            if book.toc != nil {
                Button(role: .destructive) {
                    isConfirmingTOCDelete = true
                } label: {
                    Label("목차 삭제", systemImage: "trash")
                }
            }
        } header: {
            Text("목차")
        } footer: {
            Text("자동 추출은 OCR 모델(Haiku)에 목차 사진 1~3장을 보냅니다. 결과는 저장 전에 편집 화면에서 확인합니다.")
        }
    }

    private func saveTOC() {
        var draft = tocDraft
        draft.units.sort { $0.startIndex < $1.startIndex }
        book.toc = draft
        try? modelContext.save()
        path = []
    }

    // MARK: - Exam profile (v1.1 요구 4)

    private var examProfileSection: some View {
        Section {
            if let summary = book.examProfile?.summary, !summary.isEmpty {
                Text(summary)
                    .font(.callout)
                    .lineLimit(6)
            } else {
                Text("아직 분석 결과가 없습니다.")
                    .foregroundStyle(.secondary)
            }
            Button {
                path = [.examAnalysis]
            } label: {
                Label(book.examProfile == nil ? "기출 경향 분석" : "분석 결과 · 다시 분석",
                      systemImage: "chart.bar.doc.horizontal")
            }
        } header: {
            Text("출제 경향 분석")
        } footer: {
            Text("시험지별로 쪽 범위를 나눠 튜터 모델이 한 회분씩 읽고, 종합 요약은 활성 시험 계획에 자동으로 들어가 커리 생성에 쓰입니다.")
        }
    }
}
