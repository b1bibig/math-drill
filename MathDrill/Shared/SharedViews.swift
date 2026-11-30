import SwiftUI
import UIKit

struct TagLabel: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

enum ElapsedTimeBadge {
    static func format(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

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

extension PageVerdict {
    var label: String {
        switch self {
        case .correct: return "정답"
        case .partial: return "부분 정답"
        case .wrong: return "오답"
        case .unfinished: return "미완성"
        case .unattempted: return "미풀이"
        case .pending: return "분석 중"
        }
    }

    var tint: Color {
        Color(uiColor: uiTint)
    }

    var uiTint: UIColor {
        switch self {
        case .correct: return .systemGreen
        case .partial, .unfinished: return .systemOrange
        case .wrong: return .systemRed
        case .unattempted, .pending: return .systemGray
        }
    }
}

extension PageGradingTier {
    var label: String {
        switch self {
        case .fast: return "빠른 채점 · 풀이 미검토"
        case .tutor: return "튜터 채점"
        case .tutorNoKey: return "정답표 없이 채점(참고용)"
        case .deep: return "정밀 재진단"
        case .user: return "직접 판정"
        }
    }
}

enum ProblemImageLoader {
    /// Decodes (and optionally downsizes) a stored crop off the main thread.
    static func load(relativePath: String, maxLongSide: CGFloat? = nil) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = FileStore.read(relativePath), let image = UIImage(data: data) else { return nil }
            guard let maxLongSide else { return image }
            return ImageEncoder.flattened(image, maxLongSide: maxLongSide)
        }.value
    }
}
