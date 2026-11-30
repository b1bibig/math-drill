import SwiftUI
import SwiftData
import PhotosUI

/// "빠른 정답표": pick answer-key pages (photos / document scanner / a PDF page range), extract them with the
/// OCR model one page per call, review and edit the rows, then save — saving rebinds every problem of the book.
struct AnswerKeySheet: View {
    let book: StudyBook

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    struct PageJob: Identifiable {
        enum Status: Equatable {
            case pending
            case running
            case done(Int)
            case failed(String)
            case truncated
        }

        let id = UUID()
        var label: String
        var image: UIImage
        var status: Status = .pending
    }

    @State private var entries: [AnswerKeyEntry] = []
    @State private var useOffset = false
    @State private var pageOffset = 0
    @State private var jobs: [PageJob] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var isScannerPresented = false
    @State private var startPage = 1
    @State private var endPage = 1
    @State private var isPreparing = false
    @State private var isRunning = false
    @State private var runTask: Task<Void, Never>?
    @State private var message: String?
    @State private var savedSummary: String?
    @State private var isConfirmingClear = false
    @State private var didLoad = false

    private var maxPage: Int { max(1, book.pageCount) }
    private var pendingCount: Int { jobs.filter { $0.status == .pending }.count }

    private var currentKey: AnswerKey {
        let cleaned = entries.compactMap { entry -> AnswerKeyEntry? in
            var copy = entry
            copy.page = entry.page.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.number = entry.number.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.answer = entry.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            return copy.number.isEmpty ? nil : copy
        }
        return AnswerKey(pageOffset: useOffset ? pageOffset : nil, entries: cleaned)
    }

