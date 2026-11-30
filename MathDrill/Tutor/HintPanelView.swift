import SwiftUI
import SwiftData
import PencilKit

/// Floating hint panel over the canvas. Levels unlock one at a time; all revealed levels render in one KaTeXView.
struct HintPanelView: View {
    let problem: ProblemItem
    @Binding var revealedLevel: Int
    let currentDrawing: () -> PKDrawing
    let onRevealed: (Int) -> Void
    let onClose: () -> Void

    @Environment(\.modelContext) private var modelContext
    @AppStorage(PrefKey.deepModel) private var deepModel = ""
    @State private var loadingLevel: Int?
    @State private var errorMessage: String?
    @State private var katexHeight: CGFloat = 60

    private var cached: [Int: HintCache] {
        HintService.cachedHints(for: problem)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            levelButtons
            Divider()
            content
            footer
        }
        .padding(14)
        .frame(width: 380)
        .frame(maxHeight: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.25)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
    }

    private var header: some View {
        HStack {
            Label("힌트", systemImage: "lightbulb.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var levelButtons: some View {
        let hints = cached
        return HStack(spacing: 6) {
            ForEach(1...HintService.maxLevel, id: \.self) { level in
                Button {
                    reveal(level)
                } label: {
                    VStack(spacing: 2) {
                        if loadingLevel == level {
                            ProgressView()
                        } else {
                            Image(systemName: level <= revealedLevel ? "checkmark.circle.fill" : "\(level).circle")
                        }
                        Text(HintService.title(for: level))
                            .font(.caption2)
                        if level > revealedLevel && hints[level] != nil {
                            Text("저장됨")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(level == 3 ? Color.red : Color.orange)
                .disabled(level != revealedLevel + 1 || loadingLevel != nil)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if revealedLevel == 0 {
            Text("막힌 만큼만 한 단계씩 열어 보세요. 버튼을 누르기 전에는 AI를 호출하지 않습니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView {
                KaTeXView(text: revealedText, height: $katexHeight)
                    .frame(height: max(katexHeight, 40))
            }
        }
        if let errorMessage {
            Text(errorMessage)
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var deepModelName: String? {
        let name = deepModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                refresh()
            } label: {
                Label("현재 필기로 다시 받기", systemImage: "arrow.clockwise")
                    .font(.footnote)
            }
            .buttonStyle(.borderless)
            .disabled(revealedLevel == 0 || loadingLevel != nil)
            if let deepModelName {
                Button {
                    refresh(modelOverride: deepModelName)
                } label: {
                    Label("정밀 모델로 이 단계 다시 받기", systemImage: "sparkles")
                        .font(.footnote)
                }
                .buttonStyle(.borderless)
                .tint(.purple)
                .disabled(revealedLevel == 0 || loadingLevel != nil)
            }
        }
    }

    private var revealedText: String {
        let hints = cached
        guard revealedLevel > 0 else { return "" }
        return (1...revealedLevel).compactMap { level -> String? in
            guard let hint = hints[level] else { return nil }
            return "【힌트 \(level) · \(HintService.title(for: level))】\n\(hint.content)"
        }
        .joined(separator: "\n\n")
    }

    private func reveal(_ level: Int) {
        guard level == revealedLevel + 1, loadingLevel == nil else { return }
        if cached[level] != nil {
            revealedLevel = level
            onRevealed(level)
            return
        }
        fetch(level) {
            revealedLevel = level
            onRevealed(level)
        }
    }

    private func refresh(modelOverride: String? = nil) {
        guard revealedLevel > 0, loadingLevel == nil else { return }
        fetch(revealedLevel, modelOverride: modelOverride) {}
    }

    private func fetch(_ level: Int, modelOverride: String? = nil, onSuccess: @escaping () -> Void) {
        loadingLevel = level
        errorMessage = nil
        let drawing = currentDrawing()
        Task {
            defer { loadingLevel = nil }
            do {
                try await HintService.requestHint(level: level,
                                                  problem: problem,
                                                  drawing: drawing,
                                                  context: modelContext,
                                                  modelOverride: modelOverride)
                onSuccess()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
