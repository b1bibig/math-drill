import SwiftUI
import SwiftData
import PencilKit

/// How the workbook was opened.
enum WorkbookMode {
    case normal
    /// Re-solve one queued problem on a blank layer over its page; only that number is graded.
    case review(ReviewItem)
}

/// The main screen: one PDF page with ink written directly on it at 120Hz.
/// Pages switch on the same canvas (no `.id(pageIndex)`), and nothing above the canvas has gestures.
struct PDFWorkbookView: View {
    @Bindable var book: StudyBook
    let mode: WorkbookMode

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @AppStorage(PrefKey.canvasShowDiagnostics) private var showDiagnostics = false
    @AppStorage(PrefKey.showTimer) private var showTimer = true
    @AppStorage(PrefKey.workbookShowBadges) private var showBadges = true

    @State private var canvas = WorkbookCanvasController()
    @State private var pageIndex: Int
    @State private var visit: PageVisitTimer?
    @State private var pageWork: PageWork?
    @State private var isPageJumpPresented = false
    @State private var isAnswerKeyPresented = false
    @State private var isLegacyPresented = false
    @State private var isConfirmingClear = false
    @State private var isInspectorOpen = false
    @State private var isInspectorCollapsed = false
    @State private var inspectorTab: InspectorTab = .grading
    @State private var focusedResultID: UUID?
    @State private var showsOriginalInk = false
    /// Hints opened before this instant don't count against a review attempt.
    @State private var sessionStart = Date()
    /// v1.1: the variant test being opened (pushed on the same navigation stack).
    @State private var variantLaunch: VariantLaunch?

    init(book: StudyBook, mode: WorkbookMode = .normal, startPageIndex: Int? = nil) {
        _book = Bindable(book)
        self.mode = mode
        let lastPage = max(0, book.pageCount - 1)
        var start = startPageIndex ?? book.lastPageIndex
        if case .review(let item) = mode, let page = item.pageIndex {
            start = page
        }
        _pageIndex = State(initialValue: min(max(0, start), lastPage))
    }

    private var breaks: BreakController { BreakController.shared }
    private var center: PageGradingCenter { PageGradingCenter.shared }

    private var reviewItem: ReviewItem? {
        if case .review(let item) = mode { return item }
        return nil
    }

    private var reviewTarget: ReviewTarget? {
        guard let item = reviewItem, let label = item.numberLabel, let bookID = item.bookID,
              let page = item.pageIndex else { return nil }
        let key = item.problemKey ?? PageWork.problemKey(bookID: bookID, pageIndex: page, number: label)
        return ReviewTarget(numberLabel: label, problemKey: key)
    }

    private var isGradingThisPage: Bool {
        guard let pageWork else { return false }
        return center.isGrading(pageKey: pageWork.pageKey)
    }

