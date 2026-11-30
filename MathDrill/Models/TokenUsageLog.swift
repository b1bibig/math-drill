import Foundation
import SwiftData

@Model
final class TokenUsageLog {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    /// "yyyy-MM" in the device calendar; lets the settings screen filter a month without date math in #Predicate.
    var monthKey: String
    var purposeRaw: String
    var model: String
    var promptTokens: Int
    var completionTokens: Int
    var totalTokens: Int

    init(purpose: APICallPurpose, model: String, promptTokens: Int, completionTokens: Int, totalTokens: Int, date: Date = Date()) {
        self.id = UUID()
        self.createdAt = date
        self.monthKey = TokenUsageLog.monthKey(for: date)
        self.purposeRaw = purpose.rawValue
        self.model = model
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
    }

    var purpose: APICallPurpose {
        APICallPurpose(rawValue: purposeRaw) ?? .connectionTest
    }

    static func monthKey(for date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
    }
}
