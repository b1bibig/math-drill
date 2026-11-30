import Foundation
import PencilKit
import SwiftData
import UIKit

/// Layton-style three-step page hints (M4). Nothing runs until a level button is tapped; every hint is cached
/// per (page, problem number, level) and only replaced by an explicit [다시 받기] / [정밀 모델로 다시].
/// The official answer is never sent.
enum PageHintService {
    static let maxLevel = 3
    /// "방금 쓴 곳": strokes from the last 3 minutes, else the last 15 strokes.
    static let recentWindow: TimeInterval = 180
    static let recentStrokeCount = 15
    static let deepMaxTokens = 12_000

    enum HintError: LocalizedError {
        case noRecentInk
        case unknownNumber

        var errorDescription: String? {
            switch self {
            case .noRecentInk: return "최근에 쓴 필기가 없습니다. 번호를 고르거나 직접 입력하세요."
            case .unknownNumber: return "어느 문항인지 알아내지 못했습니다. 번호를 직접 입력해 주세요."
            }
        }
    }

    static func title(for level: Int) -> String {
        switch level {
        case 1: return "접근 방향"
        case 2: return "핵심 식"
        default: return "슈퍼 힌트"
        }
    }

    private static func maxTokens(for level: Int) -> Int {
        switch level {
        case 1: return 1000
        case 2: return 1300
        default: return 1700
        }
    }

    static let systemPrompt = """
    You are a Korean high-school math tutor giving hints like the hint coins in the Professor Layton games.
    You see one workbook page. Printed text is black; the student's handwriting is BLUE (RED = their own marks).
    The goal is for the student to finish the problem on their own. Write only the requested hint level, in Korean.
    - Level 1: the approach and which concept or theorem to recall. No equations worked out, no numbers, no answer.
    - Level 2: continuing from the earlier hint, show the one key equation or transformation to set up. Do not finish the calculation or give the answer.
    - Level 3 (super hint): show the decisive next step that breaks the deadlock, concretely. Still never state the final answer or the answer choice number.
    See how far the student's handwriting got and hint at what comes next; do not repeat what they already did correctly.
    When no problem number is given, the target is the problem whose work is inside the GREEN box; identify its printed number.
    Return ONLY one JSON object, no code fences: {"number":"<printed problem number>","hint":"<the hint>"}
    In "hint" write math in $...$ or $$...$$, 2-6 sentences, no preamble. Inside JSON strings escape every backslash as \\\\ (e.g. \\\\frac).
    """

    // MARK: - Target

    /// Bounds of what was just written, page-normalized; nil when the page has no ink.
    static func recentWritingBox(drawing: PKDrawing, pageSize: CGSize, now: Date = Date()) -> NormalizedRect? {
        guard pageSize.width > 0, pageSize.height > 0 else { return nil }
        let sorted = drawing.strokes.sorted { $0.path.creationDate < $1.path.creationDate }
        var recent = sorted.filter { now.timeIntervalSince($0.path.creationDate) <= recentWindow }
        if recent.isEmpty {
            recent = Array(sorted.suffix(recentStrokeCount))
        }
        var union = CGRect.null
        for stroke in recent {
            let bounds = stroke.renderBounds
            guard !bounds.isNull, !bounds.isInfinite else { continue }
            union = union.union(bounds)
        }
        guard !union.isNull, union.width > 0 || union.height > 0 else { return nil }
        return NormalizedRect.fromCanonical(union, pageSize: pageSize)
    }

    /// The ① result whose box overlaps `box` the most; no model call.
    static func localNumber(for box: NormalizedRect, in grading: PageGrading?) -> PageProblemResult? {
        let candidates = (grading?.results ?? []).compactMap { result -> (PageProblemResult, Double)? in
            guard let area = result.focusBox else { return nil }
            let overlap = area.intersectionArea(with: box)
            return overlap > 0 ? (result, overlap) : nil
        }
        return candidates.max { $0.1 < $1.1 }?.0
    }

    /// Latest cached hint per level for one problem of the page.
    static func cachedHints(work: PageWork?, normalizedNumber: String) -> [Int: PageHint] {
        var latest: [Int: PageHint] = [:]
        for hint in work?.hints ?? [] where hint.normalizedNumber == normalizedNumber {
            if let existing = latest[hint.level], existing.createdAt >= hint.createdAt { continue }
            latest[hint.level] = hint
        }
        return latest
    }

