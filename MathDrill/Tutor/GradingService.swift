import Foundation
import Observation
import PencilKit
import SwiftData

/// Model reply for grading. Every field is optional and type-tolerant because relays and models vary.
struct GradingReply: Decodable {
    var verdict: String?
    var errorLine: String?
    var diagnosis: String?
    var shortcutSolution: String?
    var conceptTags: [String] = []
    var timeFeedback: String?
    var extractedAnswer: String?

    enum CodingKeys: String, CodingKey {
        case verdict
        case errorLine = "error_line"
        case diagnosis
        case shortcutSolution = "shortcut_solution"
        case conceptTags = "concept_tags"
        case timeFeedback = "time_feedback"
        case extractedAnswer = "extracted_answer"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        verdict = GradingReply.string(container, .verdict)
        errorLine = GradingReply.string(container, .errorLine)
        diagnosis = GradingReply.string(container, .diagnosis)
        shortcutSolution = GradingReply.string(container, .shortcutSolution)
        timeFeedback = GradingReply.string(container, .timeFeedback)
        extractedAnswer = GradingReply.string(container, .extractedAnswer)
        if let tags = try? container.decodeIfPresent([String].self, forKey: .conceptTags) {
            conceptTags = tags
        } else if let joined = GradingReply.string(container, .conceptTags) {
            conceptTags = joined.split(separator: ",").map { String($0) }
        }
        conceptTags = conceptTags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func string(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        if let text = try? container.decodeIfPresent(String.self, forKey: key) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = try? container.decodeIfPresent(Double.self, forKey: key) {
            let isSmallInteger = number.rounded() == number && abs(number) < 1e15
            return isSmallInteger ? String(Int(number)) : String(number)
        }
        return nil
    }

    var parsedVerdict: Verdict? {
        guard let raw = verdict?.lowercased() else { return nil }
        if raw.hasPrefix("correct") || raw.hasPrefix("정답") || raw == "o" { return .correct }
        if raw.hasPrefix("partial") || raw.hasPrefix("부분") { return .partial }
        if raw.hasPrefix("wrong") || raw.hasPrefix("incorrect") || raw.hasPrefix("오답") || raw == "x" { return .wrong }
        return nil
    }
}

@MainActor
enum GradingService {
    enum GradingError: LocalizedError {
        case unreadableVerdict

        var errorDescription: String? {
            switch self {
            case .unreadableVerdict: return "채점 결과에서 정오 판정을 읽지 못했습니다. 다시 시도해 주세요."
            }
        }
    }

    static let maxTokens = 2500

    static let systemPrompt = """
    You are a Korean high-school math teacher grading a student's handwritten solution.
    Return ONLY one JSON object, no code fences, with exactly these keys:
    {"verdict":"correct|partial|wrong","extracted_answer":"","error_line":"","diagnosis":"","shortcut_solution":"","concept_tags":[],"time_feedback":""}
    - verdict: correct = right final answer with sound reasoning; partial = right direction but a gap or slip, or an incomplete answer; wrong = wrong answer or wrong approach.
    - extracted_answer: the final answer as you read it from the handwriting ("" if none).
    - error_line: copy the FIRST incorrect line of the student's work as written ("" if correct).
    - diagnosis: 1-3 sentences on why it went wrong or what was weak (conceptual gap, calculation slip, misreading).
    - shortcut_solution: the fastest exam-day solution, the way a top student solves CSAT questions 1-18 under time pressure; 3-8 short lines.
    - concept_tags: 1-4 short Korean concept names.
    - time_feedback: one sentence on pacing using the timing data (reading vs solving vs stalls, versus the time limit).
    Write all text in Korean. Write math in $...$. Inside JSON strings escape every backslash as \\\\ (e.g. \\\\frac).
    """

