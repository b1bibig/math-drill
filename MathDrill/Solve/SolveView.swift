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

    private static let minimumPaneHeight: Double = 140
    private static let minimumCanvasHeight: Double = 260

    init(problems: [ProblemItem], startProblemID: UUID) {
        self.problems = problems
        _index = State(initialValue: problems.firstIndex { $0.id == startProblemID } ?? 0)
    }

    private var currentProblem: ProblemItem? {
        problems.indices.contains(index) ? problems[index] : nil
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
                PencilCanvasView(controller: canvasController, allowsFingerDrawing: allowsFingerDrawing)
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
            finishSession()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                session?.resume()
            } else {
                session?.pause()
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
    }

    private var toolbarRow: some View {
        HStack(spacing: 0) {
            SolveToolbar(tool: $tool,
                         allowsFingerDrawing: $allowsFingerDrawing,
                         isUneasy: session?.attempt.markedUneasy ?? false,
                         canGoPrevious: index > 0,
                         canGoNext: index < problems.count - 1,
                         actions: toolbarActions)
            if let session {
                ElapsedTimeBadge(session: session, isVisible: showTimer)
                    .background(Color(.secondarySystemBackground))
            }
        }
    }

    private var toolbarActions: SolveToolbarActions {
        SolveToolbarActions(
            undo: { canvasController.undo() },
            redo: { canvasController.redo() },
            clear: { isConfirmingClear = true },
            toggleUneasy: { session?.toggleUneasy() },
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

    // MARK: - Session lifecycle

    private func startSession() {
        guard session == nil, let problem = currentProblem else { return }
        let newSession = SolveSession(problem: problem, context: modelContext)
        canvasController.onDrawingChanged = { drawing in
            newSession.drawingChanged(drawing)
        }
        canvasController.setTool(tool)
        canvasController.load(newSession.savedDrawing())
        session = newSession
    }

    private func finishSession() {
        guard let current = session else { return }
        canvasController.onDrawingChanged = nil
        current.finish(finalDrawing: canvasController.drawing)
        session = nil
    }

    private func goTo(_ newIndex: Int) {
        guard problems.indices.contains(newIndex), newIndex != index else { return }
        finishSession()
        index = newIndex
        startSession()
    }
}
