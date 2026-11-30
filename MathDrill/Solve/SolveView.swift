import SwiftUI
import SwiftData
import PencilKit

/// Focus screen: cropped problem on top, PencilKit canvas below, timing recorded without buttons.
struct SolveView: View {
    let problems: [ProblemItem]

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(PrefKey.allowFingerDrawing) private var allowsFingerDrawing = false
    @AppStorage(PrefKey.showTimer) private var showTimer = true
    @AppStorage(PrefKey.problemPaneHeight) private var paneHeight: Double = 320

    @State private var index: Int
    @State private var session: SolveSession?
    @State private var canvasController = CanvasController()
    @State private var tool: CanvasTool = .pen(.black)
    @State private var displayMode: ProblemDisplayMode = .original
    @State private var isConfirmingClear = false
    @State private var dragStartHeight: Double?
    @State private var isHintPanelVisible = false
    @State private var revealedHintLevel = 0
    @State private var gradingAttempt: AttemptRecord?

    private static let minimumPaneHeight: Double = 140
    private static let minimumCanvasHeight: Double = 260
    /// Lets the grading sheet finish dismissing before a break cover may be presented from the root.
    private static let sheetDismissDelayNanoseconds: UInt64 = 450_000_000

    init(problems: [ProblemItem], startProblemID: UUID) {
        self.problems = problems
        _index = State(initialValue: problems.firstIndex { $0.id == startProblemID } ?? 0)
    }

    private var breaks: BreakController { BreakController.shared }
    private var grading: GradingCenter { GradingCenter.shared }

    private var currentProblem: ProblemItem? {
        problems.indices.contains(index) ? problems[index] : nil
    }

    private var canGoNext: Bool {
        index < problems.count - 1
    }

