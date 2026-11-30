import Foundation
import SwiftData

@Model
final class ReviewItem {
    @Attribute(.unique) var id: UUID
    var problem: ProblemItem?
    var reasonRaw: String
    /// Index into `ReviewItem.intervalsInDays`.
    var stage: Int = 0
    var dueAt: Date
    var createdAt: Date
    var lastReviewedAt: Date?
    var reviewCount: Int = 0
    var isGraduated: Bool = false

    static let intervalsInDays: [Int] = [1, 3, 7]

    init(reason: ReviewReason, dueAt: Date) {
        self.id = UUID()
        self.reasonRaw = reason.rawValue
        self.dueAt = dueAt
        self.createdAt = Date()
    }

    var reason: ReviewReason {
        ReviewReason(rawValue: reasonRaw) ?? .wrong
    }
}
