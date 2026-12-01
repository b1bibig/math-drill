import Foundation
import UIKit

struct TokenUsage: Equatable {
    var promptTokens: Int
    var completionTokens: Int
    var totalTokens: Int
}

struct ChatResult {
    let text: String
    let model: String
    let usage: TokenUsage?
    let latencySeconds: Double
    /// `finish_reason` of the first choice; "length" means the output hit max_tokens and was cut off.
    var finishReason: String? = nil

    var wasTruncated: Bool { finishReason?.lowercased() == "length" }
}

enum ChatContentPart {
    case text(String)
    case jpeg(Data)
}

struct ChatMessage {
    enum Role: String {
        case system
        case user
        case assistant
    }

    let role: Role
    let parts: [ChatContentPart]

    static func system(_ text: String) -> ChatMessage {
        ChatMessage(role: .system, parts: [.text(text)])
    }

    static func user(_ parts: [ChatContentPart]) -> ChatMessage {
        ChatMessage(role: .user, parts: parts)
    }

    fileprivate var jsonObject: [String: Any] {
        if parts.count == 1, case .text(let text) = parts[0] {
            return ["role": role.rawValue, "content": text]
        }
        let content: [[String: Any]] = parts.map { part -> [String: Any] in
            switch part {
            case .text(let text):
                return ["type": "text", "text": text]
            case .jpeg(let data):
                return ["type": "image_url", "image_url": ["url": ImageEncoder.dataURL(forJPEG: data)]]
            }
        }
        return ["role": role.rawValue, "content": content]
    }
}

enum OpenAIClientError: LocalizedError {
    case invalidResponse
    case http(status: Int, body: String)
    case emptyContent
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "서버 응답 형식을 알 수 없습니다."
        case .http(let status, let body):
            if status == 413 {
                return "HTTP 413: 요청이 너무 큽니다. 서버(리버스 프록시)의 본문 크기 제한을 늘려주세요."
            }
            return "HTTP \(status): \(body)"
        case .emptyContent:
            return "모델 응답이 비어 있습니다."
        case .transport(let message):
            return "네트워크 오류: \(message)"
        }
    }
}

/// Minimal OpenAI-compatible `/chat/completions` client (non-streaming).
final class OpenAIClient {
    static let timeout: TimeInterval = 150
    /// Deep-model calls (adaptive thinking, 10k+ output tokens) need far longer than the default.
    static let deepTimeout: TimeInterval = 240

    private let configuration: APIConfiguration
    private let session: URLSession
    private let timeout: TimeInterval

    init(configuration: APIConfiguration, timeout: TimeInterval = OpenAIClient.timeout) {
        self.configuration = configuration
        self.timeout = timeout
        let sessionConfiguration = URLSessionConfiguration.default
        sessionConfiguration.timeoutIntervalForRequest = timeout
        sessionConfiguration.timeoutIntervalForResource = timeout * 2
        sessionConfiguration.waitsForConnectivity = false
        self.session = URLSession(configuration: sessionConfiguration)
    }

    static func fromSettings(timeout: TimeInterval = OpenAIClient.timeout) throws -> OpenAIClient {
        OpenAIClient(configuration: try APIConfiguration.current(), timeout: timeout)
    }

    func chat(model: String,
              messages: [ChatMessage],
              maxTokens: Int) async throws -> ChatResult {
        // Sampling parameters (`temperature`, `top_p`, `top_k`) are never sent: current Claude models reject
        // non-default values with HTTP 400, so the request body has no way to carry them.
        let body: [String: Any] = [
            "model": model,
            "messages": messages.map { $0.jsonObject },
            "max_tokens": maxTokens,
            "stream": false
        ]

        var request = URLRequest(url: configuration.endpoint.chatCompletionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let started = Date()
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            throw OpenAIClientError.transport(error.localizedDescription)
        }
        let (data, response) = result
        let latency = Date().timeIntervalSince(started)

        guard let http = response as? HTTPURLResponse else { throw OpenAIClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let snippet = String(decoding: data.prefix(400), as: UTF8.self)
            throw OpenAIClientError.http(status: http.statusCode, body: snippet)
        }

        let decoded: CompletionResponse
        do {
            decoded = try JSONDecoder().decode(CompletionResponse.self, from: data)
        } catch {
            throw OpenAIClientError.invalidResponse
        }

        let text = decoded.choices?.first?.message?.content?.text ?? ""
        let finishReason = decoded.choices?.first?.finish_reason
        var usage: TokenUsage?
        if let raw = decoded.usage {
            let prompt = raw.prompt_tokens ?? 0
            let completion = raw.completion_tokens ?? 0
            usage = TokenUsage(promptTokens: prompt,
                               completionTokens: completion,
                               totalTokens: raw.total_tokens ?? (prompt + completion))
        }
        return ChatResult(text: text,
                          model: decoded.model ?? model,
                          usage: usage,
                          latencySeconds: latency,
                          finishReason: finishReason)
    }
}

// MARK: - Response decoding

private struct CompletionResponse: Decodable {
    let model: String?
    let choices: [Choice]?
    let usage: Usage?

    struct Choice: Decodable {
        let message: Message?
        let finish_reason: String?
    }

    struct Message: Decodable {
        let content: MessageContent?
    }

    struct Usage: Decodable {
        let prompt_tokens: Int?
        let completion_tokens: Int?
        let total_tokens: Int?
    }
}

/// Some relays return `content` as a string, others as an array of `{type, text}` parts.
private struct MessageContent: Decodable {
    let text: String

    private struct Part: Decodable {
        let type: String?
        let text: String?
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            text = string
        } else if let parts = try? container.decode([Part].self) {
            text = parts.compactMap { $0.text }.joined()
        } else {
            text = ""
        }
    }
}
