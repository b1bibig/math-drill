import Foundation
import PencilKit
import SwiftData

/// Layton-style three-step hints. Nothing here runs until the user taps a hint button;
/// every result is cached per (problem, level) and only replaced by an explicit refresh.
@MainActor
enum HintService {
    static let maxLevel = 3

    static func title(for level: Int) -> String {
        switch level {
        case 1: return "접근 방향"
        case 2: return "핵심 식"
        default: return "슈퍼 힌트"
        }
    }

    private static func maxTokens(for level: Int) -> Int {
        switch level {
        case 1: return 800
        case 2: return 1100
        default: return 1500
        }
    }

    static let systemPrompt = """
    You are a Korean high-school math tutor giving hints like the hint coins in the Professor Layton games.
    The goal is for the student to finish the problem on their own. Write only the requested hint level, in Korean.
    - Level 1: the approach and which concept or theorem to recall. No equations worked out, no numbers, no answer.
    - Level 2: continuing from the earlier hint, show the one key equation or transformation to set up. Do not finish the calculation or give the answer.
    - Level 3 (super hint): show the decisive next step that breaks the deadlock, concretely. Still never state the final answer or the answer choice number.
    If the student's handwriting is attached, see how far they got and hint at what comes next; do not repeat what they already did correctly.
    Write math in $...$ or $$...$$. Keep it to 2-6 sentences. Output only the hint itself, with no preamble or closing remarks.
    """

    /// Latest cached hint for each level.
    static func cachedHints(for problem: ProblemItem) -> [Int: HintCache] {
        var latest: [Int: HintCache] = [:]
        for hint in problem.hints {
            if let existing = latest[hint.level], existing.createdAt >= hint.createdAt { continue }
            latest[hint.level] = hint
        }
        return latest
    }

    /// Deep models think adaptively; small budgets get eaten by thinking and leave an empty hint.
    static let deepMaxTokens = 12_000

    /// Calls the tutor model (or `modelOverride`, the deep model) for one level, records usage,
    /// and replaces any cached hint of that level. The official answer is never sent here (no spoilers).
    @discardableResult
    static func requestHint(level: Int,
                            problem: ProblemItem,
                            drawing: PKDrawing,
                            context: ModelContext,
                            modelOverride: String? = nil) async throws -> HintCache {
        let override = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDeep = !(override ?? "").isEmpty
        let client = try OpenAIClient.fromSettings(timeout: isDeep ? OpenAIClient.deepTimeout : OpenAIClient.timeout)
        let model: String
        if let override, isDeep {
            model = override
        } else {
            model = try APIConfiguration.requireTutorModel()
        }

        let cached = cachedHints(for: problem)
        var parts = try TutorPayload.problemParts(for: problem)
        parts += TutorPayload.handwritingParts(from: drawing)

        let previous = (1..<max(1, level)).compactMap { lower -> String? in
            guard let hint = cached[lower] else { return nil }
            return "[이전 \(lower)단계 힌트]\n\(hint.content)"
        }
        if !previous.isEmpty {
            parts.append(.text(previous.joined(separator: "\n\n")))
        }
        parts.append(.text("\(level)단계 힌트를 주세요."))

        let messages: [ChatMessage] = [.system(systemPrompt), .user(parts)]
        // Deep (Opus-class) models reject `temperature`, so it is omitted entirely there.
        let result = try await client.chat(model: model,
                                           messages: messages,
                                           maxTokens: isDeep ? deepMaxTokens : maxTokens(for: level),
                                           temperature: isDeep ? nil : 0)
        UsageRecorder.record(result, purpose: isDeep ? .deepHint : .hint, in: context)

        let content = ProblemTranscriber.cleaned(result.text)
        guard !content.isEmpty else { throw OpenAIClientError.emptyContent }

        for old in problem.hints where old.level == level {
            context.delete(old)
        }
        let hint = HintCache(level: level, content: content, model: result.model)
        context.insert(hint)
        hint.problem = problem
        try? context.save()
        return hint
    }
}