    static func revealedLevel(work: PageWork?, normalizedNumber: String) -> Int {
        cachedHints(work: work, normalizedNumber: normalizedNumber).keys.max() ?? 0
    }

    // MARK: - Request

    /// Calls the tutor model (or `modelOverride`, the deep model) for one level and caches the result under the
    /// problem number (given, or identified by the model from the green box).
    @MainActor
    @discardableResult
    static func requestHint(level: Int,
                            numberLabel: String?,
                            targetBox: NormalizedRect?,
                            book: StudyBook,
                            work: PageWork,
                            drawing: PKDrawing,
                            context: ModelContext,
                            modelOverride: String? = nil) async throws -> PageHint {
        let override = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isDeep = !override.isEmpty
        let model = try (isDeep ? override : APIConfiguration.requireTutorModel())
        let client = try OpenAIClient.fromSettings(timeout: isDeep ? OpenAIClient.deepTimeout : OpenAIClient.timeout)

        guard let pageRender = await PageCompositeRenderer.pageRender(book: book, pageIndex: work.pageIndex) else {
            throw PageGradingError.pageRender
        }
        let composite = PageCompositeRenderer.make(page: pageRender, drawing: drawing, filter: .fromSettings())
        let knownNumber = numberLabel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        guard knownNumber != nil || targetBox != nil else { throw HintError.unknownNumber }

        let highlight = knownNumber == nil ? targetBox : nil
        guard let pageJPEG = composite.pageJPEG(longSide: PageCompositeRenderer.hintLongSide, highlight: highlight) else {
            throw PageGradingError.pageRender
        }
        var parts: [ChatContentPart] = [.text("[페이지 이미지]"), .jpeg(pageJPEG)]
        if let targetBox, let crop = composite.cropJPEG(targetBox) {
            parts.append(.text("[대상 영역 확대]"))
            parts.append(.jpeg(crop))
        }
        if let knownNumber {
            parts.append(.text("[대상 문항] \(knownNumber)번"))
            let cached = cachedHints(work: work, normalizedNumber: AnswerKey.normalizeNumber(knownNumber))
            let previous = (1..<max(1, level)).compactMap { lower -> String? in
                guard let hint = cached[lower] else { return nil }
                return "[이전 \(lower)단계 힌트]\n\(hint.content)"
            }
            if !previous.isEmpty {
                parts.append(.text(previous.joined(separator: "\n\n")))
            }
        } else {
            parts.append(.text("[대상] 초록 사각형 안에 학생이 방금 쓴 풀이가 있는 문항. 그 문항의 인쇄된 번호를 number에 적으세요."))
        }
        parts.append(.text("\(level)단계 힌트를 JSON으로만 주세요."))

        // No `temperature`: current Claude models reject non-default sampling values (HTTP 400).
        let result = try await client.chat(model: model,
                                           messages: [.system(systemPrompt), .user(parts)],
                                           maxTokens: isDeep ? deepMaxTokens : maxTokens(for: level))
        UsageRecorder.record(result, purpose: isDeep ? .pageDeepHint : .pageHint, in: context)

        let reply = try? LenientJSON.decode(PageHintReply.self, from: result.text)
        let content: String
        if let hint = reply?.hint {
            content = ModelText.cleaned(hint)
        } else if knownNumber != nil {
            // A plain-text answer is still a usable hint when the number is already known.
            content = ModelText.cleaned(result.text)
        } else {
            content = ""
        }
        guard !content.isEmpty else { throw OpenAIClientError.emptyContent }
        guard let label = knownNumber ?? reply?.number?.nilIfEmpty,
              !AnswerKey.normalizeNumber(label).isEmpty else { throw HintError.unknownNumber }

        let normalized = AnswerKey.normalizeNumber(label)
        for old in work.hints ?? [] where old.normalizedNumber == normalized && old.level == level {
            context.delete(old)
        }
        let hint = PageHint(numberLabel: label, level: level, content: content, model: result.model)
        context.insert(hint)
        hint.pageWork = work
        try? context.save()
        return hint
    }
}

extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
