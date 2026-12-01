import SwiftUI
import PencilKit

struct WorkbookToolbarActions {
    var close: () -> Void
    var previousPage: () -> Void
    var nextPage: () -> Void
    var openPageJump: () -> Void
    var clearPage: () -> Void
    var openAnswerKey: () -> Void
    var openLegacyProblems: () -> Void
    var gradePage: () -> Void
    var openHints: () -> Void
    var toggleInspector: () -> Void
    /// v1.1: variant test for a problem on this page; nil hides the menu item (e.g. review mode).
    var openVariantTest: (() -> Void)? = nil
}

/// Grading state the toolbar reflects (kept apart so the call site stays readable).
struct WorkbookGradingState {
    /// "이 페이지 채점", or "12번 채점" in review mode.
    var gradeTitle: String
    var isGrading: Bool
    var canGrade: Bool
    var isInspectorOpen: Bool
    /// Review mode keeps the student on the target page.
    var isNavigationLocked: Bool
    var hasLegacyProblems: Bool
}

/// One-row top bar of the PDF workbook. Holds no gestures over the canvas.
struct WorkbookToolbar: View {
    let title: String
    let pageIndex: Int
    let pageCount: Int
    let canvas: WorkbookCanvasController
    @Binding var isWhitened: Bool
    let visit: PageVisitTimer?
    let showsTimer: Bool
    @Binding var showsBadges: Bool
    let grading: WorkbookGradingState
    let actions: WorkbookToolbarActions

    var body: some View {
        HStack(spacing: 8) {
            Button(action: actions.close) {
                Image(systemName: "xmark")
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.bordered)

            pageNavigation

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    toolButtons
                    Divider().frame(height: 26)
                    editButtons
                    Divider().frame(height: 26)
                    InputModeMenu(canvas: canvas)
                    Toggle(isOn: $isWhitened) {
                        Image(systemName: "sun.max")
                    }
                    .toggleStyle(.button)
                    .help("미백(스캔 배경 지우기)")
                    Toggle(isOn: $showsBadges) {
                        Image(systemName: "checkmark.circle")
                    }
                    .toggleStyle(.button)
                    .help("O/△/X 배지 표시")
                    Button(action: actions.toggleInspector) {
                        Image(systemName: "sidebar.right")
                    }
                    .buttonStyle(.bordered)
                    .help("채점·힌트 패널")
                }
                .padding(.vertical, 2)
            }

            if showsTimer, let visit {
                PageTimerBadge(visit: visit)
            }

