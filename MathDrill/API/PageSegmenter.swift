import Foundation
import UIKit

/// One problem candidate on a page, already padded and snapped, ready for user review.
struct SegmentCandidate: Identifiable, Equatable {
    let id: UUID
    var number: String
    var rect: NormalizedRect
    var latexMarkdown: String?
    var isMultiStep: Bool
    var hasDiagram: Bool
}

enum PageSegmenter {
    static let paddingFraction = 0.025

    static let systemPrompt = """
    You segment a scanned Korean math workbook page into individual problems.
    Return ONLY a JSON object, no prose, in exactly this shape:
    {"problems":[{"number":"12","bbox":[x0,y0,x1,y1],"latex_markdown":"...","is_multi_step":false,"has_diagram":false}]}

    Rules:
    - bbox = [left, top, right, bottom] in integers normalized to 0..1000 relative to the image width/height, origin at top-left.
    - The bbox must cover the whole problem: number, statement, formulas, answer choices and any figure/table that belongs to it.
    - Ignore everything that is not a problem: page numbers, running headers/footers, unit titles, answer check boxes, and footer notes such as "맞힌 문항을 색칠해 보세요".
    - A problem split into "단계 1", "단계 2", "단계 3" (or similar sub-steps) is ONE problem: one bbox around all steps and is_multi_step=true.
    - has_diagram=true when the problem includes a graph, figure or table.
    - latex_markdown: the problem text in Markdown with math in $...$ (inline) or $$...$$ (display). Include answer choices.
    - Inside JSON strings every LaTeX backslash must be doubled (write \\\\frac, \\\\sqrt).
    - Order problems in reading order. If there are no problems, return {"problems":[]}.
    """

    /// Sends one page image to the OCR model and returns raw (unsnapped) candidates plus the call result.
    static func segment(page image: UIImage, client: OpenAIClient, model: String) async throws -> ([SegmentCandidate], ChatResult) {
        guard let jpeg = ImageEncoder.jpegData(image) else { throw OpenAIClientError.invalidResponse }
        let messages: [ChatMessage] = [
            .system(systemPrompt),
            .user([.text("이 페이지의 문제들을 분할해 JSON으로만 답하세요."), .jpeg(jpeg)])
        ]
        let result = try await client.chat(model: model, messages: messages, maxTokens: 4096)
        guard !result.text.isEmpty else { throw OpenAIClientError.emptyContent }
        return (parse(result.text), result)
    }

    static func parse(_ text: String) -> [SegmentCandidate] {
        let rawProblems: [RawProblem]
        if let wrapped = try? LenientJSON.decode(RawResponse.self, from: text) {
            rawProblems = wrapped.problems
        } else if let bare = try? LenientJSON.decode([RawProblem].self, from: text) {
            rawProblems = bare
        } else {
            return []
        }

        return rawProblems.compactMap { raw -> SegmentCandidate? in
            guard let rect = interpretBBox(raw.bbox) else { return nil }
            return SegmentCandidate(
                id: UUID(),
                number: raw.number?.value ?? "",
                rect: rect,
                latexMarkdown: raw.latex_markdown,
                isMultiStep: raw.is_multi_step ?? false,
                hasDiagram: raw.has_diagram ?? false
            )
        }
    }

    /// Accepts [x0,y0,x1,y1]; falls back to [x,y,w,h] when the second corner is not below-right of the first.
    static func interpretBBox(_ values: [Double]?) -> NormalizedRect? {
        guard let values, values.count == 4 else { return nil }
        var rect = NormalizedRect(x0: values[0], y0: values[1], x1: values[2], y1: values[3])
        if rect.x1 <= rect.x0 || rect.y1 <= rect.y0 {
            rect = NormalizedRect(x0: values[0], y0: values[1], x1: values[0] + values[2], y1: values[1] + values[3])
        }
        rect = rect.clamped()
        guard rect.width >= 5, rect.height >= 5 else { return nil }
        return rect
    }

    private struct RawResponse: Decodable {
        let problems: [RawProblem]
    }

    private struct RawProblem: Decodable {
        let number: FlexibleString?
        let bbox: [Double]?
        let latex_markdown: String?
        let is_multi_step: Bool?
        let has_diagram: Bool?
    }
}

/// Decodes either a JSON string or number (models emit `"number": 12` as often as `"12"`).
struct FlexibleString: Decodable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            value = string
        } else if let int = try? container.decode(Int.self) {
            value = String(int)
        } else if let double = try? container.decode(Double.self) {
            value = String(double)
        } else {
            value = ""
        }
    }
}
