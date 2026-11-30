import SwiftUI
import SwiftData
import PencilKit

extension Verdict {
    var label: String {
        switch self {
        case .correct: return "정답"
        case .partial: return "부분 정답"
        case .wrong: return "오답"
        }
    }

    var symbol: String {
        switch self {
        case .correct: return "checkmark.circle.fill"
        case .partial: return "circle.lefthalf.filled"
        case .wrong: return "xmark.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .correct: return .green
        case .partial: return .orange
        case .wrong: return .red
        }
    }
}

/// Graded attempt: verdict and overtime badges, the handwriting, error line + diagnosis + shortcut in one KaTeXView,
/// concept tags and the reading / solving / stall time breakdown.
struct GradingResultView: View {
    let attempt: AttemptRecord

    @State private var katexHeight: CGFloat = 120
    @State private var handwriting: UIImage?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                badges
                timeSummary
                if let handwriting {
                    Image(uiImage: handwriting)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 220)
                        .frame(maxWidth: .infinity)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
                }
                if !explanationText.isEmpty {
                    KaTeXView(text: explanationText, height: $katexHeight)
                        .frame(height: max(katexHeight, 40))
                }
                conceptTags
                if let feedback = attempt.timeFeedback, !feedback.isEmpty {
                    Label(feedback, systemImage: "timer")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let model = attempt.gradingModel {
                    Text("채점 모델: \(model)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(16)
        }
        .navigationTitle(attempt.problem?.displayTitle ?? "채점 결과")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt.drawingSnapshotRelativePath) {
            handwriting = GradingResultView.renderHandwriting(attempt)
        }
    }

    private var badges: some View {
        HStack(spacing: 8) {
            if let verdict = attempt.verdict {
                Label(verdict.label, systemImage: verdict.symbol)
                    .font(.title3.bold())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(verdict.tint.opacity(0.18), in: Capsule())
                    .foregroundStyle(verdict.tint)
            }
            if attempt.isOvertime {
                Label("시간초과", systemImage: "hourglass")
                    .font(.headline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.15), in: Capsule())
                    .foregroundStyle(.red)
            }
            if attempt.markedUneasy {
                TagLabel(text: "찝찝 △", color: .yellow)
            }
            if attempt.hintsUsed > 0 {
                TagLabel(text: "힌트 \(attempt.hintsUsed)단계", color: .orange)
            }
            Spacer()
        }
    }

    private var timeSummary: some View {
        HStack(spacing: 0) {
            timeCell("독해", ElapsedTimeBadge.format(attempt.readSeconds))
            timeCell("풀이", ElapsedTimeBadge.format(attempt.solveSeconds))
            timeCell("멈춤", "\(attempt.stallCount)회 · \(ElapsedTimeBadge.format(attempt.stallSeconds))")
            timeCell("합계 / 기준",
                     "\(ElapsedTimeBadge.format(attempt.totalWorkSeconds)) / \(ElapsedTimeBadge.format(attempt.overtimeLimitSeconds))")
        }
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func timeCell(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var conceptTags: some View {
        let tags = attempt.conceptTags
        if !tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        TagLabel(text: "#\(tag)", color: .blue)
                    }
                }
            }
        }
    }

    private var explanationText: String {
        var sections: [String] = []
        if let line = attempt.errorLine, !line.isEmpty {
            sections.append("【틀린 줄】\n\(line)")
        }
        if let diagnosis = attempt.diagnosis, !diagnosis.isEmpty {
            sections.append("【진단】\n\(diagnosis)")
        }
        if let shortcut = attempt.shortcutSolution, !shortcut.isEmpty {
            sections.append("【실전 숏컷 풀이】\n\(shortcut)")
        }
        return sections.joined(separator: "\n\n")
    }

    private static func renderHandwriting(_ attempt: AttemptRecord) -> UIImage? {
        let drawing = GradingService.snapshotDrawing(of: attempt)
        guard !drawing.strokes.isEmpty else { return nil }
        return DrawingExporter.gradingImage(from: drawing, excludeHighlighter: false, maxLongSide: 1200)
    }
}

/// Shown right after submitting: waits for grading, or lets the student move on while it runs in the background.
struct GradingSheet: View {
    let attempt: AttemptRecord
    let canGoNext: Bool
    let onRetry: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    private var center: GradingCenter { GradingCenter.shared }

    var body: some View {
        NavigationStack {
            Group {
                if attempt.gradedAt != nil {
                    GradingResultView(attempt: attempt)
                } else if let message = center.failure(for: attempt) {
                    failureView(message)
                } else {
                    progressView
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기", action: onClose)
                }
                if canGoNext && attempt.gradedAt != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("다음 문제", action: onNext)
                    }
                }
            }
        }
    }

    private var progressView: some View {
        VStack(spacing: 20) {
            ProgressView()
                .controlSize(.large)
            Text("손글씨 풀이를 채점하는 중…")
                .font(.headline)
            Text("채점은 화면을 떠나도 계속됩니다. 결과는 복습 탭의 ‘최근 채점’에서 볼 수 있습니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: canGoNext ? onNext : onClose) {
                Label(canGoNext ? "백그라운드로 채점하고 다음 문제" : "백그라운드로 채점하고 닫기",
                      systemImage: "arrow.right.circle.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text("채점 실패")
                .font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: onRetry) {
                Label("다시 채점", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
