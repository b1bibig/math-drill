import SwiftUI
import SwiftData
import PencilKit

/// The main screen: one PDF page with ink written directly on it at 120Hz.
/// Pages switch on the same canvas (no `.id(pageIndex)`), and nothing above the canvas has gestures.
struct PDFWorkbookView: View {
    @Bindable var book: StudyBook

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @AppStorage(PrefKey.canvasShowDiagnostics) private var showDiagnostics = false
    @AppStorage(PrefKey.showTimer) private var showTimer = true

    @State private var canvas = WorkbookCanvasController()
    @State private var pageIndex: Int
    @State private var visit: PageVisitTimer?
    @State private var isPageJumpPresented = false
    @State private var isAnswerKeyPresented = false
    @State private var isLegacyPresented = false
    @State private var isConfirmingClear = false

    init(book: StudyBook) {
        _book = Bindable(book)
        let lastPage = max(0, book.pageCount - 1)
        _pageIndex = State(initialValue: min(max(0, book.lastPageIndex), lastPage))
    }

    private var breaks: BreakController { BreakController.shared }

    var body: some View {
        // Read here so Observation re-renders when a break starts or ends.
        let isOnBreak = breaks.isOnBreak
        VStack(spacing: 0) {
            WorkbookToolbar(title: book.title,
                            pageIndex: pageIndex,
                            pageCount: book.pageCount,
                            canvas: canvas,
                            isWhitened: $book.whitenByDefault,
                            visit: visit,
                            showsTimer: showTimer,
                            actions: toolbarActions)
            Divider()
            canvasArea
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .navigationBarBackButtonHidden(true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            canvas.setInputMode(AppPreferences.canvasInputMode, resetDetection: true)
            openPage(pageIndex)
        }
        .onDisappear {
            leavePage()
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
        .navigationDestination(isPresented: $isLegacyPresented) {
            BookDetailView(book: book)
        }
        .confirmationDialog("이 페이지의 필기를 모두 지울까요?",
                            isPresented: $isConfirmingClear,
                            titleVisibility: .visible) {
            Button("모두 지우기", role: .destructive) { canvas.clearPage() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("지운 필기는 되돌릴 수 없습니다.")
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
            if showDiagnostics {
                CanvasDiagnosticsHUD(diagnostics: canvas.diagnostics, inputMode: canvas.inputMode)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(.easeOut(duration: 0.2), value: canvas.toast)
    }

    private var toolbarActions: WorkbookToolbarActions {
        WorkbookToolbarActions(
            close: { dismiss() },
            previousPage: { goTo(pageIndex - 1) },
            nextPage: { goTo(pageIndex + 1) },
            openPageJump: { isPageJumpPresented = true },
            clearPage: { isConfirmingClear = true },
            openAnswerKey: { isAnswerKeyPresented = true },
            openLegacyProblems: { isLegacyPresented = true }
        )
    }

    // MARK: - Page lifecycle

    private func goTo(_ index: Int) {
        guard index != pageIndex, (0..<book.pageCount).contains(index) else { return }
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
        book.lastPageIndex = target
        book.lastOpenedAt = now
        pageIndex = target

        let newVisit = PageVisitTimer(pageWork: work, openedAt: now)
        if breaks.isOnBreak || scenePhase != .active {
            newVisit.pause(at: now)
        }
        canvas.onDrawingChanged = { [weak newVisit] drawing in
            newVisit?.observe(drawing)
        }
        canvas.onSaved = { [weak newVisit] drawing in
            newVisit?.refreshPageTotals(from: drawing)
        }
        canvas.show(WorkbookPage(pdfRelativePath: book.pdfRelativePath,
                                 cacheKey: book.id.uuidString,
                                 pageIndex: target,
                                 drawingRelativePath: drawingPath,
                                 whitened: book.whitenByDefault))
        visit = newVisit
        try? modelContext.save()
    }

    /// Saves the ink, closes timing and counts the page toward the next break if this visit finished it.
    private func leavePage() {
        guard let current = visit else { return }
        canvas.flush()
        canvas.onDrawingChanged = nil
        canvas.onSaved = nil
        visit = nil

        let work = current.pageWork
        if current.finish(drawing: canvas.drawing) {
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
