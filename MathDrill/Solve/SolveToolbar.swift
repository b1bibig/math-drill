import SwiftUI

struct SolveToolbarActions {
    var undo: () -> Void
    var redo: () -> Void
    var clear: () -> Void
    var toggleUneasy: () -> Void
    var previous: () -> Void
    var next: () -> Void
}

struct SolveToolbar: View {
    @Binding var tool: CanvasTool
    @Binding var allowsFingerDrawing: Bool
    let isUneasy: Bool
    let canGoPrevious: Bool
    let canGoNext: Bool
    let actions: SolveToolbarActions

    var body: some View {
        HStack(spacing: 6) {
            toolButtons
            Divider().frame(height: 26)
            editButtons
            Divider().frame(height: 26)
            Toggle(isOn: $allowsFingerDrawing) {
                Image(systemName: "hand.draw")
            }
            .toggleStyle(.button)
            .help("손가락으로 그리기")
            uneasyButton
            Spacer(minLength: 4)
            tutorStubButtons
            Divider().frame(height: 26)
            navigationButtons
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
    }

    private var toolButtons: some View {
        HStack(spacing: 4) {
            ForEach(PenColor.allCases, id: \.self) { color in
                ToolChip(isSelected: tool == .pen(color)) {
                    Circle()
                        .fill(color.color)
                        .frame(width: 18, height: 18)
                } action: {
                    tool = .pen(color)
                }
            }
            ToolChip(isSelected: tool == .highlighter) {
                Image(systemName: "highlighter")
            } action: {
                tool = .highlighter
            }
            ToolChip(isSelected: tool == .eraser) {
                Image(systemName: "eraser")
            } action: {
                tool = .eraser
            }
        }
    }

    private var editButtons: some View {
        HStack(spacing: 2) {
            Button(action: actions.undo) {
                Image(systemName: "arrow.uturn.backward")
            }
            Button(action: actions.redo) {
                Image(systemName: "arrow.uturn.forward")
            }
            Button(role: .destructive, action: actions.clear) {
                Image(systemName: "trash")
            }
        }
        .buttonStyle(.bordered)
    }

    private var uneasyButton: some View {
        Button(action: actions.toggleUneasy) {
            Text("△ 찝찝")
                .fontWeight(isUneasy ? .bold : .regular)
        }
        .buttonStyle(.bordered)
        .tint(isUneasy ? Color.orange : Color.gray)
    }

    // Hint and submit arrive in M2; the slots stay visible so the layout doesn't shift later.
    private var tutorStubButtons: some View {
        HStack(spacing: 4) {
            Button {
            } label: {
                Label("힌트", systemImage: "lightbulb")
            }
            Button {
            } label: {
                Label("제출", systemImage: "checkmark.seal")
            }
        }
        .buttonStyle(.bordered)
        .disabled(true)
    }

    private var navigationButtons: some View {
        HStack(spacing: 2) {
            Button(action: actions.previous) {
                Image(systemName: "chevron.left")
            }
            .disabled(!canGoPrevious)
            Button(action: actions.next) {
                Image(systemName: "chevron.right")
            }
            .disabled(!canGoNext)
        }
        .buttonStyle(.bordered)
    }
}

private struct ToolChip<Content: View>: View {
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

/// Isolated so its 1-second refresh never re-renders the canvas.
struct ElapsedTimeBadge: View {
    let session: SolveSession
    let isVisible: Bool

    var body: some View {
        if isVisible {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = session.activeSeconds(now: context.date)
                Text(ElapsedTimeBadge.format(seconds))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(seconds > session.overtimeLimitSeconds ? Color.red : Color.secondary)
                    .padding(.horizontal, 8)
            }
        }
    }

    static func format(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
