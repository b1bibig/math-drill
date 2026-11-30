import Foundation
import SwiftData

@Model
final class SmokeRecord {
    var createdAt: Date
    var note: String

    init(createdAt: Date = .now, note: String = "") {
        self.createdAt = createdAt
        self.note = note
    }
}
