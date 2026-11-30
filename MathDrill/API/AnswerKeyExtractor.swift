import Foundation
import UIKit

/// Reads a quick answer key ("빠른 정답표") with the OCR model, one page image per call.
/// One call per page keeps each response short (no output truncation, no 413 on big multi-image bodies)
/// and lets a single failed page be retried on its own.
enum AnswerKeyExtractor {
    /// Answer keys are dense small print: send more pixels than the default 1500 / q0.7.
    static let imageLongSide: CGFloat = 2200
    static let jpegQuality: CGFloat = 0.8
    static let maxTokens = 8192

    static let systemPrompt = """
    You transcribe the quick answer key ("빠른 정답표") page of a Korean math workbook.
    Return ONLY one JSON object, no code fences, no prose, in exactly this shape:
    {"entries":[{"p":"12","n":"3","a":"④"}]}

    Rules:
    - One entry per answer, in reading order (column by column, top to bottom). Do not skip, merge, reorder or invent entries.
    - n: the problem number exactly as printed, keeping sub-question marks and prefixes (e.g. "12", "12(1)", "유제3", "A1").
    - a: the answer exactly as printed. Keep circled choice numbers as printed (①②③④⑤), fractions as 1/2, roots as √3, combination choices as ㄱ,ㄷ.
      If the key says 해설 참조 / 풀이 참조, or the answer is a long written explanation or proof, write "해설참조".
    - p: the textbook page number this answer belongs to, when the key groups answers under page headings such as "12쪽", "p.12" or "12~13"; use the first page of a range. Use "" when there is no page grouping.
    - Ignore titles, unit names, headers and footers that are not answers.
    - Inside JSON strings escape every backslash.
    If the page has no answers, return {"entries":[]}.
    """

    enum ExtractError: LocalizedError {
        case truncated
        case unreadable

        var errorDescription: String? {
            switch self {
            case .truncated:
                return "이 페이지는 응답이 잘렸습니다 — 반으로 나눠 다시 시도하세요."
            case .unreadable:
                return "정답표를 읽지 못했습니다. 사진을 더 밝고 반듯하게 찍어 다시 시도하세요."
            }
        }
    }

    /// Sends one page image and returns the entries plus the call result (for usage logging).
    /// The call result is returned even when parsing fails, via `onResult`, so usage is never lost.
    static func extract(page image: UIImage,
                        client: OpenAIClient,
                        model: String,
                        onResult: (ChatResult) -> Void) async throws -> [AnswerKeyEntry] {
        guard let jpeg = ImageEncoder.jpegData(image, maxLongSide: imageLongSide, quality: jpegQuality) else {
            throw ExtractError.unreadable
        }
        let messages: [ChatMessage] = [
            .system(systemPrompt),
            .user([.text("이 정답표 페이지의 모든 정답을 JSON으로만 답하세요."), .jpeg(jpeg)])
        ]
        let result = try await client.chat(model: model, messages: messages, maxTokens: maxTokens)
        onResult(result)
        if result.wasTruncated { throw ExtractError.truncated }
        guard !result.text.isEmpty else { throw OpenAIClientError.emptyContent }
        guard let entries = parse(result.text) else { throw ExtractError.unreadable }
        return entries
    }

    /// nil when no JSON could be read at all; an empty array is a valid "no answers on this page".
    static func parse(_ text: String) -> [AnswerKeyEntry]? {
        let raw: [AnswerKeyEntry]
        if let wrapped = try? LenientJSON.decode(RawResponse.self, from: text) {
            raw = wrapped.entries
        } else if let bare = try? LenientJSON.decode([AnswerKeyEntry].self, from: text) {
            raw = bare
        } else {
            return nil
        }
        return raw.filter { !$0.number.isEmpty }
    }

    /// Splits a page into top and bottom halves for the "반으로 나눠 다시" retry after truncation.
    static func halves(of image: UIImage) -> [UIImage] {
        let top = NormalizedRect(x0: 0, y0: 0, x1: NormalizedRect.scale, y1: NormalizedRect.scale / 2)
        let bottom = NormalizedRect(x0: 0, y0: NormalizedRect.scale / 2, x1: NormalizedRect.scale, y1: NormalizedRect.scale)
        return [top, bottom].compactMap { ImageCropper.crop(image, to: $0) }
    }

    private struct RawResponse: Decodable {
        let entries: [AnswerKeyEntry]
    }
}
