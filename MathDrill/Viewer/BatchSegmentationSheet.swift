import SwiftUI
import SwiftData

/// Splits a page range with the OCR model. Results are saved immediately but flagged "검수 필요",
/// so the user can adjust them later on each page without blocking the batch.
struct BatchSegmentationSheet: View {
    let book: StudyBook

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var startPage = 1
    @State private var endPage = 1
    @State private var skipPagesWithProblems = true
    @State private var isConfirming = false
    @State private var isRunning = false
    @State private var completedPages = 0
    @State private var totalPages = 0
    @State private var savedProblems = 0
    @State private var log: [String] = []
    @State private var runTask: Task<Void, Never>?

    private var maxPage: Int { max(1, book.pageCount) }

    private var targetPageIndices: [Int] {
        let lower = min(startPage, endPage) - 1
        let upper = max(startPage, endPage) - 1
        return Array(lower...upper).filter { index in
            !(skipPagesWithProblems && !book.problems(onPage: index).isEmpty)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                rangeSection
                if isRunning || !log.isEmpty {
                    progressSection
                }
            }
            .navigationTitle("범위 일괄 분할")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .confirmationDialog(confirmationTitle,
                                isPresented: $isConfirming,
                                titleVisibility: .visible) {
                Button("분할 시작") { start() }
                Button("취소", role: .cancel) {}
            } message: {
                Text("결과는 바로 저장되고 '검수 필요'로 표시됩니다. 각 페이지에서 영역을 조정할 수 있습니다.")
            }
        }
        .interactiveDismissDisabled(isRunning)
        .onAppear {
            startPage = min(book.lastPageIndex + 1, maxPage)
            endPage = min(startPage + 4, maxPage)
        }
        .onDisappear { runTask?.cancel() }
    }

    private var confirmationTitle: String {
        "\(targetPageIndices.count)페이지를 분할합니다 (OCR 모델 호출 \(targetPageIndices.count)회)"
    }

    private var rangeSection: some View {
        Section {
            Stepper("시작: \(startPage)쪽", value: $startPage, in: 1...maxPage)
            Stepper("끝: \(endPage)쪽", value: $endPage, in: 1...maxPage)
            Toggle("이미 문제가 있는 페이지 건너뛰기", isOn: $skipPagesWithProblems)
            Text("대상 \(targetPageIndices.count)페이지 · API 호출 \(targetPageIndices.count)회")
                .foregroundStyle(.secondary)
        } header: {
            Text("범위")
        } footer: {
            Text("페이지마다 이미지 1장을 OCR 모델로 보냅니다. 필요한 범위만 지정하세요.")
        }
        .disabled(isRunning)
    }

    private var progressSection: some View {
        Section("진행") {
            if totalPages > 0 {
                ProgressView(value: Double(completedPages), total: Double(totalPages)) {
                    Text("\(completedPages) / \(totalPages)페이지 · 저장 \(savedProblems)문항")
                }
            }
            ForEach(Array(log.enumerated()), id: \.offset) { entry in
                Text(entry.element)
                    .font(.callout)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if isRunning {
                Button("중단", role: .destructive) { runTask?.cancel() }
            } else {
                Button("닫기") { dismiss() }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("분할") { isConfirming = true }
                .disabled(isRunning || targetPageIndices.isEmpty)
        }
    }

    private func start() {
        let pages = targetPageIndices
        guard !pages.isEmpty else { return }
        log = []
        completedPages = 0
        savedProblems = 0
        totalPages = pages.count

        runTask = Task {
            isRunning = true
            defer { isRunning = false }

            let client: OpenAIClient
            let model: String
            do {
                client = try OpenAIClient.fromSettings()
                model = try APIConfiguration.requireOCRModel()
            } catch {
                log.append(error.localizedDescription)
                return
            }

            for pageIndex in pages {
                if Task.isCancelled {
                    log.append("중단됨")
                    break
                }
                await process(pageIndex: pageIndex, client: client, model: model)
                completedPages += 1
            }
            if !Task.isCancelled {
                log.append("완료")
            }
        }
    }

    private func process(pageIndex: Int, client: OpenAIClient, model: String) async {
        guard let pageImage = await ProblemCropService.pageImage(for: book, pageIndex: pageIndex) else {
            log.append("\(pageIndex + 1)쪽: 렌더링 실패")
            return
        }
        do {
            let (candidates, result) = try await PageSegmenter.segment(pageImage: pageImage,
                                                                     client: client,
                                                                     model: model)
            UsageRecorder.record(result, purpose: .segmentation, in: modelContext)
            let refined = ProblemCropService.refine(candidates, pageImage: pageImage)
            let saved = try ProblemCropService.saveUnreviewed(refined,
                                                              book: book,
                                                              pageIndex: pageIndex,
                                                              pageImage: pageImage,
                                                              context: modelContext)
            savedProblems += saved
            log.append("\(pageIndex + 1)쪽: \(saved)문항")
        } catch {
            if !Task.isCancelled {
                log.append("\(pageIndex + 1)쪽 실패: \(error.localizedDescription)")
            }
        }
    }
}