            gradingButtons
            moreMenu
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
    }

    private var pageNavigation: some View {
        HStack(spacing: 2) {
            Button(action: actions.previousPage) {
                Image(systemName: "chevron.left")
            }
            .disabled(pageIndex <= 0 || grading.isNavigationLocked)
            Button(action: actions.openPageJump) {
                VStack(spacing: 0) {
                    Text(title)
                        .font(.caption)
                        .lineLimit(1)
                        .frame(maxWidth: 140)
                    Text("p.\(pageIndex + 1) / \(pageCount)")
                        .font(.callout.monospacedDigit().bold())
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 6)
            .disabled(grading.isNavigationLocked)
            Button(action: actions.nextPage) {
                Image(systemName: "chevron.right")
            }
            .disabled(pageIndex >= pageCount - 1 || grading.isNavigationLocked)
        }
        .buttonStyle(.bordered)
    }

    private var toolButtons: some View {
        HStack(spacing: 4) {
            ForEach(PenColor.allCases, id: \.self) { color in
                WorkbookToolChip(isSelected: canvas.tool == .pen(color)) {
                    Circle()
                        .fill(color.color)
                        .frame(width: 18, height: 18)
                } action: {
                    canvas.setTool(.pen(color))
                }
            }
            WorkbookToolChip(isSelected: canvas.tool == .highlighter) {
                Image(systemName: "highlighter")
            } action: {
                canvas.setTool(.highlighter)
            }
            WorkbookToolChip(isSelected: canvas.tool == .eraser) {
                Image(systemName: "eraser")
            } action: {
                canvas.setTool(.eraser)
            }
        }
    }

    private var editButtons: some View {
        HStack(spacing: 2) {
            Button {
                canvas.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            Button {
                canvas.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            Button(role: .destructive, action: actions.clearPage) {
                Image(systemName: "trash")
            }
        }
        .buttonStyle(.bordered)
    }

    /// [💡 힌트] · [✓ 이 페이지 채점]. Grading keeps running when the student leaves the page.
    private var gradingButtons: some View {
        HStack(spacing: 4) {
            Button(action: actions.openHints) {
                Label("힌트", systemImage: "lightbulb")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .help("힌트 💡")
            Button(action: actions.gradePage) {
                HStack(spacing: 4) {
                    if grading.isGrading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "checkmark.seal")
                    }
                    Text(grading.gradeTitle)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(grading.isGrading || !grading.canGrade)
        }
    }

    private var moreMenu: some View {
        Menu {
            Button(action: actions.openAnswerKey) {
                Label("빠른 정답표", systemImage: "checklist")
            }
            Button(role: .destructive, action: actions.clearPage) {
                Label("이 페이지 필기 지우기", systemImage: "trash")
            }
            if let openVariantTest = actions.openVariantTest {
                Button(action: openVariantTest) {
                    Label("변형 테스트 (허니팟 과적합 점검)", systemImage: "shuffle")
                }
            }
            if grading.hasLegacyProblems {
                Divider()
                Button(action: actions.openLegacyProblems) {
                    Label("이전 문제 보기 (레거시)", systemImage: "rectangle.stack")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .frame(width: 34, height: 30)
        }
    }
}

/// Shows the effective policy and lets the student override it for this visit.
private struct InputModeMenu: View {
    let canvas: WorkbookCanvasController

    private var isPencilOnly: Bool { canvas.effectivePolicy == .pencilOnly }

    private var chipText: String {
        let effect = isPencilOnly ? "펜슬만" : "손가락도 필기"
        return canvas.inputMode == .auto ? "자동 · \(effect)" : effect
    }

    var body: some View {
        Menu {
            Picker("입력 모드", selection: Binding(get: { canvas.inputMode },
                                               set: { canvas.setInputMode($0, resetDetection: true) })) {
                ForEach(CanvasInputMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
        } label: {
            Label(chipText, systemImage: isPencilOnly ? "applepencil" : "hand.draw")
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
        }
    }
}

private struct WorkbookToolChip<Content: View>: View {
    let isSelected: Bool
    @ViewBuilder let content: () -> Content
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            content()
                .frame(width: 34, height: 30)
                .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }
}

/// This visit's foreground time and the page's total writing time. Isolated so the 1-second tick
/// never re-renders the canvas.
struct PageTimerBadge: View {
    let visit: PageVisitTimer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let active = visit.activeSeconds(now: context.date)
            HStack(spacing: 4) {
                Image(systemName: visit.meetsCompletionRule ? "checkmark.circle.fill" : "timer")
                    .foregroundStyle(visit.meetsCompletionRule ? Color.green : Color.secondary)
                Text("\(ElapsedTimeBadge.format(active)) · 필기 \(ElapsedTimeBadge.format(visit.pageWork.writingSeconds))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .fixedSize()
        }
    }
}

struct CanvasDiagnosticsHUD: View {
    let diagnostics: CanvasDiagnostics
    let inputMode: CanvasInputMode

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("입력 모드: \(inputMode.label)")
            Text("터치: \(diagnostics.touchLabel)")
            Text("정책: \(diagnostics.policyLabel)")
            Text(String(format: "줌: %.2f (fit %.2f)", diagnostics.zoomScale, diagnostics.fitScale))
            Text("canonical: \(Int(diagnostics.canonicalSize.width))×\(Int(diagnostics.canonicalSize.height))")
            Text("획 수: \(diagnostics.strokeCount)")
            if let lastStrokeAt = diagnostics.lastStrokeAt {
                Text("마지막 획: \(lastStrokeAt.formatted(date: .omitted, time: .standard))")
            }
            Text("window: \(diagnostics.isInWindow ? "연결됨" : "없음")")
        }
        .font(.caption2.monospaced())
        .foregroundStyle(.white)
        .padding(8)
        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct PageJumpSheet: View {
    let pageCount: Int
    let currentIndex: Int
    let inkPages: Set<Int>
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    private var typedIndex: Int? {
        guard let number = Int(input.trimmingCharacters(in: .whitespaces)),
              (1...max(1, pageCount)).contains(number) else { return nil }
        return number - 1
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    Section {
                        HStack {
                            TextField("페이지 번호 (1–\(pageCount))", text: $input)
                                .keyboardType(.numberPad)
                                .onSubmit(jumpToTyped)
                            Button("이동", action: jumpToTyped)
                                .disabled(typedIndex == nil)
                        }
                    }
                    Section("페이지") {
                        ForEach(0..<pageCount, id: \.self) { index in
                            Button {
                                select(index)
                            } label: {
                                HStack {
                                    Text("p.\(index + 1)")
                                        .foregroundStyle(Color.primary)
                                    if inkPages.contains(index) {
                                        Image(systemName: "pencil.tip")
                                            .foregroundStyle(.blue)
                                    }
                                    Spacer()
                                    if index == currentIndex {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .id(index)
                        }
                    }
                }
                .onAppear {
                    proxy.scrollTo(currentIndex, anchor: .center)
                }
            }
            .navigationTitle("페이지 이동")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
            }
        }
    }

    private func jumpToTyped() {
        guard let typedIndex else { return }
        select(typedIndex)
    }

    private func select(_ index: Int) {
        dismiss()
        onSelect(index)
    }
}
