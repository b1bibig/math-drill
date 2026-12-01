import SwiftUI
import PhotosUI
import VisionKit

/// Step 1: photos (Photos library, ordered, or document scanner) → per photo 단면/양면 + split line → confirm the
/// call count → start. Also lists earlier jobs for the same target so an interrupted run can be resumed for free.
struct ReconSourcePickerView: View {
    let target: ReconTarget
    let appendTitle: String?
    let onStart: (ReconJob) -> Void
    let onResume: (ReconJob) -> Void

    @State private var job: ReconJob
    @State private var savedJobs: [ReconJob] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isScannerPresented = false
    @State private var isImporting = false
    @State private var isStartConfirmPresented = false
    @State private var jobPendingDeletion: ReconJob?
    @State private var errorMessage: String?
    @State private var thumbnails: [UUID: UIImage] = [:]

    static let maxPhotos = 30
    private let columns = [GridItem(.adaptive(minimum: 300, maximum: 420), spacing: 20)]

    init(target: ReconTarget, appendTitle: String?, onStart: @escaping (ReconJob) -> Void, onResume: @escaping (ReconJob) -> Void) {
        self.target = target
        self.appendTitle = appendTitle
        self.onStart = onStart
        self.onResume = onResume
        _job = State(initialValue: ReconJob(target: target))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                intro
                if !savedJobs.isEmpty { savedJobsSection }
                photosSection
                noteSection
            }
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) { startBar }
        .navigationTitle(appendTitle.map { "‘\($0)’에 이어붙이기" } ?? "사진 AI 조판")
        .navigationBarTitleDisplayMode(.inline)
        .task { reloadSavedJobs() }
        .onChange(of: pickerItems) { _, items in importPicked(items) }
        .fullScreenCover(isPresented: $isScannerPresented) {
            DocumentScanner { outcome in
                isScannerPresented = false
                handleScan(outcome)
            }
            .ignoresSafeArea()
        }
        .alert("조판을 시작할까요?", isPresented: $isStartConfirmPresented) {
            Button("시작") { start() }
            Button("취소", role: .cancel) {}
        } message: {
            Text(ReconPlanning.confirmationMessage(pageCount: ReconPlanning.callCount(for: job.sources), model: ocrModelName))
        }
        .confirmationDialog("이 작업을 지울까요?", isPresented: deletionBinding, titleVisibility: .visible) {
            Button("삭제", role: .destructive) { deletePendingJob() }
            Button("취소", role: .cancel) { jobPendingDeletion = nil }
        } message: {
            Text("가져온 사진과 지금까지 조판한 결과가 지워집니다. 다시 만들려면 모델을 다시 호출해야 합니다.")
        }
        .alert("오류", isPresented: errorBinding) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Sections

    private var intro: some View {
        Text("문제집 사진을 OCR 모델(Haiku Vision)이 쪽마다 다시 조판해 A4 PDF로 만듭니다. 펼친 두 쪽을 한 장에 찍었다면 ‘양면’으로 바꾸고 분할선을 가운데(제본선)에 맞추세요. 양면 사진은 쪽마다 따로 호출해 해상도를 확보합니다.")
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private var savedJobsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("이전 작업").font(.headline)
            ForEach(savedJobs) { saved in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(saved.createdAt.formatted(date: .abbreviated, time: .shortened))
                        Text(savedJobSummary(saved))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("이어서") { resume(saved) }
                        .buttonStyle(.bordered)
                    Button(role: .destructive) {
                        jobPendingDeletion = saved
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                }
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var photosSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("사진 \(job.sources.count)장").font(.headline)
                if isImporting { ProgressView().padding(.leading, 4) }
                Spacer()
                PhotosPicker(selection: $pickerItems,
                             maxSelectionCount: max(1, Self.maxPhotos - job.sources.count),
                             selectionBehavior: .ordered,
                             matching: .images) {
                    Label("사진 선택", systemImage: "photo.on.rectangle")
                }
                .disabled(isImporting || job.sources.count >= Self.maxPhotos)
                Button {
                    isScannerPresented = true
                } label: {
                    Label("스캔", systemImage: "doc.viewfinder")
                }
                .disabled(isImporting || !VNDocumentCameraViewController.isSupported)
            }
            .buttonStyle(.bordered)

            if job.sources.isEmpty {
                ContentUnavailableView("사진이 없습니다",
                                       systemImage: "photo.stack",
                                       description: Text("찍은 순서대로 고르면 그 순서가 쪽 순서가 됩니다."))
                    .frame(maxWidth: .infinity)
            } else {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(Array(job.sources.enumerated()), id: \.element.id) { index, source in
                        sourceCard(index: index, source: source)
                    }
                }
            }
        }
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("모델에게 덧붙일 메모 (선택)").font(.headline)
            TextField("예: 문제 001~012만, 해설 칸은 무시", text: $job.scopeNote, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .onSubmit { persistDraft() }
        }
    }

    private var startBar: some View {
        let calls = ReconPlanning.callCount(for: job.sources)
        return HStack {
            Text(calls == 0 ? "사진을 추가하세요" : "\(calls)쪽 → \(ocrModelName) \(calls)회 호출")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                isStartConfirmPresented = true
            } label: {
                Label("조판 시작", systemImage: "wand.and.stars")
            }
            .buttonStyle(.borderedProminent)
            .disabled(calls == 0 || isImporting)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func sourceCard(index: Int, source: ReconSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemBackground))
                if let image = thumbnails[source.id] {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .overlay {
                            if source.layout == .spread {
                                ReconSplitOverlay(fraction: splitBinding(for: source.id))
                            }
                        }
                } else {
                    ProgressView()
                }
            }
            .frame(height: 300)
            .task(id: source.id) { await loadThumbnail(source) }

            HStack {
                Text("\(index + 1)").font(.headline.monospacedDigit())
                Picker("면", selection: layoutBinding(for: source.id)) {
                    ForEach(ReconLayout.allCases, id: \.self) { layout in
                        Text(layout.label).tag(layout)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 160)
                Spacer()
                Button { move(source.id, by: -1) } label: { Image(systemName: "arrow.left") }
                    .disabled(index == 0)
                Button { move(source.id, by: 1) } label: { Image(systemName: "arrow.right") }
                    .disabled(index == job.sources.count - 1)
                Button(role: .destructive) { remove(source.id) } label: { Image(systemName: "trash") }
            }
            .buttonStyle(.borderless)
        }
    }

    // MARK: - Bindings

    private var ocrModelName: String {
        AppPreferences.ocrModel.isEmpty ? "OCR 모델" : AppPreferences.ocrModel
    }

    private func layoutBinding(for id: UUID) -> Binding<ReconLayout> {
        Binding(get: { job.sources.first { $0.id == id }?.layout ?? .single },
                set: { newValue in
                    guard let index = job.sources.firstIndex(where: { $0.id == id }) else { return }
                    job.sources[index].layout = newValue
                    persistDraft()
                })
    }

    private func splitBinding(for id: UUID) -> Binding<Double> {
        Binding(get: { job.sources.first { $0.id == id }?.splitFraction ?? 0.5 },
                set: { newValue in
                    guard let index = job.sources.firstIndex(where: { $0.id == id }) else { return }
                    job.sources[index].splitFraction = ReconSplit.clampSplit(newValue)
                })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private var deletionBinding: Binding<Bool> {
        Binding(get: { jobPendingDeletion != nil }, set: { if !$0 { jobPendingDeletion = nil } })
    }

    // MARK: - Actions

    private func importPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []
        isImporting = true
        let jobID = job.id
        Task {
            defer { isImporting = false }
            var failures = 0
            for item in items {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { failures += 1; continue }
                    let source = try await Task.detached(priority: .userInitiated) {
                        try ReconImaging.storeSource(data: data, jobID: jobID)
                    }.value
                    job.sources.append(source)
                    persistDraft()
                } catch {
                    failures += 1
                }
            }
            if failures > 0 { errorMessage = "사진 \(failures)장을 불러오지 못했습니다." }
        }
    }

    private func handleScan(_ outcome: DocumentScanner.Outcome) {
        switch outcome {
        case .cancelled:
            return
        case .failed(let message):
            errorMessage = message
        case .finished(let images):
            isImporting = true
            let jobID = job.id
            let room = max(0, Self.maxPhotos - job.sources.count)
            Task {
                defer { isImporting = false }
                for image in images.prefix(room) {
                    do {
                        let source = try await Task.detached(priority: .userInitiated) {
                            try ReconImaging.storeSource(image, jobID: jobID)
                        }.value
                        job.sources.append(source)
                        persistDraft()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    private func loadThumbnail(_ source: ReconSource) async {
        guard thumbnails[source.id] == nil else { return }
        let jobID = job.id
        let image = await Task.detached(priority: .userInitiated) {
            ReconImaging.thumbnail(jobID: jobID, source: source)
        }.value
        thumbnails[source.id] = image
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = job.sources.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard job.sources.indices.contains(target) else { return }
        job.sources.swapAt(index, target)
        persistDraft()
    }

    private func remove(_ id: UUID) {
        guard let index = job.sources.firstIndex(where: { $0.id == id }) else { return }
        let source = job.sources.remove(at: index)
        thumbnails[id] = nil
        try? FileManager.default.removeItem(at: ReconJobStore.fileURL(jobID: job.id, fileName: source.fileName))
        persistDraft()
    }

    private func persistDraft() {
        guard !job.sources.isEmpty else { return }
        try? ReconJobStore.save(job)
    }

    private func start() {
        job.rebuildPages()
        try? ReconJobStore.save(job)
        onStart(job)
    }

    private func resume(_ saved: ReconJob) {
        if saved.started {
            onResume(saved)
        } else {
            if job.sources.isEmpty { ReconJobStore.delete(jobID: job.id) }
            thumbnails = [:]
            job = saved
            reloadSavedJobs()
        }
    }

    private func deletePendingJob() {
        guard let saved = jobPendingDeletion else { return }
        jobPendingDeletion = nil
        ReconJobStore.delete(jobID: saved.id)
        reloadSavedJobs()
    }

    private func reloadSavedJobs() {
        savedJobs = ReconJobStore.list().filter { $0.target == target && $0.id != job.id }
    }

    private func savedJobSummary(_ saved: ReconJob) -> String {
        let photos = "사진 \(saved.sources.count)장"
        guard saved.started else { return photos + " · 시작 전" }
        let done = saved.pages.filter { $0.status == .done }.count
        return photos + " · 조판 \(done)/\(saved.pages.count)쪽"
    }
}

/// Draggable gutter line for a spread photo; the tinted band is the overlap each half also gets.
struct ReconSplitOverlay: View {
    @Binding var fraction: Double

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let x = width * fraction
            let bleed = width * ReconSplit.defaultOverlap
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.yellow.opacity(0.22))
                    .frame(width: bleed * 2, height: geometry.size.height)
                    .offset(x: x - bleed)
                    .allowsHitTesting(false)
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: geometry.size.height)
                    .offset(x: x - 1.5)
                    .allowsHitTesting(false)
                Image(systemName: "arrow.left.and.right.circle.fill")
                    .font(.title)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .offset(x: x - 16, y: geometry.size.height / 2 - 16)
                    .allowsHitTesting(false)
                Color.clear
                    .frame(width: 56, height: geometry.size.height)
                    .contentShape(Rectangle())
                    .offset(x: x - 28)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("reconSplit"))
                            .onChanged { value in
                                guard width > 0 else { return }
                                fraction = ReconSplit.clampSplit(Double(value.location.x / width))
                            }
                    )
            }
        }
        .coordinateSpace(name: "reconSplit")
    }
}
