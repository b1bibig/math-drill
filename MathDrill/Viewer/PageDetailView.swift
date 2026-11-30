import SwiftUI
import SwiftData

struct PageDetailView: View {
    let book: StudyBook

    @Environment(\.modelContext) private var modelContext
    @State private var pageIndex: Int
    @State private var pageImage: UIImage?
    @State private var displayImage: UIImage?
    @State private var showWhitened: Bool
    @State private var regions: [EditableRegion] = []
    @State private var savedRegions: [EditableRegion] = []
    @State private var selectedID: UUID?
    @State private var isCropMode = false
    @State private var isSegmenting = false
    @State private var segmentTask: Task<Void, Never>?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    init(book: StudyBook, initialPageIndex: Int) {
        self.book = book
        _pageIndex = State(initialValue: initialPageIndex)
        _showWhitened = State(initialValue: book.whitenByDefault)
    }

    private var hasUnsavedChanges: Bool { regions != savedRegions }

    var body: some View {
        VStack(spacing: 0) {
            editorArea
            Divider()
            PageInspectorBar(regions: $regions,
                             selectedID: $selectedID,
                             statusMessage: statusMessage,
                             hasUnsavedChanges: hasUnsavedChanges,
                             onSave: { save() })
        }
        .navigationTitle("\(pageIndex + 1) / \(book.pageCount)쪽")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .task(id: pageIndex) { await loadPage() }
        .onChange(of: showWhitened) { _, newValue in
            book.whitenByDefault = newValue
            Task { await loadDisplayImage() }
        }
        .onDisappear {
            segmentTask?.cancel()
            saveIfNeeded()
        }
        .alert("오류", isPresented: errorBinding) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var editorArea: some View {
        if let displayImage {
            RegionEditorView(image: displayImage,
                             regions: $regions,
                             selectedID: $selectedID,
                             isDrawingEnabled: isCropMode,
                             makeNumber: { nextManualNumber() })
                .padding(12)
                .overlay(alignment: .top) { segmentingBanner }
        } else {
            ProgressView("페이지 렌더링 중…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var segmentingBanner: some View {
        if isSegmenting {
            HStack(spacing: 8) {
                ProgressView()
                Text("AI가 이 페이지를 분할하는 중…")
                Button("취소") { segmentTask?.cancel() }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 8)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $showWhitened) {
                Label("미백", systemImage: "sun.max")
            }
            .toggleStyle(.button)

            Toggle(isOn: $isCropMode) {
                Label("수동 크롭", systemImage: "crop")
            }
            .toggleStyle(.button)

            Button {
                runSegmentation()
            } label: {
                Label("이 페이지 AI 분할", systemImage: "wand.and.rectangle")
            }
            .disabled(isSegmenting || pageImage == nil)

            Button {
                goToPage(pageIndex - 1)
            } label: {
                Label("이전 쪽", systemImage: "chevron.left")
            }
            .disabled(pageIndex <= 0)

            Button {
                goToPage(pageIndex + 1)
            } label: {
                Label("다음 쪽", systemImage: "chevron.right")
            }
            .disabled(pageIndex >= book.pageCount - 1)
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    // MARK: - Loading

    private func loadPage() async {
        selectedID = nil
        statusMessage = nil
        let loaded = book.problems(onPage: pageIndex).map { EditableRegion(problem: $0) }
        regions = loaded
        savedRegions = loaded
        pageImage = await ProblemCropService.pageImage(for: book, pageIndex: pageIndex)
        await loadDisplayImage()
        book.lastPageIndex = pageIndex
    }

    private func loadDisplayImage() async {
        if showWhitened {
            displayImage = await ProblemCropService.pageImage(for: book, pageIndex: pageIndex, whitened: true) ?? pageImage
        } else {
            displayImage = pageImage
        }
    }

    // MARK: - Actions

    private func nextManualNumber() -> String {
        "\(pageIndex + 1)-\(regions.count + 1)"
    }

    private func goToPage(_ index: Int) {
        guard index >= 0, index < book.pageCount else { return }
        segmentTask?.cancel()
        saveIfNeeded()
        pageIndex = index
    }

    private func saveIfNeeded() {
        if hasUnsavedChanges { save() }
    }

    private func save() {
        guard let pageImage else { return }
        do {
            try ProblemCropService.apply(regions: regions,
                                         book: book,
                                         pageIndex: pageIndex,
                                         pageImage: pageImage,
                                         context: modelContext)
            let reloaded = book.problems(onPage: pageIndex).map { EditableRegion(problem: $0) }
            regions = reloaded
            savedRegions = reloaded
            selectedID = nil
            statusMessage = "저장됨 · 문제 \(reloaded.count)개"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runSegmentation() {
        guard let pageImage else { return }
        segmentTask?.cancel()
        segmentTask = Task {
            isSegmenting = true
            defer { isSegmenting = false }
            do {
                let client = try OpenAIClient.fromSettings()
                let model = try APIConfiguration.requireOCRModel()
                let (candidates, result) = try await PageSegmenter.segment(pageImage: pageImage,
                                                                         client: client,
                                                                         model: model)
                UsageRecorder.record(result, purpose: .segmentation, in: modelContext)
                guard !Task.isCancelled else { return }
                let refined = ProblemCropService.refine(candidates, pageImage: pageImage)
                regions.append(contentsOf: refined.map { EditableRegion(candidate: $0) })
                statusMessage = refined.isEmpty
                    ? "문제를 찾지 못했습니다."
                    : "후보 \(refined.count)개 — 드래그로 조정한 뒤 저장하세요."
            } catch {
                if !Task.isCancelled {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct PageInspectorBar: View {
    @Binding var regions: [EditableRegion]
    @Binding var selectedID: UUID?
    let statusMessage: String?
    let hasUnsavedChanges: Bool
    let onSave: () -> Void

    private var selectedRegion: EditableRegion? {
        guard let selectedID else { return nil }
        return regions.first { $0.id == selectedID }
    }

    /// Looks the region up by id on every access; an index-based binding can outlive a deletion and crash.
    private func binding(for region: EditableRegion) -> Binding<EditableRegion> {
        let id = region.id
        return Binding(
            get: { regions.first { $0.id == id } ?? region },
            set: { newValue in
                if let index = regions.firstIndex(where: { $0.id == id }) {
                    regions[index] = newValue
                }
            }
        )
    }

    var body: some View {
        HStack(spacing: 16) {
            if let region = selectedRegion {
                SelectedRegionControls(region: binding(for: region)) {
                    selectedID = nil
                    regions.removeAll { $0.id == region.id }
                }
            } else {
                Text(statusMessage ?? "영역을 탭해 선택 · 수동 크롭을 켜고 드래그해 새 문제 추가")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button {
                onSave()
            } label: {
                Label("저장", systemImage: "checkmark.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!hasUnsavedChanges)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }
}

private struct SelectedRegionControls: View {
    @Binding var region: EditableRegion
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("번호")
                .font(.callout)
            TextField("번호", text: $region.number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
            Toggle("서술형(단계)", isOn: $region.isMultiStep)
                .fixedSize()
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("삭제", systemImage: "trash")
            }
        }
    }
}
