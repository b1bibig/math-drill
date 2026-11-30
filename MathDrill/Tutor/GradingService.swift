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
    /// Only meaningful when an official answer was given: the model thinks the answer key itself may be wrong.
    var answerKeySuspect = false

    enum CodingKeys: String, CodingKey {
        case verdict
        case errorLine = "error_line"
        case diagnosis
        case shortcutSolution = "shortcut_solution"
        case conceptTags = "concept_tags"
        case timeFeedback = "time_feedback"
        case extractedAnswer = "extracted_answer"
        case answerKeySuspect = "answer_key_suspect"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        verdict = GradingReply.string(container, .verdict)
        errorLine = GradingReply.string(container, .errorLine)
        diagnosis = GradingReply.string(container, .diagnosis)
        shortcutSolution = GradingReply.string(container, .shortcutSolution)
        timeFeedback = GradingReply.string(container, .timeFeedback)
        extractedAnswer = GradingReply.string(container, .extractedAnswer)
        answerKeySuspect = GradingReply.bool(container, .answerKeySuspect)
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

    /// Accepts true/false, "true"/"yes"/"예", or 1/0.
    private static func bool(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Bool {
        if let flag = try? container.decodeIfPresent(Bool.self, forKey: key) {
            return flag
        }
        if let text = string(container, key)?.lowercased() {
            return ["true", "yes", "1", "예", "y"].contains(text)
        }
        return false
    }

    var parsedVerdict: Verdict? {
        guard let raw = verdict?.lowercased() else { return nil }
        if raw.hasPrefix("correct") || raw.hasPrefix("정답") || raw == "o" { return .correct }
        if raw.hasPrefix("partial") || raw.hasPrefix("부분") { return .partial }
        if raw.hasPrefix("wrong") || raw.hasPrefix("incorrect") || raw.hasPrefix("오답") || raw == "x" { return .wrong }
        return nil
    }
}

/// Reply of the blind first pass: only what the student wrote as the final answer.
struct FastAnswerReply: Decodable {
    var extractedAnswer: String?
    var confidence: String?

    enum CodingKeys: String, CodingKey {
        case extractedAnswer = "extracted_answer"
        case confidence
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let answer = (try? container.decodeIfPresent(FlexibleString.self, forKey: .extractedAnswer))?.value
        let trimmed = answer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        extractedAnswer = trimmed.isEmpty ? nil : trimmed
        confidence = (try? container.decodeIfPresent(FlexibleString.self, forKey: .confidence))?.value
    }

    var isHighConfidence: Bool {
        let raw = (confidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return raw.hasPrefix("high") || raw == "높음"
    }
}

/// Which grading path to run.
/// - auto: fast OCR-model pass when its gate allows, otherwise (or on any doubt) the tutor model.
/// - tutor: tutor model directly (e.g. "튜터 정밀 풀이 보기" after a fast result).
/// - deep: the optional deep model (e.g. Opus), only from an explicit button.
enum GradingMode: String {
    case auto
    case tutor
    case deep
}

@MainActor
enum GradingService {
    enum GradingError: LocalizedError {
        case unreadableVerdict
        case deepModelMissing

        var errorDescription: String? {
            switch self {
            case .unreadableVerdict: return "채점 결과에서 정오 판정을 읽지 못했습니다. 다시 시도해 주세요."
            case .deepModelMissing: return "설정에서 정밀 모델 이름을 입력하세요."
            }
        }
    }

    static let maxTokens = 2500
    /// Deep models think adaptively; a small budget is eaten by thinking and leaves an empty answer.
    static let deepMaxTokens = 12_000
    /// The blind pass only reads one answer, but Haiku-class models may think first.
    static let fastMaxTokens = 1000

    /// Shown as the first diagnosis line when the tutor flags the answer key; the view turns it into a banner.
    static let answerKeySuspectMarker = "⚠ 정답표 확인 필요"

    static let systemPrompt = """
    You are a Korean high-school math teacher grading a student's handwritten solution.
    Return ONLY one JSON object, no code fences, with exactly these keys:
    {"verdict":"correct|partial|wrong","extracted_answer":"","error_line":"","diagnosis":"","shortcut_solution":"","concept_tags":[],"time_feedback":"","answer_key_suspect":false}
    - verdict: correct = right final answer with sound reasoning; partial = right direction but a gap or slip, or an incomplete answer; wrong = wrong answer or wrong approach.
    - extracted_answer: the final answer as you read it from the handwriting ("" if none).
    - error_line: copy the FIRST incorrect line of the student's work as written ("" if correct).
    - diagnosis: 1-3 sentences on why it went wrong or what was weak (conceptual gap, calculation slip, misreading).
    - shortcut_solution: the fastest exam-day solution, the way a top student solves CSAT questions 1-18 under time pressure; 3-8 short lines.
    - concept_tags: 1-4 short Korean concept names.
    - time_feedback: one sentence on pacing using the timing data (reading vs solving vs stalls, versus the time limit).
    - answer_key_suspect: only when an official answer is given. true if the student's work is mathematically sound but disagrees with the official answer, or the official answer looks inconsistent with the problem itself; otherwise false.
    Write all text in Korean. Write math in $...$. Inside JSON strings escape every backslash as \\\\ (e.g. \\\\frac).
    """

    /// Blind pass: the official answer is never sent, so the model cannot "see" what it expects.
    static let fastSystemPrompt = """
    You read the FINAL ANSWER from a photo of a student's handwritten math work. You do not grade or solve anything.
    Return ONLY one JSON object, no code fences: {"extracted_answer":"","confidence":"high|low"}
    - Prefer an answer that is boxed, circled or underlined; otherwise take the result on the last line of the work.
    - extracted_answer: the answer exactly as written, math only (e.g. 3, -1/2, 2√3, ㄱ,ㄷ). For a chosen multiple-choice option give its number.
    - confidence: "high" only when exactly one final answer is clearly identifiable and legible. Use "low" when several candidates compete, crossed-out or erased marks make it ambiguous, the writing is hard to read, or no final answer is visible (then extracted_answer is "").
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

    static func officialAnswer(of problem: ProblemItem) -> String? {
        let answer = (problem.officialAnswer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.isEmpty ? nil : answer
    }

    /// Two-tier waterfall. `.auto` tries the cheap blind OCR pass first and falls through to the tutor model
    /// on any doubt; `.tutor` and `.deep` skip the fast pass. Re-grading an already graded attempt is safe:
    /// fields are overwritten and `ReviewScheduler.apply` is idempotent for the same attempt.
    static func grade(_ attempt: AttemptRecord, mode: GradingMode = .auto, context: ModelContext) async throws {
        guard let problem = attempt.problem else { throw TutorPayload.PayloadError.missingProblemImage }
        let drawing = snapshotDrawing(of: attempt)

        if mode == .auto, await gradeFast(attempt, problem: problem, drawing: drawing, context: context) {
            return
        }
        try await gradeWithTutor(attempt, problem: problem, drawing: drawing, deep: mode == .deep, context: context)
    }

    // MARK: - Tier 1: blind OCR read + local comparison

    /// Returns true only when the attempt was finished as a fast "correct". Every failure (missing settings,
    /// network, JSON, low confidence, mismatch, undecidable) returns false so the caller falls through to the tutor.
    private static func gradeFast(_ attempt: AttemptRecord,
                                  problem: ProblemItem,
                                  drawing: PKDrawing,
                                  context: ModelContext) async -> Bool {
        guard AppPreferences.fastGradeWithOCRModel,
              !AppPreferences.ocrModel.isEmpty,
              let official = officialAnswer(of: problem),
              !problem.isMultiStep,
              !attempt.markedUneasy,
              !attempt.isOvertime,
              !drawing.strokes.isEmpty,
              let jpeg = DrawingExporter.gradingJPEG(from: drawing,
                                                     excludeHighlighter: AppPreferences.excludeHighlighterInGrading) else {
            return false
        }

        let result: ChatResult
        do {
            let client = try OpenAIClient.fromSettings()
            let model = try APIConfiguration.requireOCRModel()
            let parts: [ChatContentPart] = [
                .text("[답 형식] \(AnswerMatcher.formatHint(for: official))"),
                .text("[학생 필기 이미지]"),
                .jpeg(jpeg),
                .text("학생이 쓴 최종 답만 JSON으로 답하세요.")
            ]
            result = try await client.chat(model: model,
                                           messages: [.system(fastSystemPrompt), .user(parts)],
                                           maxTokens: fastMaxTokens)
        } catch {
            return false
        }
        UsageRecorder.record(result, purpose: .fastGrading, in: context)

        guard let reply = try? LenientJSON.decode(FastAnswerReply.self, from: result.text),
              reply.isHighConfidence,
              let extracted = reply.extractedAnswer else { return false }

        // Re-read the gates: △ can be tapped while the call is in flight.
        guard !attempt.markedUneasy, !attempt.isOvertime, !problem.isMultiStep else { return false }
        guard AnswerMatcher.compare(official, extracted) == .equal else { return false }

        attempt.verdict = .correct
        attempt.gradingTier = .fast
        attempt.errorLine = nil
        attempt.diagnosis = "인식한 답: \(extracted) · 공식 정답: \(official)"
        attempt.shortcutSolution = nil
        attempt.conceptTags = []
        attempt.timeFeedback = nil
        attempt.gradedAt = Date()
        attempt.gradingModel = result.model
        ReviewScheduler.apply(attempt, in: context)
        try? context.save()
        return true
    }

    // MARK: - Tier 2: tutor (or deep) model

    private static func gradeWithTutor(_ attempt: AttemptRecord,
                                       problem: ProblemItem,
                                       drawing: PKDrawing,
                                       deep: Bool,
                                       context: ModelContext) async throws {
        let client: OpenAIClient
        let model: String
        if deep {
            guard let deepModel = APIConfiguration.deepModelIfSet() else { throw GradingError.deepModelMissing }
            model = deepModel
            client = try OpenAIClient.fromSettings(timeout: OpenAIClient.deepTimeout)
        } else {
            model = try APIConfiguration.requireTutorModel()
            client = try OpenAIClient.fromSettings()
        }

        var parts = try TutorPayload.problemParts(for: problem)
        let handwriting = TutorPayload.handwritingParts(from: drawing)
        if handwriting.isEmpty {
            parts.append(.text("[학생 필기 없음] 학생이 아무것도 쓰지 않았습니다."))
        } else {
            parts += handwriting
        }
        parts.append(.text(timingSummary(for: attempt, problem: problem)))
        let official = officialAnswer(of: problem)
        if let official {
            parts.append(.text("""
            [공식 정답] \(official) — 학생의 최종 답이 이와 동치일 때만 correct 또는 partial이 가능합니다. \
            학생 풀이가 수학적으로 옳은데 공식 정답과 다르거나, 공식 정답이 문제와 모순되어 보이면 answer_key_suspect를 true로 하세요.
            """))
        }
        parts.append(.text("위 풀이를 채점해 JSON으로만 답하세요."))

        let messages: [ChatMessage] = [.system(systemPrompt), .user(parts)]
        // Deep (Opus-class) models reject `temperature`, so it is omitted entirely there.
        let result = try await client.chat(model: model,
                                           messages: messages,
                                           maxTokens: deep ? deepMaxTokens : maxTokens,
                                           temperature: deep ? nil : 0)
        UsageRecorder.record(result, purpose: deep ? .deepGrading : .grading, in: context)

        let reply = try LenientJSON.decode(GradingReply.self, from: result.text)
        guard let verdict = reply.parsedVerdict else { throw GradingError.unreadableVerdict }

        attempt.verdict = verdict
        attempt.gradingTier = deep ? .deep : .tutor
        attempt.errorLine = verdict == .correct ? nil : reply.errorLine
        attempt.diagnosis = composeDiagnosis(reply, officialAnswer: official)
        attempt.shortcutSolution = reply.shortcutSolution
        attempt.conceptTags = reply.conceptTags
        attempt.timeFeedback = reply.timeFeedback
        attempt.gradedAt = Date()
        attempt.gradingModel = result.model
        ReviewScheduler.apply(attempt, in: context)
        try? context.save()
    }

    /// The schema has no answer columns, so the read-back answer, the official answer and the answer-key flag
    /// lead the diagnosis text.
    private static func composeDiagnosis(_ reply: GradingReply, officialAnswer: String?) -> String? {
        var lines: [String] = []
        if officialAnswer != nil && reply.answerKeySuspect {
            lines.append("\(answerKeySuspectMarker) — 풀이가 맞는데 정답표와 다를 수 있습니다.")
        }
        var answers: [String] = []
        if let answer = reply.extractedAnswer {
            answers.append("인식한 답: \(answer)")
        }
        if let officialAnswer {
            answers.append("공식 정답: \(officialAnswer)")
        }
        if !answers.isEmpty {
            lines.append(answers.joined(separator: " · "))
        }
        if let diagnosis = reply.diagnosis {
            lines.append(diagnosis)
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func isAnswerKeySuspect(_ attempt: AttemptRecord) -> Bool {
        attempt.diagnosis?.hasPrefix(answerKeySuspectMarker) ?? false
    }

    /// Diagnosis without the answer-key flag line (the view shows that as a banner instead).
    static func displayDiagnosis(_ attempt: AttemptRecord) -> String? {
        guard let diagnosis = attempt.diagnosis else { return nil }
        guard isAnswerKeySuspect(attempt) else { return diagnosis }
        let rest = diagnosis.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
        return rest.joined(separator: "\n")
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
        let mode: GradingMode
        var id: UUID { attempt.id }
    }

    private(set) var inFlight: Set<UUID> = []
    private(set) var inFlightModes: [UUID: GradingMode] = [:]
    private(set) var failures: [Failure] = []
    /// Bumped after each successful grading so dependent views can refresh.
    private(set) var completedCount = 0

    func isGrading(_ attempt: AttemptRecord) -> Bool {
        inFlight.contains(attempt.id)
    }

    /// The mode of the grading currently running for this attempt, if any.
    func mode(for attempt: AttemptRecord) -> GradingMode? {
        inFlightModes[attempt.id]
    }

    func failure(for attempt: AttemptRecord) -> String? {
        failures.first { $0.id == attempt.id }?.message
    }

    func grade(_ attempt: AttemptRecord, mode: GradingMode = .auto, context: ModelContext) {
        let attemptID = attempt.id
        guard !inFlight.contains(attemptID) else { return }
        failures.removeAll { $0.id == attemptID }
        inFlight.insert(attemptID)
        inFlightModes[attemptID] = mode
        Task {
            do {
                try await GradingService.grade(attempt, mode: mode, context: context)
                completedCount += 1
            } catch {
                failures.append(Failure(attempt: attempt, message: error.localizedDescription, mode: mode))
            }
            inFlight.remove(attemptID)
            inFlightModes[attemptID] = nil
        }
    }

    /// Re-runs a failed grading with the mode it originally used.
    func retry(_ failure: Failure, context: ModelContext) {
        grade(failure.attempt, mode: failure.mode, context: context)
    }

    func dismissFailure(_ failure: Failure) {
        failures.removeAll { $0.id == failure.id }
    }
}
