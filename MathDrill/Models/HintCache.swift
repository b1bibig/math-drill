import Foundation
import SwiftData

@Model
final class HintCache {
    @Attribute(.unique) var id: UUID
    var problem: ProblemItem?
    var level: Int
    var content: String
    var model: String
    var createdAt: Date
    var drawingSnapshotRelativePath: String?

    init(level: Int, content: String, model: String) {
        self.id = UUID()
        self.level = level
        self.content = content
        self.model = model
        self.createdAt = Date()
    }
}
