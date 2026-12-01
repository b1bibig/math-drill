import SwiftUI
import SwiftData

/// Step 2: original photo ↔ typeset page per page, [?] counts, HTML edits with live re-render, per-page
/// retries (OCR model or tutor model), manual figure crops, then the A4 PDF and the shelf.
struct ReconReviewView: View {
    let session: ReconSession
    let appendBook: StudyBook?
    let onFinished: () -> Void

    @Environment(\.modelContext) private var modelContext
    @State private var selectedPageID: UUID?
    @State private var isEditing = false
    @State private var draftHTML = ""
    @State private var editTask: Task<Void, Never>?
    @State private var cropRequest: CropRequest?
    @State private var isConfirmingRemaining = false
    @State private var deepRetryPageID: UUID?
    @State private var gateWarning: String?
    @State private var blockMessage: String?
    @State private var isRenderingPDF = false
    @State private var renderedPDF: RenderedPDF?
    @State private var errorMessage: String?

    struct CropRequest: Identifiable {
        let id = UUID()
        let pageID: UUID
        let slot: Int
        let image: UIImage
        let description: String?
    }

    struct RenderedPDF: Identifiable {
        let id = UUID()
        let data: Data
        let pageCount: Int
    }

    var body: some View {
        HStack(spacing: 0) {
            pageList
                .frame(width: 260)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(appendBook.map { "‘\($0.title)’에 이어붙이기 · 검수" } ?? "사진 AI 조판 · 검수")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .onAppear {
            if selectedPageID == nil { selectedPageID = session.job.pages.first?.id }
            syncDraft()
        }
        .onChange(of: selectedPageID) { _, _ in
            flushEdit()
            syncDraft()
        }
        .onChange(of: selectedPage?.html) { _, newValue in
            guard editTask == nil, let newValue, newValue != draftHTML else { return }
            draftHTML = newValue
        }
        .onChange(of: draftHTML) { _, _ in scheduleEdit() }
        .sheet(item: $cropRequest) { request in
            ReconCropSheet(image: request.image, figureDescription: request.description) { rect in
                insertFigure(request, rect: rect)
            }
        }
        .sheet(item: $renderedPDF) { rendered in
            ReconPDFPreviewSheet(pdf: rendered.data,
                                 pageCount: rendered.pageCount,
                                 appendBook: appendBook) { title in
                try await register(rendered.data, title: title)
            }
        }
        .alert("남은 쪽을 조판할까요?", isPresented: $isConfirmingRemaining) {
            Button("시작") { session.retryFailed() }
            Button("취소", role: .cancel) {}
        } message: {
            Text(ReconPlanning.confirmationMessage(pageCount: remainingCount, model: ocrModelName))
        }
        .alert("정밀 재조판", isPresented: deepRetryBinding) {
            Button("호출") {
                if let id = deepRetryPageID { session.retry(pageID: id, deep: true) }
                deepRetryPageID = nil
            }
            Button("취소", role: .cancel) { deepRetryPageID = nil }
        } message: {
            Text("튜터 모델(\(tutorModelName))로 이 쪽을 1회 다시 조판합니다. OCR 모델보다 비쌉니다. 지금 내용은 새 결과로 바뀝니다.")
        }
        .alert("확인이 필요한 곳이 있습니다", isPresented: gateWarningBinding) {
            Button("그대로 PDF 만들기") { renderPDF() }
            Button("돌아가서 고치기", role: .cancel) {}
        } message: {
            Text(gateWarning ?? "")
        }
        .alert("아직 PDF를 만들 수 없습니다", isPresented: blockBinding) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(blockMessage ?? "")
        }
        .alert("오류", isPresented: errorBinding) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Page list

    private var pageList: some View {
        VStack(spacing: 0) {
            progressHeader
                .padding(12)
            Divider()
            List(selection: $selectedPageID) {
                ForEach(Array(session.job.pages.enumerated()), id: \.element.id) { offset, page in
                    pageRow(number: offset + 1, page: page)
                        .tag(page.id)
                }
            }
            .listStyle(.plain)
        }
    }

    private var progressHeader: some View {
        let job = session.job
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("완료 \(session.finishedCount)/\(job.pages.count)쪽")
                    .font(.headline)
                Spacer()
                if session.isRunning {
                    ProgressView()
                }
            }
            if session.isRunning {
                Button("중지") { session.cancel() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if remainingCount > 0 {
                Button {
                    isConfirmingRemaining = true
                } label: {
                    Text("남은 \(remainingCount)쪽 조판 (\(remainingCount)회 호출)")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            let marks = job.pages.reduce(0) { $0 + $1.unknownMarks }
            let slots = job.pages.reduce(0) { $0 + $1.figureSlots }
            if marks > 0 || slots > 0 {
                Text("[?] \(marks)개 · 그림 생략 \(slots)곳")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let saveError = session.saveError {
                Text(saveError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pageRow(number: Int, page: ReconPage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                statusIcon(page)
                Text("\(number). \(session.job.label(for: page))")
                    .font(.subheadline)
                    .lineLimit(1)
            }
            HStack(spacing: 4) {
                if page.unknownMarks > 0 {
                    TagLabel(text: "[?] \(page.unknownMarks)", color: .red)
                }
                if page.figureSlots > 0 {
                    TagLabel(text: "그림 \(page.figureSlots)", color: .orange)
                }
                if page.truncated {
                    TagLabel(text: "잘림", color: .red)
                }
                if page.unbalancedMath {
                    TagLabel(text: "$ 짝", color: .purple)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func statusIcon(_ page: ReconPage) -> some View {
        switch page.status {
        case .pending:
            Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        case .running:
            ProgressView().controlSize(.mini)
        case .done:
            Image(systemName: page.unknownMarks > 0 || page.truncated ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(page.unknownMarks > 0 || page.truncated ? .orange : .green)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let page = selectedPage {
            VStack(spacing: 0) {
                detailHeader(page)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                Divider()
                detailBody(page)
            }
        } else {
            ContentUnavailableView("쪽을 고르세요", systemImage: "doc.text.magnifyingglass")
        }
    }

    private func detailHeader(_ page: ReconPage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(session.job.label(for: page))
                    .font(.headline)
                if let model = page.model {
                    Text(model)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                let busy = session.runningPageIDs.contains(page.id)
                Menu {
                    Button("OCR 모델(\(ocrModelName))로 다시 · 1회 호출") {
                        session.retry(pageID: page.id, deep: false)
                    }
                    Button("튜터 모델(\(tutorModelName))로 정밀 재조판 · 1회 호출") {
                        deepRetryPageID = page.id
                    }
                    .disabled(AppPreferences.tutorModel.isEmpty)
                } label: {
                    Label("다시 조판", systemImage: "arrow.clockwise")
                }
                .disabled(busy)
                Toggle(isOn: $isEditing) {
                    Label("HTML 편집", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .toggleStyle(.button)
                .disabled(page.html.isEmpty)
            }
            if let message = warningLine(page) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(page.status == .failed ? .red : .orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func warningLine(_ page: ReconPage) -> String? {
        var parts: [String] = []
        if let error = page.errorMessage { parts.append(error) }
        if page.truncated { parts.append("응답이 길이 제한에서 잘렸습니다. 양면 사진이면 분할해서, 아니면 정밀 재조판으로 다시 시도하세요.") }
        if page.unbalancedMath { parts.append("$ 짝이 맞지 않는 수식이 있습니다. HTML에서 확인하세요.") }
        if page.unknownMarks > 0 { parts.append("[?] \(page.unknownMarks)개: 원본과 대조한 뒤 HTML에서 지우세요.") }
        if page.figureSlots > 0 { parts.append("[그림 생략] \(page.figureSlots)곳: 조판 화면에서 탭하면 원본에서 잘라 넣습니다.") }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    @ViewBuilder
    private func detailBody(_ page: ReconPage) -> some View {
        if page.html.isEmpty {
            HStack(spacing: 0) {
                ReconOriginalImageView(jobID: session.job.id, page: page, source: session.source(for: page))
                Divider()
                VStack(spacing: 12) {
                    switch page.status {
                    case .running:
                        ProgressView("조판 중…")
                    case .pending:
                        Text("아직 조판하지 않았습니다.").foregroundStyle(.secondary)
                    case .failed, .done:
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.red)
                        Text(page.errorMessage ?? "결과가 없습니다.").multilineTextAlignment(.center)
                        Button("OCR 모델로 다시 (1회 호출)") { session.retry(pageID: page.id, deep: false) }
                            .buttonStyle(.borderedProminent)
                            .disabled(session.runningPageIDs.contains(page.id))
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ReconOriginalImageView(jobID: session.job.id, page: page, source: session.source(for: page))
                    Divider()
                    ReconWebView(html: ReconHTML.renderable(page.html)) { slot in
                        beginCrop(pageID: page.id, slot: slot)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if isEditing {
                    Divider()
                    TextEditor(text: $draftHTML)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(height: 260)
                        .padding(.horizontal, 8)
                }
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if isRenderingPDF {
                ProgressView()
            } else {
                Button {
                    makePDF()
                } label: {
                    Label("PDF 만들기", systemImage: "doc.richtext")
                }
                .disabled(session.isRunning || session.job.pages.isEmpty)
            }
        }
    }

    // MARK: - Helpers

    private var selectedPage: ReconPage? {
        selectedPageID.flatMap { session.page($0) }
    }

    private var remainingCount: Int {
        session.pendingCount + session.failedCount
    }

    private var ocrModelName: String {
        AppPreferences.ocrModel.isEmpty ? "OCR 모델" : AppPreferences.ocrModel
    }

    private var tutorModelName: String {
        AppPreferences.tutorModel.isEmpty ? "미설정" : AppPreferences.tutorModel
    }

    private var deepRetryBinding: Binding<Bool> {
        Binding(get: { deepRetryPageID != nil }, set: { if !$0 { deepRetryPageID = nil } })
    }

    private var gateWarningBinding: Binding<Bool> {
        Binding(get: { gateWarning != nil }, set: { if !$0 { gateWarning = nil } })
    }

    private var blockBinding: Binding<Bool> {
        Binding(get: { blockMessage != nil }, set: { if !$0 { blockMessage = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    // MARK: - Editing

    private func syncDraft() {
        editTask?.cancel()
        editTask = nil
        draftHTML = selectedPage?.html ?? ""
    }

    private func scheduleEdit() {
        guard let pageID = selectedPageID, let page = session.page(pageID), draftHTML != page.html else { return }
        editTask?.cancel()
        let html = draftHTML
        editTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            session.updateHTML(pageID: pageID, html: html)
            editTask = nil
        }
    }

    /// Saves a pending debounced edit right away (switching pages, making the PDF).
    private func flushEdit() {
        guard let task = editTask else { return }
        task.cancel()
        editTask = nil
        guard let pageID = session.job.pages.first(where: { $0.html != draftHTML && $0.id != selectedPageID }) == nil
                ? selectedPageID : nil else { return }
        _ = pageID
    }

    // MARK: - Figures

    private func beginCrop(pageID: UUID, slot: Int) {
        guard let page = session.page(pageID), let source = session.source(for: page) else { return }
        let jobID = session.job.id
        let description = ReconHTML.figureSlotDescription(page.html, index: slot)
        Task {
            let image = await Task.detached(priority: .userInitiated) {
                try? ReconImaging.pageImage(jobID: jobID, source: source, side: page.side)
            }.value
            guard let image else {
                errorMessage = ReconImaging.ImagingError.missingSource.localizedDescription
                return
            }
            cropRequest = CropRequest(pageID: pageID, slot: slot, image: image, description: description)
        }
    }

    private func insertFigure(_ request: CropRequest, rect: NormalizedRect) {
        Task {
            do {
                try await session.insertFigure(pageID: request.pageID, slot: request.slot, rect: rect)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - PDF

    private func makePDF() {
        commitDraftNow()
        let gate = ReconPlanning.gate(for: session.job)
        if let message = gate.blockMessage {
            blockMessage = message
        } else if let warning = gate.warningMessage {
            gateWarning = warning + "\n\n그래도 PDF를 만들까요?"
        } else {
            renderPDF()
        }
    }

    private func commitDraftNow() {
        editTask?.cancel()
        editTask = nil
        if let pageID = selectedPageID, let page = session.page(pageID), page.html != draftHTML, isEditing {
            session.updateHTML(pageID: pageID, html: draftHTML)
        }
    }

    private func renderPDF() {
        let pages = session.job.pages.map { ReconHTML.renderable($0.html) }
        isRenderingPDF = true
        Task {
            defer { isRenderingPDF = false }
            do {
                let renderer = ReconPDFRenderer()
                let result = try await renderer.render(pages: pages)
                renderedPDF = RenderedPDF(data: result.data, pageCount: result.pageCount)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func register(_ pdf: Data, title: String) async throws {
        if let appendBook {
            try await ReconLibrary.append(pdf: pdf, to: appendBook, context: modelContext)
        } else {
            try ReconLibrary.registerNewBook(pdf: pdf, title: title, context: modelContext)
        }
        session.deleteJobFiles()
        onFinished()
    }
}

/// The photo crop the model saw for one page (pinch or double-tap to zoom).
struct ReconOriginalImageView: View {
    let jobID: UUID
    let page: ReconPage
    let source: ReconSource?

    @State private var image: UIImage?
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geometry.size.width * zoom)
                } else {
                    ProgressView()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .gesture(
                MagnifyGesture()
                    .onChanged { value in zoom = min(max(baseZoom * value.magnification, 1), 4) }
                    .onEnded { _ in baseZoom = zoom }
            )
            .onTapGesture(count: 2) {
                zoom = zoom > 1 ? 1 : 2
                baseZoom = zoom
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemBackground))
        .task(id: page.id) {
            image = nil
            zoom = 1
            baseZoom = 1
            guard let source else { return }
            let jobID = jobID
            let page = page
            image = await Task.detached(priority: .userInitiated) {
                ReconImaging.reviewImage(jobID: jobID, page: page, source: source)
            }.value
        }
    }
}
