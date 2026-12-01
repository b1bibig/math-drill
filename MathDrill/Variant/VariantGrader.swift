import Foundation
import PencilKit
import SwiftData
import UIKit

/// Two-step grading of a variant test (v1.1 요구 3), the same idea as page grading:
/// ① the OCR model (Haiku) reads the final answer blind → `AnswerMatcher` against the variant's answer; a confident
/// match is O at once. ② Anything else goes to the tutor model with the answer and the model solution.
@MainActor
enum VariantGrader {
    static let extractMaxTokens = 1500
    static let tutorMaxTokens = 3000
    static let imageLongSide: CGFloat = 1600
    static let jpegQuality: CGFloat = 0.75

    enum GradeError: LocalizedError {
        case noInk
        case render
        case noVerdict

        var errorDescription: String? {
            switch self {
            case .noInk: return "채점할 필기가 없습니다."
            case .render: return "필기 이미지를 만들지 못했습니다."
            case .noVerdict: return "채점 결과를 읽지 못했습니다. 다시 시도해 주세요."
            }
        }
    }

    static let extractSystemPrompt = """
    You read a photo of a student's handwritten solution (blue ink on white) to ONE math problem. You do not solve or
    grade anything. Return ONLY one JSON object, no code fences:
    {"student_answer":"","confidence":"high|low"}
    - student_answer: the final answer only, math only (3, -1/2, 2√3). Prefer a boxed/circled/underlined value,
      otherwise the result on the last line. For multiple choice, a written option number counts (give it as ③).
      Crossed-out values are never answers. "" when there is no final answer.
    - confidence "high" only when exactly one final answer is clearly legible.
    """

    static let tutorSystemPrompt = """
    You are a Korean high-school math teacher grading a student's handwritten solution (blue ink) to ONE problem.
    You get the problem, its official answer, a model solution, timing and the photo of the work.
    Return ONLY one JSON object, no code fences: {"results":[{"number":"1","verdict":"correct|partial|wrong|unfinished",
    "student_answer":"","error_line":"","diagnosis":"","shortcut_solution":"","concept_tags":[],"time_feedback":"",
    "answer_key_suspect":false}]}
    - verdict: correct = right final answer with sound reasoning; partial = right direction but a gap or slip, or right
      answer with broken reasoning; wrong = wrong answer or approach; unfinished = stopped before a final answer.
    - correct/partial only when the final answer is equivalent to the official answer. If the work is sound but
      disagrees with the official answer, or the official answer looks wrong for the problem, set answer_key_suspect true.
    - error_line: the FIRST incorrect line as written ("" if correct). diagnosis 1-3 sentences.
      shortcut_solution: the fastest exam-day solution, 3-6 short lines. time_feedback: one sentence on the pace.
    Write in Korean. Math in $...$. Inside JSON strings escape every backslash as \\\\ (e.g. \\\\frac).
    """