    /// Normalized numbers that appear more than once; those rows are highlighted.
    private var duplicateNumbers: Set<String> {
        var counts: [String: Int] = [:]
        for entry in entries {
            let key = AnswerKey.normalizeNumber(entry.number)
            guard !key.isEmpty else { continue }
            counts[key, default: 0] += 1
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    var body: some View {
        NavigationStack {
            Form {
                sourceSection
                if !jobs.isEmpty {
                    jobsSection
                }
                offsetSection
                entriesSection
            }
            .navigationTitle("빠른 정답표")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .fullScreenCover(isPresented: $isScannerPresented) {
                DocumentScanner { outcome in
                    isScannerPresented = false
                    handleScan(outcome)
                }
                .ignoresSafeArea()
            }
            .onChange(of: photoItems) { _, items in
                loadPhotos(items)
            }
            .confirmationDialog("추출한 정답 \(entries.count)개를 모두 지울까요?",
                                isPresented: $isConfirmingClear,
                                titleVisibility: .visible) {
                Button("모두 지우기", role: .destructive) { entries.removeAll() }
                Button("취소", role: .cancel) {}
            }
            .alert("정답표 저장됨", isPresented: savedBinding) {
                Button("확인") { dismiss() }
            } message: {
                Text(savedSummary ?? "")
            }
        }
        .interactiveDismissDisabled(isRunning)
        .onAppear(perform: loadExisting)
        .onDisappear { runTask?.cancel() }
    }

    private var savedBinding: Binding<Bool> {
        Binding(get: { savedSummary != nil }, set: { if !$0 { savedSummary = nil } })
    }

    // MARK: - Sections

    private var sourceSection: some View {
        Section {
            PhotosPicker(selection: $photoItems, maxSelectionCount: 30, matching: .images) {
                Label("사진에서 선택 (여러 장)", systemImage: "photo.on.rectangle")
            }
            Button {
                isScannerPresented = true
            } label: {
                Label("문서 스캐너로 찍기", systemImage: "doc.viewfinder")
            }
            Stepper("PDF 시작: \(startPage)쪽", value: $startPage, in: 1...maxPage)
            Stepper("PDF 끝: \(endPage)쪽", value: $endPage, in: 1...maxPage)
            Button {
                addPDFRange()
            } label: {
                Label("PDF \(min(startPage, endPage))–\(max(startPage, endPage))쪽 추가",
                      systemImage: "doc.richtext")
            }
            if isPreparing {
                HStack {
                    ProgressView()
                    Text("페이지 준비 중…").foregroundStyle(.secondary)
                }
            }
            if let message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("정답표 가져오기")
        } footer: {
            Text("정답표 한 쪽마다 OCR 모델을 1회 호출합니다(쪽당 약 1원 내외). 책 맨 뒤 정답표 쪽만 고르세요.")
        }
        .disabled(isRunning)
    }

    private var jobsSection: some View {
        Section {
            ForEach(jobs) { job in
                jobRow(job)
            }
            .onDelete { offsets in
                guard !isRunning else { return }
                jobs.remove(atOffsets: offsets)
            }
            if pendingCount > 0 {
                Button {
                    runPending()
                } label: {
                    Label("추출 시작 (\(pendingCount)쪽 · OCR 호출 \(pendingCount)회)", systemImage: "text.viewfinder")
                }
                .disabled(isRunning)
            }
        } header: {
            Text("추출 진행")
        }
    }

    @ViewBuilder
    private func jobRow(_ job: PageJob) -> some View {
        HStack(spacing: 10) {
            Image(uiImage: job.image)
                .resizable()
                .scaledToFit()
                .frame(width: 36, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 3))
            VStack(alignment: .leading, spacing: 2) {
                Text(job.label)
                switch job.status {
                case .pending:
                    Text("대기").font(.caption).foregroundStyle(.secondary)
                case .running:
                    Text("추출 중…").font(.caption).foregroundStyle(.secondary)
                case .done(let count):
                    Text("\(count)개 추출").font(.caption).foregroundStyle(.green)
                case .failed(let reason):
                    Text(reason).font(.caption).foregroundStyle(.red).lineLimit(3)
                case .truncated:
                    Text(AnswerKeyExtractor.ExtractError.truncated.localizedDescription)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            switch job.status {
            case .running:
                ProgressView()
            case .failed:
                Button("다시") { retry(job.id) }
                    .buttonStyle(.bordered)
                    .disabled(isRunning)
            case .truncated:
                Button("반으로 나눠 다시") { splitAndRetry(job.id) }
                    .buttonStyle(.bordered)
                    .disabled(isRunning)
            default:
                EmptyView()
            }
        }
    }

    private var offsetSection: some View {
        Section {
            Toggle("중복 번호를 쪽 번호로 구분", isOn: $useOffset)
            if useOffset {
                Stepper("PDF 쪽 − 인쇄 쪽 = \(pageOffset)", value: $pageOffset, in: -100...500)
            }
        } header: {
            Text("쪽 보정")
        } footer: {
            Text("단원마다 번호가 1번부터 다시 시작하는 책은 같은 번호가 여러 번 나옵니다. 정답표의 쪽(p) 칸과 이 보정값으로만 구분하며, 순서로 추측하지 않습니다. 구분이 안 되면 연결하지 않고 '중복 보류'로 셉니다. 예: 인쇄 12쪽이 PDF 14쪽이면 2.")
        }
    }

    private var entriesSection: some View {
        let duplicates = duplicateNumbers
        let preview = AnswerKeyBinder.preview(book: book, key: currentKey)
        return Section {
            if entries.isEmpty {
                Text("아직 정답이 없습니다. 위에서 정답표 쪽을 가져오거나 직접 추가하세요.")
                    .foregroundStyle(.secondary)
            }
            ForEach($entries) { $entry in
                AnswerKeyEntryRow(entry: $entry,
                                  isDuplicate: duplicates.contains(AnswerKey.normalizeNumber(entry.number)))
            }
            .onDelete { offsets in
                entries.remove(atOffsets: offsets)
            }
            Button {
                entries.append(AnswerKeyEntry(page: entries.last?.page ?? "", number: "", answer: ""))
            } label: {
                Label("항목 추가", systemImage: "plus")
            }
        } header: {
            HStack {
                Text("정답 \(entries.count)개")
                Spacer()
                if !entries.isEmpty {
                    Button("모두 지우기", role: .destructive) { isConfirmingClear = true }
                        .font(.caption)
                        .textCase(nil)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("저장하면: \(preview.text) (문항 \(preview.total)개 기준)")
                if !duplicates.isEmpty {
                    Text("주황색 행은 같은 번호가 여러 번 나온 항목입니다. 쪽(p) 칸과 쪽 보정을 확인하세요.")
                        .foregroundStyle(.orange)
                }
                Text("'해설참조'·서술형 답은 저장되지만 자동 채점에는 쓰지 않습니다.")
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
            Button("저장") { save() }
                .disabled(isRunning)
        }
    }

    // MARK: - Sources

    private func loadExisting() {
        guard !didLoad else { return }
        didLoad = true
        startPage = max(1, maxPage - 2)
        endPage = maxPage
        if let key = book.answerKey {
            entries = key.entries
            if let offset = key.pageOffset {
                useOffset = true
                pageOffset = offset
            }
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        message = nil
        isPreparing = true
        Task {
            defer {
                isPreparing = false
                photoItems = []
            }
            var failed = 0
            for (offset, item) in items.enumerated() {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    jobs.append(PageJob(label: "사진 \(offset + 1)", image: image))
                } else {
                    failed += 1
                }
            }
            if failed > 0 {
                message = "사진 \(failed)장을 불러오지 못했습니다."
            }
        }
    }

    private func handleScan(_ outcome: DocumentScanner.Outcome) {
        switch outcome {
        case .cancelled:
            return
        case .failed(let reason):
            message = reason
        case .finished(let images):
            for (offset, image) in images.enumerated() {
                jobs.append(PageJob(label: "스캔 \(offset + 1)", image: image))
            }
        }
    }

    private func addPDFRange() {
        let lower = min(startPage, endPage) - 1
        let upper = max(startPage, endPage) - 1
        message = nil
        isPreparing = true
        Task {
            defer { isPreparing = false }
            for pageIndex in lower...upper {
                if let image = await PageImageStore.shared.image(pdfRelativePath: book.pdfRelativePath,
                                                                 cacheKey: book.id.uuidString,
                                                                 pageIndex: pageIndex,
                                                                 longSide: PageImageStore.pageLongSide,
                                                                 whitened: false) {
                    jobs.append(PageJob(label: "PDF \(pageIndex + 1)쪽", image: image))
                } else {
                    message = "PDF \(pageIndex + 1)쪽을 렌더링하지 못했습니다."
                }
            }
        }
    }

    // MARK: - Extraction

    private func runPending() {
        guard !isRunning, pendingCount > 0 else { return }
        message = nil
        runTask = Task {
            isRunning = true
            defer { isRunning = false }

            let client: OpenAIClient
            let model: String
            do {
                client = try OpenAIClient.fromSettings()
                model = try APIConfiguration.requireOCRModel()
            } catch {
                message = error.localizedDescription
                return
            }

            let pendingIDs = jobs.filter { $0.status == .pending }.map { $0.id }
            for jobID in pendingIDs {
                if Task.isCancelled { break }
                await process(jobID: jobID, client: client, model: model)
            }
        }
    }

    private func process(jobID: UUID, client: OpenAIClient, model: String) async {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[index].status = .running
        let image = jobs[index].image
        let context = modelContext
        do {
            let found = try await AnswerKeyExtractor.extract(page: image, client: client, model: model) { result in
                UsageRecorder.record(result, purpose: .answerKey, in: context)
            }
            entries.append(contentsOf: found)
            setStatus(jobID, .done(found.count))
        } catch AnswerKeyExtractor.ExtractError.truncated {
            setStatus(jobID, .truncated)
        } catch {
            setStatus(jobID, Task.isCancelled ? .pending : .failed(error.localizedDescription))
        }
    }

    private func setStatus(_ jobID: UUID, _ status: PageJob.Status) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[index].status = status
    }

    private func retry(_ jobID: UUID) {
        setStatus(jobID, .pending)
        runPending()
    }

    private func splitAndRetry(_ jobID: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        let job = jobs[index]
        let halves = AnswerKeyExtractor.halves(of: job.image)
        guard halves.count == 2 else {
            setStatus(jobID, .failed("이미지를 나누지 못했습니다."))
            return
        }
        jobs.replaceSubrange(index...index, with: [
            PageJob(label: "\(job.label) (위)", image: halves[0]),
            PageJob(label: "\(job.label) (아래)", image: halves[1])
        ])
        runPending()
    }

    // MARK: - Save

    private func save() {
        let key = currentKey
        book.answerKey = key
        let summary = AnswerKeyBinder.rebindAll(book: book) ?? AnswerKeyBindingSummary()
        do {
            try modelContext.save()
            savedSummary = "정답 \(key.entries.count)개 · \(summary.text)"
        } catch {
            message = "저장 실패: \(error.localizedDescription)"
        }
    }
}

private struct AnswerKeyEntryRow: View {
    @Binding var entry: AnswerKeyEntry
    let isDuplicate: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("쪽", text: $entry.page)
                .keyboardType(.numbersAndPunctuation)
                .frame(width: 56)
            TextField("번호", text: $entry.number)
                .keyboardType(.numbersAndPunctuation)
                .frame(width: 90)
            TextField("정답", text: $entry.answer)
            if AnswerKey.isReferenceOnly(entry.answer) && !entry.answer.isEmpty {
                TagLabel(text: "채점 제외", color: .gray)
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .font(.body.monospacedDigit())
        .listRowBackground(isDuplicate ? Color.orange.opacity(0.15) : nil)
    }
}