    var body: some View {
        // Read here so Observation re-renders when a break starts or ends.
        let isOnBreak = breaks.isOnBreak
        VStack(spacing: 0) {
            WorkbookToolbar(title: reviewTarget.map { "복습 · \($0.numberLabel)번 · \(book.title)" } ?? book.title,
                            pageIndex: pageIndex,
                            pageCount: book.pageCount,
                            canvas: canvas,
                            isWhitened: $book.whitenByDefault,
                            visit: visit,
                            showsTimer: showTimer,
                            showsBadges: $showBadges,
                            grading: gradingState,
                            actions: toolbarActions)
            Divider()
            if let reviewItem {
                ReviewModeBar(item: reviewItem,
                              showsOriginalInk: $showsOriginalInk,
                              focusTarget: focusReviewTarget)
                Divider()
            }
            workArea
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .navigationBarBackButtonHidden(true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            canvas.setInputMode(AppPreferences.canvasInputMode, resetDetection: true)
            canvas.setBadgesVisible(showBadges)
            canvas.onBadgeTapped = { id in
                badgeTapped(id)
            }
            openPage(pageIndex)
            if reviewItem != nil {
                focusReviewTarget()
            }
        }
        .onDisappear {
            leavePage()
            canvas.onBadgeTapped = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: scenePhase) { _, phase in
            handleScenePhase(phase)
        }
        .onChange(of: isOnBreak) { _, onBreak in
            if onBreak {
                canvas.flush()
                visit?.pause()
                try? modelContext.save()
            } else if scenePhase == .active {
                visit?.resume()
            }
        }
        .onChange(of: book.whitenByDefault) { _, whitened in
            canvas.setWhitened(whitened)
        }
        .onChange(of: showBadges) { _, visible in
            canvas.setBadgesVisible(visible)
        }
        .onChange(of: showsOriginalInk) { _, visible in
            canvas.setGhostVisible(visible)
        }
        .onChange(of: center.revision) { _, _ in
            refreshBadges()
        }
        .sheet(isPresented: $isPageJumpPresented) {
            PageJumpSheet(pageCount: book.pageCount,
                          currentIndex: pageIndex,
                          inkPages: book.pageIndexesWithInk,
                          onSelect: { goTo($0) })
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isAnswerKeyPresented) {
            AnswerKeySheet(book: book)
        }
        .sheet(isPresented: $isLegacyPresented) {
            LegacyProblemsSheet(book: book)
        }
        .navigationDestination(item: $variantLaunch) { launch in
            VariantLaunchView(book: book, pageIndex: launch.pageIndex, numberLabel: launch.numberLabel)
        }
        .confirmationDialog(reviewItem == nil ? "이 페이지의 필기를 모두 지울까요?" : "복습 필기를 모두 지울까요?",
                            isPresented: $isConfirmingClear,
                            titleVisibility: .visible) {
            Button("모두 지우기", role: .destructive) { canvas.clearPage() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("지운 필기는 되돌릴 수 없습니다.")
        }
    }

    // MARK: - Layout

    /// Landscape: inspector as a 360pt side panel. Portrait: bottom drawer (40%, collapsible).
    /// `AnyLayout` keeps the canvas's identity when the orientation or the panel changes.
    private var workArea: some View {
        GeometryReader { proxy in
            let isWide = proxy.size.width > proxy.size.height
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                canvasArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if isInspectorOpen {
                    inspector(isWide: isWide)
                        .frame(width: isWide ? 360 : nil,
                               height: isWide ? nil : (isInspectorCollapsed ? 52 : max(220, proxy.size.height * 0.4)))
                        .overlay(alignment: isWide ? .leading : .top) {
                            Rectangle()
                                .fill(Color(.separator))
                                .frame(width: isWide ? 1 : nil, height: isWide ? nil : 1)
                        }
                }
            }
        }
    }

    private var canvasArea: some View {
        ZStack(alignment: .top) {
            Color(.systemGray5)
                .ignoresSafeArea(edges: .bottom)
            WorkbookCanvasRepresentable(controller: canvas)
                .ignoresSafeArea(edges: .bottom)
            overlays
                .allowsHitTesting(false)
        }
    }

    /// Display-only layers; none of them may take touches away from the canvas.
    private var overlays: some View {
        ZStack(alignment: .top) {
            if let toast = canvas.toast {
                Text(toast)
                    .font(.callout.bold())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 12)
                    .transition(.opacity)
            }
            if canvas.isPageImageLoading {
                ProgressView()
                    .padding(.top, 60)
            }
            if let pageWork, let stage = center.stage(for: pageWork.pageKey), !isInspectorOpen {
                Label(stage.label, systemImage: "hourglass")
                    .font(.caption.bold())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 12)
            }
            if showDiagnostics {
                CanvasDiagnosticsHUD(diagnostics: canvas.diagnostics, inputMode: canvas.inputMode)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(.easeOut(duration: 0.2), value: canvas.toast)
    }

    private func inspector(isWide: Bool) -> some View {
        PageInspectorPanel(book: book,
                           work: pageWork,
                           pageIndex: pageIndex,
                           reviewTarget: reviewTarget,
                           tab: $inspectorTab,
                           focusedResultID: $focusedResultID,
                           isCollapsed: $isInspectorCollapsed,
                           isCompact: !isWide,
                           actions: PageInspectorActions(
                               grade: { gradePage() },
                               focus: { box in canvas.focus(on: box) },
                               close: { isInspectorOpen = false },
                               currentInk: {
                                   canvas.flush()
                                   return (canvas.drawing, canvas.pageSize)
                               },
                               openVariant: { result in
                                   variantLaunch = VariantLaunch(pageIndex: result.pageIndex,
                                                                 numberLabel: result.numberLabel)
                               }))
    }

    private var gradingState: WorkbookGradingState {
        WorkbookGradingState(gradeTitle: reviewTarget.map { "\($0.numberLabel)번 채점" } ?? "이 페이지 채점",
                             isGrading: isGradingThisPage,
                             canGrade: pageWork != nil && (reviewItem == nil || reviewTarget != nil),
                             isInspectorOpen: isInspectorOpen,
                             isNavigationLocked: reviewItem != nil,
                             hasLegacyProblems: !book.problems.isEmpty)
    }

    private var toolbarActions: WorkbookToolbarActions {
        WorkbookToolbarActions(
            close: { dismiss() },
            previousPage: { goTo(pageIndex - 1) },
            nextPage: { goTo(pageIndex + 1) },
            openPageJump: { isPageJumpPresented = true },
            clearPage: { isConfirmingClear = true },
            openAnswerKey: { isAnswerKeyPresented = true },
            openLegacyProblems: { isLegacyPresented = true },
            gradePage: { gradePage() },
            openHints: { openInspector(.hint) },
            toggleInspector: {
                if isInspectorOpen {
                    isInspectorOpen = false
                } else {
                    openInspector(inspectorTab)
                }
            },
            openVariantTest: reviewItem == nil ? {
                variantLaunch = VariantLaunch(pageIndex: pageIndex, numberLabel: focusedNumberLabel)
            } : nil
        )
    }

    /// The number of the result focused in the panel, to preselect it for a variant test.
    private var focusedNumberLabel: String? {
        guard let focusedResultID else { return nil }
        return displayedGrading?.results?.first { $0.id == focusedResultID }?.numberLabel
    }

    private func openInspector(_ tab: InspectorTab) {
        inspectorTab = tab
        isInspectorCollapsed = false
        isInspectorOpen = true
    }

    // MARK: - Grading

    /// The grading whose results the badges and panel show: the review attempt in review mode.
    private var displayedGrading: PageGrading? {
        guard let pageWork else { return nil }
        if let reviewTarget {
            return pageWork.latestReviewGrading(problemKey: reviewTarget.problemKey)
        }
        return pageWork.latestPageGrading
    }

    private func gradePage() {
        guard let work = pageWork, !center.isGrading(pageKey: work.pageKey) else { return }
        canvas.flush()
        let drawing = canvas.drawing
        guard !drawing.strokes.isEmpty else {
            canvas.showToast(PageGradingError.noInk.localizedDescription)
            return
        }
        let scope: PageGradingJob.Scope
        if reviewItem != nil {
            // Review mode grades only the queued number on the review layer.
            guard let target = reviewTarget else { return }
            scope = .review(numbers: [target.numberLabel])
        } else {
            scope = .page
        }
        let job = PageGradingJob(book: book,
                                 pageWork: work,
                                 drawing: drawing,
                                 scope: scope,
                                 hintsSince: reviewItem == nil ? nil : sessionStart)
        visit?.markGraded()
        focusedResultID = nil
        openInspector(.grading)
        let item = reviewItem
        let target = reviewTarget
        let controller = canvas
        center.grade(job, context: modelContext) {
            guard let item, let target else { return }
            controller.showToast(Self.reviewOutcome(item: item, work: work, target: target))
        }
    }

    /// Toast after a review grading; `ReviewScheduler.apply(result:)` already ran inside the service.
    private static func reviewOutcome(item: ReviewItem, work: PageWork, target: ReviewTarget) -> String {
        guard let result = work.latestReviewGrading(problemKey: target.problemKey)?.results?
            .first(where: { $0.problemKey == target.problemKey }) else {
            return "\(target.numberLabel)번 풀이를 찾지 못했습니다"
        }
        let mark = result.displayVerdict?.mark ?? "–"
        if item.isGraduated {
            return "\(target.numberLabel)번 \(mark) · 복습 졸업!"
        }
        return "\(target.numberLabel)번 \(mark) · 다음 복습 \(item.dueAt.formatted(.dateTime.month().day()))"
    }

    private func refreshBadges() {
        guard let grading = displayedGrading else {
            canvas.setBadges([])
            return
        }
        let badges = grading.sortedResults.compactMap { result -> PageBadge? in
            guard result.attempted, let box = result.bbox ?? result.inkBBox else { return nil }
            let verdict = result.displayVerdict ?? .pending
            return PageBadge(id: result.id, box: box, mark: verdict.mark, color: verdict.uiTint)
        }
        canvas.setBadges(badges)
    }

    private func badgeTapped(_ id: UUID) {
        guard let result = displayedGrading?.results?.first(where: { $0.id == id }) else { return }
        focusedResultID = id
        openInspector(.grading)
        if let box = result.focusBox {
            canvas.focus(on: box)
        }
    }

    /// Review mode: zoom to the queued problem (latest page grading's box, else the legacy crop's box).
    private func focusReviewTarget() {
        guard let reviewTarget, let pageWork else { return }
        var fromGrading: NormalizedRect?
        for grading in pageWork.sortedGradings.reversed() {
            if let box = grading.results?.first(where: { $0.problemKey == reviewTarget.problemKey })?.focusBox {
                fromGrading = box
                break
            }
        }
        if let box = fromGrading ?? reviewItem?.problem?.bbox {
            canvas.focus(on: box)
        }
    }

    // MARK: - Page lifecycle

    private func goTo(_ index: Int) {
        guard reviewItem == nil, index != pageIndex, (0..<book.pageCount).contains(index) else { return }
        leavePage()
        openPage(index)
    }

    private func openPage(_ index: Int) {
        guard book.pageCount > 0, visit == nil else { return }
        let target = min(max(0, index), book.pageCount - 1)
        let now = Date()
        let work = PageWorkStore.fetchOrCreate(book: book, pageIndex: target, context: modelContext)
        let drawingPath = work.drawingRelativePath ?? PageWork.drawingPath(bookID: book.id, pageIndex: target)
        work.drawingRelativePath = drawingPath
        work.lastOpenedAt = now
        pageIndex = target
        pageWork = work
        focusedResultID = nil

        let newVisit = PageVisitTimer(pageWork: work, openedAt: now)
        if breaks.isOnBreak || scenePhase != .active {
            newVisit.pause(at: now)
        }
        canvas.onDrawingChanged = { [weak newVisit] drawing in
            newVisit?.observe(drawing)
        }

        if let reviewItem {
            // The review layer is separate ink: it must never overwrite the page's timing totals.
            canvas.onSaved = nil
            canvas.show(WorkbookPage(pdfRelativePath: book.pdfRelativePath,
                                     cacheKey: book.id.uuidString,
                                     pageIndex: target,
                                     drawingRelativePath: reviewLayerPath(for: reviewItem),
                                     whitened: book.whitenByDefault,
                                     ghostDrawingRelativePath: drawingPath))
            canvas.setGhostVisible(showsOriginalInk)
        } else {
            book.lastPageIndex = target
            book.lastOpenedAt = now
            canvas.onSaved = { [weak newVisit] drawing in
                newVisit?.refreshPageTotals(from: drawing)
            }
            canvas.show(WorkbookPage(pdfRelativePath: book.pdfRelativePath,
                                     cacheKey: book.id.uuidString,
                                     pageIndex: target,
                                     drawingRelativePath: drawingPath,
                                     whitened: book.whitenByDefault))
        }
        visit = newVisit
        refreshBadges()
        try? modelContext.save()
    }

    /// One blank layer per review round: the path carries `reviewCount`, which grows each time a due review is
    /// graded, so the next round starts empty while an unfinished one is kept.
    private func reviewLayerPath(for item: ReviewItem) -> String {
        let bookID = item.bookID ?? book.id
        let path = "\(PageWork.drawingFolder(bookID: bookID))/review-\(item.id.uuidString)-\(item.reviewCount).drawing"
        if item.reviewDrawingRelativePath != path {
            FileStore.delete(item.reviewDrawingRelativePath)
            item.reviewDrawingRelativePath = path
        }
        return path
    }

    /// Saves the ink, closes timing and counts the page toward the next break if this visit finished it.
    private func leavePage() {
        guard let current = visit else { return }
        canvas.flush()
        canvas.onDrawingChanged = nil
        canvas.onSaved = nil
        visit = nil

        let work = current.pageWork
        let finished: Bool
        if reviewItem != nil {
            // Close an open pause only; page totals come from the page's own ink, not the review layer.
            current.resume()
            finished = current.gradedThisVisit
        } else {
            finished = current.finish(drawing: canvas.drawing)
        }
        if finished {
            if work.completedAt == nil {
                work.completedAt = Date()
            }
            breaks.recordPageCompletion(pageKey: work.pageKey, pageWorkID: work.id)
        }
        try? modelContext.save()
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            if !breaks.isOnBreak {
                visit?.resume()
            }
            return
        }
        visit?.pause()
        canvas.flush()
        try? modelContext.save()
        if phase == .background {
            DrawingStore.shared.waitUntilWritten()
        }
    }
}