    /// Grades `attempt` from `drawing` (canvas coordinates of `canvasSize`), writes the verdict and pass flags, saves.
    static func grade(_ attempt: VariantAttempt,
                      drawing: PKDrawing,
                      context: ModelContext,
                      progress: @escaping (String) -> Void = { _ in }) async throws {
        guard !drawing.strokes.isEmpty else { throw GradeError.noInk }
        guard let jpeg = inkJPEG(drawing) else { throw GradeError.render }
        let client = try OpenAIClient.fromSettings()

        // Stroke-based writing time (comparable with page results); the wall clock is already in `solveSeconds`.
        let summary = StrokeTimeline.summarize(drawing.strokes.map(StrokeTimeline.interval(of:)), pauses: [])
        attempt.writingSeconds = summary.writingSeconds
        attempt.withinTime = attempt.solveSeconds <= attempt.targetSeconds

        // ① Blind read.
        var firstPass = "\"\" (판독 안 함)"
        let ocrModel = AppPreferences.ocrModel
        if !ocrModel.isEmpty {
            progress("답 판독 중…")
            if let read = try? await extract(jpeg: jpeg, problem: attempt.problemLaTeX, model: ocrModel,
                                             client: client, context: context) {
                let answer = read.answer ?? ""
                firstPass = answer.isEmpty ? "\"\" (최종 답 없음)" : "\(answer) (\(read.isHigh ? "high" : "low"))"
                if read.isHigh, !answer.isEmpty,
                   AnswerMatcher.compare(attempt.officialAnswer, answer) == .equal {
                    attempt.studentAnswer = answer
                    attempt.verdict = .correct
                    attempt.errorLine = nil
                    attempt.diagnosis = "인식한 답: \(answer) · 정답: \(attempt.officialAnswer) (풀이 과정은 검사하지 않음)"
                    attempt.graderModel = ocrModel
                    finish(attempt, context: context)
                    return
                }
                attempt.studentAnswer = answer.isEmpty ? nil : answer
            }
        }

        // ② Tutor.
        progress("튜터 채점 중…")
        let model = try APIConfiguration.requireTutorModel()
        var lines = ["[문제]\n\(attempt.problemLaTeX)",
                     "[공식 정답] \(attempt.officialAnswer)"]
        if attempt.verifyStatus == .mismatch {
            lines.append("[주의] 이 정답은 독립 검산과 달랐습니다(검산 답: \(attempt.verifyAnswer ?? "?")). 정답이 의심되면 answer_key_suspect를 true로.")
        }
        if let solution = attempt.solutionLaTeX, !solution.isEmpty {
            lines.append("[모범 풀이]\n\(solution)")
        }
        lines.append("[1차 판독] \(firstPass)")
        lines.append("[시간] 풀이 \(ElapsedTimeBadge.format(attempt.solveSeconds)) (필기 \(ElapsedTimeBadge.format(attempt.writingSeconds)), 멈춤 \(summary.stallCount)회) · 목표 \(ElapsedTimeBadge.format(attempt.targetSeconds))")
        let parts: [ChatContentPart] = [.text(lines.joined(separator: "\n")),
                                        .text("[학생 풀이]"), .jpeg(jpeg),
                                        .text("채점해 JSON으로만 답하세요.")]
        let chat = try await client.chat(model: model,
                                         messages: [.system(tutorSystemPrompt), .user(parts)],
                                         maxTokens: tutorMaxTokens)
        UsageRecorder.record(chat, purpose: .variantGrading, in: context)
        let replies = try LenientJSON.decode(PageTutorReply.self, from: chat.text).results
        guard let reply = replies.first, let verdict = reply.verdict,
              verdict != .pending, verdict != .unattempted else { throw GradeError.noVerdict }
        attempt.verdict = verdict
        if let answer = reply.studentAnswer { attempt.studentAnswer = answer }
        attempt.errorLine = verdict == .correct ? nil : reply.errorLine
        var notes: [String] = []
        if let diagnosis = reply.diagnosis { notes.append(diagnosis) }
        if let shortcut = reply.shortcutSolution, !shortcut.isEmpty { notes.append("숏컷: \(shortcut)") }
        if let time = reply.timeFeedback, !time.isEmpty { notes.append("시간: \(time)") }
        if reply.answerKeySuspect { notes.append("⚠︎ 채점 모델이 변형 정답을 의심했습니다. 직접 확인 후 판정을 바꿔 주세요.") }
        attempt.diagnosis = notes.isEmpty ? nil : notes.joined(separator: "\n")
        attempt.graderModel = chat.model
        finish(attempt, context: context)
    }

    /// The student's O/X decision wins over the model's (nil clears it).
    static func setOverride(_ verdict: PageVerdict?, on attempt: VariantAttempt, context: ModelContext) {
        attempt.userOverrideRaw = verdict?.rawValue
        attempt.recomputePassed()
        try? context.save()
    }

    private static func finish(_ attempt: VariantAttempt, context: ModelContext) {
        attempt.status = .graded
        attempt.gradedAt = Date()
        attempt.recomputePassed()
        try? context.save()
    }

    // MARK: - ① Blind read

    private struct ExtractResult {
        let answer: String?
        let isHigh: Bool
    }

    private static func extract(jpeg: Data, problem: String, model: String, client: OpenAIClient,
                                context: ModelContext) async throws -> ExtractResult {
        let parts: [ChatContentPart] = [.text("[문제]\n\(problem)"), .text("[학생 풀이]"), .jpeg(jpeg),
                                        .text("최종 답만 JSON으로 답하세요.")]
        let chat = try await client.chat(model: model,
                                         messages: [.system(extractSystemPrompt), .user(parts)],
                                         maxTokens: extractMaxTokens)
        UsageRecorder.record(chat, purpose: .variantExtract, in: context)
        guard !chat.wasTruncated else { throw GradeError.noVerdict }
        let reply = try LenientJSON.decode(RawVariantExtract.self, from: chat.text)
        return ExtractResult(answer: reply.answer, isHigh: reply.confidence?.lowercased() == "high")
    }

    // MARK: - Image

    /// The ink (recolored blue like page grading) on white, cropped to the written area.
    static func inkJPEG(_ drawing: PKDrawing) -> Data? {
        let ink = PageCompositeRenderer.prepareInk(drawing, filter: .fromSettings())
        let bounds = ink.bounds
        guard !bounds.isNull, !bounds.isInfinite, bounds.width >= 1, bounds.height >= 1 else { return nil }
        let region = bounds.insetBy(dx: -24, dy: -24)
        let scale = min(3, imageLongSide / max(region.width, region.height))
        let size = CGSize(width: max(1, (region.width * scale).rounded()), height: max(1, (region.height * scale).rounded()))
        var inkImage: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            inkImage = ink.image(from: region, scale: scale)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            inkImage?.draw(in: CGRect(origin: .zero, size: size))
        }
        return image.jpegData(compressionQuality: jpegQuality)
    }
}

private struct RawVariantExtract: Decodable {
    var answer: String?
    var confidence: String?

    private enum CodingKeys: String, CodingKey {
        case answer = "student_answer"
        case confidence
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        answer = LenientField.string(container, .answer)
        confidence = LenientField.string(container, .confidence)
    }
}
