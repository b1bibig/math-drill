import Foundation
import UIKit

/// OCR for a single cropped problem (used for manual crops that have no text yet).
enum ProblemTranscriber {
    static let systemPrompt = """
    Transcribe the math problem in the image.
    Output only the problem text in Markdown with math in $...$ (inline) or $$...$$ (display).
    Keep answer choices, sub-steps and line breaks. Describe figures briefly in square brackets, e.g. [그림: 좌표평면 위의 포물선].
    Do not solve the problem and do not add any commentary.
    """

    static func transcribe(problem image: UIImage, client: OpenAIClient, model: String) async throws -> ChatResult {
        guard let jpeg = ImageEncoder.jpegData(image) else { throw OpenAIClientError.invalidResponse }
        let messages: [ChatMessage] = [
            .system(systemPrompt),
            .user([.text("이 문제를 그대로 옮겨 적으세요."), .jpeg(jpeg)])
        ]
        let result = try await client.chat(model: model, messages: messages, maxTokens: 2048)
        guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OpenAIClientError.emptyContent
        }
        return result
    }

    /// Strips a wrapping ```markdown fence if the model added one.
    static func cleaned(_ text: String) -> String {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```") {
            if let newline = body.firstIndex(of: "\n") {
                body = String(body[body.index(after: newline)...])
            }
            if body.hasSuffix("```") {
                body = String(body.dropLast(3))
            }
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