    private var title: String {
        guard let problem = currentProblem else { return "풀이" }
        return "\(problem.displayTitle)  (\(index + 1)/\(problems.count))"
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                if let problem = currentProblem {
                    ProblemPaneView(problem: problem, mode: $displayMode)
                        .frame(height: clampedPaneHeight(total: proxy.size.height))
                }
                resizeHandle(total: proxy.size.height)
                toolbarRow
                canvasArea
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $showTimer) {
                    Label("타이머 표시", systemImage: "timer")
                }
                .toggleStyle(.button)
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            startSession()
        }
        .onDisappear {
            finishSession(nextPageKey: nil)
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && !breaks.isOnBreak {
                session?.resume()
            } else {
                session?.pause()
            }
        }
        .onChange(of: breaks.isOnBreak) { _, isOnBreak in
            if isOnBreak {
                session?.pause()
            } else if scenePhase == .active {
                session?.resume()
            }
        }
        .onChange(of: tool) { _, newTool in
            canvasController.setTool(newTool)
        }
        .confirmationDialog("필기를 모두 지울까요?",
                            isPresented: $isConfirmingClear,
                            titleVisibility: .visible) {
            Button("모두 지우기", role: .destructive) { canvasController.clear() }
            Button("취소", role: .cancel) {}
        }
        .sheet(item: $gradingAttempt) { attempt in
            GradingSheet(attempt: attempt,
                         canGoNext: canGoNext,
                         onRetry: { grading.grade(attempt, context: modelContext) },
                         onNext: { dismissSheetThenGo(to: index + 1) },
                         onClose: { gradingAttempt = nil })
        }
    }

    private var canvasArea: some View {
        ZStack(alignment: .topTrailing) {
            PencilCanvasView(controller: canvasController, allowsFingerDrawing: allowsFingerDrawing)
            if isHintPanelVisible, let problem = currentProblem {
                HintPanelView(problem: problem,
                              revealedLevel: $revealedHintLevel,
                              currentDrawing: { canvasController.drawing },
                              onRevealed: { level in noteHintUsed(level) },
                              onClose: { isHintPanelVisible = false })
                    .padding(12)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: isHintPanelVisible)
    }

    private var toolbarRow: some View {
        HStack(spacing: 0) {
            SolveToolbar(tool: $tool,
                         allowsFingerDrawing: $allowsFingerDrawing,
                         isUneasy: session?.attempt.markedUneasy ?? false,
                         isHintPanelVisible: isHintPanelVisible,
                         submitState: submitState,
                         canGoPrevious: index > 0,
                         canGoNext: canGoNext,
                         actions: toolbarActions)
            if let session {
                ElapsedTimeBadge(session: session, isVisible: showTimer)
                    .background(Color(.secondarySystemBackground))
            }
        }
    }

    private var submitState: SubmitButtonState {
        guard let session, session.isSubmitted else { return .ready }
        if grading.isGrading(session.attempt) { return .grading }
        return .graded(session.attempt.verdict)
    }

    private var toolbarActions: SolveToolbarActions {
        SolveToolbarActions(
            undo: { canvasController.undo() },
            redo: { canvasController.redo() },
            clear: { isConfirmingClear = true },
            toggleUneasy: { session?.toggleUneasy() },
            hint: { isHintPanelVisible.toggle() },
            submit: { submit() },
            previous: { goTo(index - 1) },
            next: { goTo(index + 1) }
        )
    }

    private func resizeHandle(total: Double) -> some View {
        ZStack {
            Color(.systemBackground)
            Capsule()
                .fill(Color.secondary.opacity(0.5))
                .frame(width: 56, height: 5)
        }
        .frame(height: 16)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let start = dragStartHeight ?? clampedPaneHeight(total: total)
                    if dragStartHeight == nil { dragStartHeight = start }
                    paneHeight = clamp(start + Double(value.translation.height), total: total)
                }
                .onEnded { _ in dragStartHeight = nil }
        )
    }

    private func clampedPaneHeight(total: Double) -> Double {
        clamp(paneHeight, total: total)
    }

    private func clamp(_ height: Double, total: Double) -> Double {
        let upper = max(SolveView.minimumPaneHeight, total - SolveView.minimumCanvasHeight)
        return min(max(height, SolveView.minimumPaneHeight), upper)
    }

    // MARK: - Tutor

    private func noteHintUsed(_ level: Int) {
        guard let attempt = session?.attempt else { return }
        attempt.hintsUsed = max(attempt.hintsUsed, level)
    }

    /// First tap freezes the attempt and starts grading; later taps reopen the result.
    private func submit() {
        guard let session else { return }
        if !session.isSubmitted {
            session.submit(finalDrawing: canvasController.drawing)
            grading.grade(session.attempt, context: modelContext)
        } else if grading.failure(for: session.attempt) != nil && !grading.isGrading(session.attempt) {
            grading.grade(session.attempt, context: modelContext)
        }
        gradingAttempt = session.attempt
    }

    private func dismissSheetThenGo(to newIndex: Int) {
        gradingAttempt = nil
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: SolveView.sheetDismissDelayNanoseconds)
            goTo(newIndex)
        }
    }

    // MARK: - Session lifecycle

    private static func pageKey(of problem: ProblemItem) -> String {
        "\(problem.book?.id.uuidString ?? "-")#\(problem.pageIndex)"
    }

    private func startSession() {
        guard session == nil, let problem = currentProblem else { return }
        let newSession = SolveSession(problem: problem, context: modelContext)
        canvasController.onDrawingChanged = { drawing in
            newSession.drawingChanged(drawing)
        }
        canvasController.setTool(tool)
        canvasController.load(newSession.savedDrawing())
        session = newSession
        if breaks.isOnBreak {
            newSession.pause()
        }
    }

    private func finishSession(nextPageKey: String?) {
        guard let current = session else { return }
        canvasController.onDrawingChanged = nil
        let isCompleted = current.finish(finalDrawing: canvasController.drawing)
        session = nil
        if isCompleted {
            breaks.recordCompletion(attemptID: current.attempt.id,
                                    pageKey: SolveView.pageKey(of: current.problem),
                                    nextPageKey: nextPageKey)
        }
    }

    private func goTo(_ newIndex: Int) {
        guard problems.indices.contains(newIndex), newIndex != index else { return }
        finishSession(nextPageKey: SolveView.pageKey(of: problems[newIndex]))
        index = newIndex
        revealedHintLevel = 0
        startSession()
    }
}
