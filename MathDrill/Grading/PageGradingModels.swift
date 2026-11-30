import Foundation
import CoreGraphics

// MARK: - Geometry (page-normalized 0...1000 boxes)

extension NormalizedRect {
    var area: Double { max(0, width) * max(0, height) }

    func union(_ other: NormalizedRect) -> NormalizedRect {
        NormalizedRect(x0: min(x0, other.x0), y0: min(y0, other.y0), x1: max(x1, other.x1), y1: max(y1, other.y1))
    }

    func intersectionArea(with other: NormalizedRect) -> Double {
        let width = min(x1, other.x1) - max(x0, other.x0)
        let height = min(y1, other.y1) - max(y0, other.y0)
        return width > 0 && height > 0 ? width * height : 0
    }

    func contains(x: Double, y: Double) -> Bool {
        x >= x0 && x <= x1 && y >= y0 && y <= y1
    }

    /// Pads by `fraction` of the box's own long side (at least `minimum` units), clamped to the page.
    func expanded(byFraction fraction: Double, minimum: Double = 12) -> NormalizedRect {
        let pad = max(minimum, max(width, height) * fraction)
        return NormalizedRect(x0: x0 - pad, y0: y0 - pad, x1: x1 + pad, y1: y1 + pad).clamped()
    }

    /// Canvas (canonical) rect for a page of `pageSize` points; same mapping as pixels.
    func canonicalRect(in pageSize: CGSize) -> CGRect {
        pixelRect(in: pageSize)
    }

    static func fromCanonical(_ rect: CGRect, pageSize: CGSize) -> NormalizedRect {
        fromPixelRect(rect, in: pageSize)
    }

    var compactText: String {
        "[\(Int(x0)),\(Int(y0)),\(Int(x1)),\(Int(y1))]"
    }
}

// MARK: - Display rules

extension PageProblemResult {
    /// What badges, summaries and reviews use: the student's override first; a flagged answer key or
    /// unclear attribution turns a model O/X into △ until the student decides.
    var displayVerdict: PageVerdict? {
        if let override = userOverrideRaw.flatMap(PageVerdict.init(rawValue:)) { return override }
        guard let verdict else { return nil }
        if (answerKeySuspect || attributionIssue) && (verdict == .correct || verdict == .wrong) {
            return .partial
        }
        return verdict
    }

    /// bbox ∪ ink_bbox: the region a crop, badge focus or zoom should cover.
    var focusBox: NormalizedRect? {
        switch (bbox, inkBBox) {
        case let (box?, ink?): return box.union(ink)
        case let (box?, nil): return box
        case let (nil, ink?): return ink
        default: return nil
        }
    }

    var isPending: Bool { attempted && (verdict == nil || verdict == .pending) && userOverrideRaw == nil }
}

extension PageWork {
    /// Latest whole-page grading (review-mode gradings only cover one problem, so they never drive badges).
    var latestPageGrading: PageGrading? {
        if let latestGradingID, let match = (gradings ?? []).first(where: { $0.id == latestGradingID }) {
            return match
        }
        return sortedGradings.last { $0.pipeline != .review }
    }

    /// Latest review-mode grading that covers `problemKey`.
    func latestReviewGrading(problemKey: String) -> PageGrading? {
        sortedGradings.last { grading in
            grading.pipeline == .review && (grading.results ?? []).contains { $0.problemKey == problemKey }
        }
    }
}

extension PageGrading {
    /// Attempted problems in reading order (unattempted ones are only counted).
    var attemptedResults: [PageProblemResult] {
        sortedResults.filter { $0.attempted }
    }

    var isWithoutAnswerKey: Bool {
        (results ?? []).contains { $0.tier == .tutorNoKey }
    }

    var summaryText: String {
        let all = results ?? []
        let attempted = all.filter { $0.attempted }
        var correct = 0, partial = 0, wrong = 0
        for result in attempted {
            switch result.displayVerdict {
            case .correct?: correct += 1
            case .partial?, .unfinished?: partial += 1
            case .wrong?: wrong += 1
            default: break
            }
        }
        return "\(attempted.count)/\(all.count) 풀이 · O\(correct) △\(partial) X\(wrong)"
    }
}

// MARK: - Model replies

/// ① Blind extraction of one page.
struct PageExtractReply: Decodable {
    var printedPage: String?
    var problems: [PageExtractProblem]

    enum CodingKeys: String, CodingKey {
        case printedPage = "printed_page"
        case problems
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        printedPage = LenientField.string(container, .printedPage)
        problems = (try? container.decodeIfPresent([PageExtractProblem].self, forKey: .problems)) ?? []
    }
}

struct PageExtractProblem: Decodable {
    var number: String
    var kind: ProblemKind?
    var attempted: Bool
    var studentAnswer: String?
    var answerMark: String?
    var isHighConfidence: Bool
    var bbox: NormalizedRect?
    var inkBBox: NormalizedRect?
    var note: String?

