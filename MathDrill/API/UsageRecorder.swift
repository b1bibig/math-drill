import Foundation
import SwiftData

enum UsageRecorder {
    static func record(_ result: ChatResult, purpose: APICallPurpose, in context: ModelContext) {
        // Relays that omit `usage` still count as a call; tokens are recorded as 0.
        let usage = result.usage ?? TokenUsage(promptTokens: 0, completionTokens: 0, totalTokens: 0)
        let log = TokenUsageLog(
            purpose: purpose,
            model: result.model,
            promptTokens: usage.promptTokens,
            completionTokens: usage.completionTokens,
            totalTokens: usage.totalTokens
        )
        context.insert(log)
        try? context.save()
    }
}