    static func timingSummary(for attempt: AttemptRecord, problem: ProblemItem) -> String {
        let kind = problem.isMultiStep ? "서술형" : "기본"
        let verdict = attempt.isOvertime ? "시간초과" : "기준 이내"
        return """
        [풀이 시간] 독해 \(Int(attempt.readSeconds))초 · 풀이 \(Int(attempt.solveSeconds))초 · \
        멈춤 \(attempt.stallCount)회(\(Int(attempt.stallSeconds))초) · 합계 \(Int(attempt.totalWorkSeconds))초
        [기준 시간] \(Int(attempt.overtimeLimitSeconds))초(\(kind)) → \(verdict)
        [사용한 힌트] \(attempt.hintsUsed)단계
        """
    }

    static func grade(_ attempt: AttemptRecord, context: ModelContext) async throws {
        guard let problem = attempt.problem else { throw TutorPayload.PayloadError.missingProblemImage }
        let client = try OpenAIClient.fromSettings()
        let model = try APIConfiguration.requireTutorModel()

        var parts = try TutorPayload.problemParts(for: problem)
        let handwriting = TutorPayload.handwritingParts(from: snapshotDrawing(of: attempt))
        if handwriting.isEmpty {
            parts.append(.text("[학생 필기 없음] 학생이 아무것도 쓰지 않았습니다."))
        } else {
            parts += handwriting
        }
        parts.append(.text(timingSummary(for: attempt, problem: problem)))
        parts.append(.text("위 풀이를 채점해 JSON으로만 답하세요."))

        let messages: [ChatMessage] = [.system(systemPrompt), .user(parts)]
        let result = try await client.chat(model: model, messages: messages, maxTokens: maxTokens)
        UsageRecorder.record(result, purpose: .grading, in: context)

        let reply = try LenientJSON.decode(GradingReply.self, from: result.text)
        guard let verdict = reply.parsedVerdict else { throw GradingError.unreadableVerdict }

        attempt.verdict = verdict
        attempt.errorLine = verdict == .correct ? nil : reply.errorLine
        attempt.diagnosis = composeDiagnosis(reply)
        attempt.shortcutSolution = reply.shortcutSolution
        attempt.conceptTags = reply.conceptTags
        attempt.timeFeedback = reply.timeFeedback
        attempt.gradedAt = Date()
        attempt.gradingModel = result.model
        ReviewScheduler.apply(attempt, in: context)
        try? context.save()
    }

    /// The schema has no answer column, so the read-back answer leads the diagnosis text.
    private static func composeDiagnosis(_ reply: GradingReply) -> String? {
        var lines: [String] = []
        if let answer = reply.extractedAnswer {
            lines.append("인식한 답: \(answer)")
        }
        if let diagnosis = reply.diagnosis {
            lines.append(diagnosis)
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func snapshotDrawing(of attempt: AttemptRecord) -> PKDrawing {
        guard let path = attempt.drawingSnapshotRelativePath,
              let data = FileStore.read(path),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }
}

/// Runs grading independently of any screen so the student can move on while it finishes.
@MainActor
@Observable
final class GradingCenter {
    static let shared = GradingCenter()

    struct Failure: Identifiable {
        let attempt: AttemptRecord
        let message: String
        var id: UUID { attempt.id }
    }

    private(set) var inFlight: Set<UUID> = []
    private(set) var failures: [Failure] = []
    /// Bumped after each successful grading so dependent views can refresh.
    private(set) var completedCount = 0

    func isGrading(_ attempt: AttemptRecord) -> Bool {
        inFlight.contains(attempt.id)
    }

    func failure(for attempt: AttemptRecord) -> String? {
        failures.first { $0.id == attempt.id }?.message
    }

    func grade(_ attempt: AttemptRecord, context: ModelContext) {
        let attemptID = attempt.id
        guard !inFlight.contains(attemptID) else { return }
        failures.removeAll { $0.id == attemptID }
        inFlight.insert(attemptID)
        Task {
            do {
                try await GradingService.grade(attempt, context: context)
                completedCount += 1
            } catch {
                failures.append(Failure(attempt: attempt, message: error.localizedDescription))
            }
            inFlight.remove(attemptID)
        }
    }

    func dismissFailure(_ failure: Failure) {
        failures.removeAll { $0.id == failure.id }
    }
}