    enum CodingKeys: String, CodingKey {
        case number
        case kind
        case attempted
        case studentAnswer = "student_answer"
        case answerMark = "answer_mark"
        case confidence
        case bbox
        case inkBBox = "ink_bbox"
        case note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = LenientField.string(container, .number) ?? ""
        kind = PageReplyParsing.kind(LenientField.string(container, .kind))
        studentAnswer = LenientField.string(container, .studentAnswer)
        answerMark = LenientField.string(container, .answerMark)
        let confidence = (LenientField.string(container, .confidence) ?? "").lowercased()
        isHighConfidence = confidence.hasPrefix("high") || confidence == "높음"
        bbox = LenientField.rect(container, .bbox)
        inkBBox = LenientField.rect(container, .inkBBox)
        attempted = LenientField.bool(container, .attempted, default: studentAnswer != nil || inkBBox != nil)
        note = LenientField.string(container, .note)
    }
}

/// ③ / deep / no-key replies: `{"results":[...]}`, a bare array, or one object.
struct PageTutorReply: Decodable {
    var results: [PageTutorResult]

    enum CodingKeys: String, CodingKey {
        case results
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let list = try? container.decode([PageTutorResult].self, forKey: .results) {
            results = list
        } else if let list = try? decoder.singleValueContainer().decode([PageTutorResult].self) {
            results = list
        } else {
            results = [try PageTutorResult(from: decoder)]
        }
    }
}

struct PageTutorResult: Decodable {
    var number: String
    var verdict: PageVerdict?
    var studentAnswer: String?
    var errorLine: String?
    var diagnosis: String?
    var shortcutSolution: String?
    var conceptTags: [String]
    var timeFeedback: String?
    var answerKeySuspect: Bool
    var attributionIssue: Bool
    var referenceAnswer: String?
    var bbox: NormalizedRect?
    var inkBBox: NormalizedRect?
    var kind: ProblemKind?

    enum CodingKeys: String, CodingKey {
        case number
        case verdict
        case studentAnswer = "student_answer"
        case errorLine = "error_line"
        case diagnosis
        case shortcutSolution = "shortcut_solution"
        case conceptTags = "concept_tags"
        case timeFeedback = "time_feedback"
        case answerKeySuspect = "answer_key_suspect"
        case attributionIssue = "attribution_issue"
        case referenceAnswer = "reference_answer"
        case bbox
        case inkBBox = "ink_bbox"
        case kind
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = LenientField.string(container, .number) ?? ""
        verdict = PageReplyParsing.verdict(LenientField.string(container, .verdict))
        studentAnswer = LenientField.string(container, .studentAnswer)
        errorLine = LenientField.string(container, .errorLine)
        diagnosis = LenientField.string(container, .diagnosis)
        shortcutSolution = LenientField.string(container, .shortcutSolution)
        conceptTags = LenientField.strings(container, .conceptTags)
        timeFeedback = LenientField.string(container, .timeFeedback)
        answerKeySuspect = LenientField.bool(container, .answerKeySuspect)
        attributionIssue = LenientField.bool(container, .attributionIssue)
        referenceAnswer = LenientField.string(container, .referenceAnswer)
        bbox = LenientField.rect(container, .bbox)
        inkBBox = LenientField.rect(container, .inkBBox)
        kind = PageReplyParsing.kind(LenientField.string(container, .kind))
    }
}

/// Page hint reply: `{"number":"12","hint":"…"}`.
struct PageHintReply: Decodable {
    var number: String?
    var hint: String?

    enum CodingKeys: String, CodingKey {
        case number
        case hint
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = LenientField.string(container, .number)
        hint = LenientField.string(container, .hint)
    }
}

enum PageReplyParsing {
    static func verdict(_ raw: String?) -> PageVerdict? {
        guard let text = raw?.lowercased() else { return nil }
        if text.hasPrefix("correct") || text.hasPrefix("정답") || text == "o" { return .correct }
        if text.hasPrefix("partial") || text.hasPrefix("부분") { return .partial }
        if text.hasPrefix("wrong") || text.hasPrefix("incorrect") || text.hasPrefix("오답") || text == "x" { return .wrong }
        if text.hasPrefix("unfinished") || text.hasPrefix("미완") || text.hasPrefix("incomplete") { return .unfinished }
        if text.hasPrefix("unattempted") || text.hasPrefix("미풀이") || text == "none" { return .unattempted }
        return nil
    }

    static func kind(_ raw: String?) -> ProblemKind? {
        guard let text = raw?.lowercased() else { return nil }
        if text.hasPrefix("choice") || text.hasPrefix("객관") { return .choice }
        if text.hasPrefix("essay") || text.hasPrefix("서술") { return .essay }
        if text.hasPrefix("short") || text.hasPrefix("단답") { return .short }
        return nil
    }
}