/// A variant test request from the workbook (v1.1).
struct VariantLaunch: Identifiable, Hashable {
    let id = UUID()
    let pageIndex: Int
    let numberLabel: String?
}

// MARK: - Review mode bar

private struct ReviewModeBar: View {
    let item: ReviewItem
    @Binding var showsOriginalInk: Bool
    let focusTarget: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(Color.accentColor)
            Text("복습 · p.\((item.pageIndex ?? 0) + 1) · \(item.numberLabel ?? "?")번")
                .font(.callout.bold())
            TagLabel(text: item.reason.label, color: item.reason.tint)
            if let snippet = item.diagnosisSnippet {
                Text(snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle(isOn: $showsOriginalInk) {
                Label("원래 풀이 보기", systemImage: "eye")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            Button(action: focusTarget) {
                Label("문항으로 이동", systemImage: "scope")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08))
    }
}

// MARK: - Legacy problems (read-only)

/// v0.x cropped problems of this book, kept as data and shown read-only.
private struct LegacyProblemsSheet: View {
    let book: StudyBook
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(book.sortedProblems) { problem in
                LegacyProblemRow(problem: problem)
            }
            .overlay {
                if book.problems.isEmpty {
                    ContentUnavailableView("이전 문제가 없습니다", systemImage: "rectangle.stack")
                }
            }
            .navigationTitle("이전 문제 (읽기 전용)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
            }
        }
    }
}

private struct LegacyProblemRow: View {
    let problem: ProblemItem
    @State private var image: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(problem.displayTitle)
                    .font(.headline)
                Spacer()
                if let official = problem.officialAnswer {
                    Text("정답 \(official)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.vertical, 4)
        .task(id: problem.id) {
            image = await ProblemImageLoader.load(relativePath: problem.imageRelativePath, maxLongSide: 900)
        }
    }
}
