import Foundation
import SwiftData

/// Cached Layton-style hint for one problem on a page (M4). Latest per (page, number, level) wins.
@Model
final class PageHint {
    @Attribute(.unique) var id: UUID
    var pageWork: PageWork?
    var normalizedNumber: String
    var numberLabel: String
    var level: Int
    var content: String
    var model: String
    var createdAt: Date
    var drawingSnapshotRelativePath: String?

    init(numberLabel: String, level: Int, content: String, model: String) {
        self.id = UUID()
        self.numberLabel = numberLabel
        self.normalizedNumber = AnswerKey.normalizeNumber(numberLabel)
        self.level = level
        self.content = content
        self.model = model
        self.createdAt = Date()
    }
}
