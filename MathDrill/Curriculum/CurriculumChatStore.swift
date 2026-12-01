import Foundation

/// Coach-chat transcripts and photos live on disk (`CurriculumChat/<planID>/`), never in SwiftData: a chat save must
/// not touch `ExamPlan` (its `updatedAt` drives the curriculum tab's refresh and the active-plan order).
enum CurriculumChatStore {
    static let historyFileName = "history.json"

    static func folder(for planID: UUID) -> String {
        "\(FileStore.Folder.curriculumChat.rawValue)/\(planID.uuidString)"
    }

    static func historyPath(for planID: UUID) -> String {
        "\(folder(for: planID))/\(historyFileName)"
    }

    /// A fresh UUID name per photo, so names never collide (also not case-insensitively).
    static func newImagePath(for planID: UUID) -> String {
        "\(folder(for: planID))/\(UUID().uuidString).jpg"
    }

    /// An unreadable or missing file reads as an empty transcript.
    static func load(planID: UUID) -> ChatTranscript {
        guard let data = FileStore.read(historyPath(for: planID)),
              let transcript = try? JSONDecoder().decode(ChatTranscript.self, from: data) else {
            return ChatTranscript()
        }
        return transcript
    }

    /// Keeps the newest `ChatTranscript.messageLimit` messages and deletes the photos of the dropped ones.
    @discardableResult
    static func save(_ transcript: ChatTranscript, planID: UUID) -> ChatTranscript {
        var trimmed = transcript
        if trimmed.messages.count > ChatTranscript.messageLimit {
            let dropped = trimmed.messages.prefix(trimmed.messages.count - ChatTranscript.messageLimit)
            for path in dropped.flatMap(\.imagePaths) {
                FileStore.delete(path)
            }
            trimmed.messages.removeFirst(dropped.count)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(trimmed) {
            try? FileStore.write(data, to: historyPath(for: planID))
        }
        return trimmed
    }

    static func writeImage(_ jpeg: Data, planID: UUID) throws -> String {
        let path = newImagePath(for: planID)
        try FileStore.write(jpeg, to: path)
        return path
    }

    /// Removes the transcript and every photo of the plan.
    static func deleteAll(planID: UUID) {
        FileStore.delete(folder(for: planID))
    }
}
