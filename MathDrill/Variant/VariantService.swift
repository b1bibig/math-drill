import Foundation
import PencilKit
import SwiftData
import UIKit

/// The honeypot problem a variant is made from.
struct VariantSource: Equatable {
    let bookID: UUID
    let pageIndex: Int
    let numberLabel: String
    /// Printed problem region from the latest page grading; nil = send the whole page.
    var bbox: NormalizedRect?
    var officialAnswer: String?

    var problemKey: String {
        PageWork.problemKey(bookID: bookID, pageIndex: pageIndex, number: numberLabel)
    }

    /// Fills `bbox` / `officialAnswer` from the newest page grading result for this number, if any.
    @MainActor
    static func resolve(book: StudyBook, pageIndex: Int, numberLabel: String, context: ModelContext) -> VariantSource {
        var source = VariantSource(bookID: book.id, pageIndex: pageIndex, numberLabel: numberLabel)
        let key = source.problemKey
        var descriptor = FetchDescriptor<PageProblemResult>(
            predicate: #Predicate<PageProblemResult> { result in result.problemKey == key },
            sortBy: [SortDescriptor(\PageProblemResult.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 10
        let results = (try? context.fetch(descriptor)) ?? []
        source.bbox = results.lazy.compactMap { $0.bbox ?? $0.focusBox }.first
        source.officialAnswer = results.lazy.compactMap { $0.officialAnswer?.nilIfEmptyVariant }.first
        return source
    }
}

/// Makes AI twin problems of a honeypot problem (v1.1 요구 3): same concept and structure, numbers / conditions changed
/// so a memorized answer no longer works. Tutor model (Sonnet) by default, deep model (Opus) for [정밀 생성].
/// Every variant's answer is then checked by an independent blind solve (setting, on by default); a mismatch is
/// regenerated once, and a second mismatch is kept but marked "정답 미검증 · 참고용".
@MainActor
enum VariantService {
    static let maxCount = 3
    static let generateMaxTokens = 8000
    static let preciseMaxTokens = 16_000
    static let verifyMaxTokens = 6000
    static let cropLongSide: CGFloat = 1400
    static let pageLongSide: CGFloat = 1600

    enum VariantError: LocalizedError {
        case pageRender
        case deepModelMissing
        case infeasible(String)
        case truncated

        var errorDescription: String? {
            switch self {
            case .pageRender: return "문제 이미지를 만들지 못했습니다."
            case .deepModelMissing: return "설정에서 정밀 모델 이름을 입력하세요."
            case .infeasible(let reason):
                return "이 문항은 변형을 만들 수 없습니다" + (reason.isEmpty ? "." : ": \(reason)")
            case .truncated: return "응답이 잘렸습니다. 다시 시도해 주세요."
            }
        }
    }

    // MARK: - Prompts

    static let generateSystemPrompt = """
    You write exam-practice VARIANTS of one Korean high-school math problem for a student who may have memorized the
    original's answer. You get the problem as an image (the target number is named; other problems on the image are
    context only). Return ONLY one JSON object, no code fences:
    {"variants":[{"feasible":true,"problem":"","answer":"","solution":"","change_note":"","kind":"choice|short|essay"}]}
    - Keep the tested concept, the solution structure and the difficulty. Change numbers, coefficients, conditions or
      what is asked so that the original answer and memorized steps no longer work, but the same method does.
    - Choose numbers so the answer is clean (integer or simple fraction / radical), as in a real school exam.
    - problem: the full problem statement in Korean with math in $...$, self-contained. For multiple choice include
      all five options on their own line as ① ... ⑤.
    - answer: the final answer only (for multiple choice the option mark, e.g. ③). Solve it carefully yourself and
      double-check: the answer must be correct.
    - solution: a short exam-style solution, 3-8 lines, Korean, math in $...$.
    - change_note: what you changed relative to the original, one short Korean sentence.
    - If the problem cannot be stated without a figure, graph or table that text cannot carry, return
      {"variants":[{"feasible":false,"change_note":"<why, in Korean>"}]} instead of inventing one.
    - Inside JSON strings escape every backslash as \\\\ (e.g. \\\\frac).
    """

    static let verifySystemPrompt = """
    Solve this Korean high-school math problem independently and carefully. Return ONLY one JSON object, no code fences:
    {"answer":"","work":""}
    - answer: the final answer only (for multiple choice the option mark, e.g. ③).
    - work: at most 6 short lines. Korean. Inside JSON strings escape every backslash as \\\\.
    """

    // MARK: - Generate

    /// Generates `count` variants (1...3) of `source`, verifies their answers when the setting is on, and inserts them.
    /// Returns the new attempts (status `.ready`), in order.
    static func generate(source: VariantSource,
                         book: StudyBook,
                         count: Int = 1,
                         precise: Bool,
                         context: ModelContext,
                         progress: @escaping (String) -> Void = { _ in }) async throws -> [VariantAttempt] {
        let model: String
        if precise {
            guard let deep = APIConfiguration.deepModelIfSet() else { throw VariantError.deepModelMissing }
            model = deep
        } else {
            model = try APIConfiguration.requireTutorModel()
        }
        let client = try OpenAIClient.fromSettings(timeout: precise ? OpenAIClient.deepTimeout : OpenAIClient.timeout)
        let images = try await sourceImages(source: source, book: book)
        let wanted = min(max(1, count), maxCount)

        progress("변형 문제 생성 중…")
        var drafts = try await requestVariants(source: source, images: images, count: wanted, model: model,
                                               precise: precise, client: client, context: context, avoid: nil)
        guard !drafts.isEmpty else { throw VariantError.infeasible("") }

        let verifyOn = AppPreferences.variantVerifyAnswers
        var verified: [(RawVariant, VariantVerifyStatus, String?)] = []
        if verifyOn, let tutor = try? APIConfiguration.requireTutorModel() {
            let verifyClient = try OpenAIClient.fromSettings()
            for (index, draft) in drafts.enumerated() {
                progress("정답 검산 중… (\(index + 1)/\(drafts.count))")
                var current = draft
                var outcome = await verify(current, model: tutor, client: verifyClient, context: context)
                if outcome.status == .mismatch {
                    // One regeneration, telling the generator what the independent solve found.
                    progress("검산 불일치 · 다시 생성 중…")
                    let note = "이전 변형의 정답 \(current.answer)이(가) 독립 풀이(\(outcome.answer ?? "?"))와 달랐습니다. "
                        + "정답을 다시 확인하세요."
                    if let retry = try? await requestVariants(source: source, images: images, count: 1, model: model,
                                                               precise: precise, client: client, context: context,
                                                               avoid: note).first {
                        current = retry
                        outcome = await verify(current, model: tutor, client: verifyClient, context: context)
                    }
                }
                verified.append((current, outcome.status, outcome.answer))
            }
        } else {
            verified = drafts.map { ($0, VariantVerifyStatus.skipped, nil) }
        }
        drafts = []

        let batchID = UUID()
        let target = targetSeconds(book: book, kind: nil)
        var attempts: [VariantAttempt] = []
        for (draft, status, verifyAnswer) in verified {
            let attempt = VariantAttempt(bookID: source.bookID,
                                         pageIndex: source.pageIndex,
                                         sourceNumberLabel: source.numberLabel,
                                         problemLaTeX: draft.problem,
                                         officialAnswer: draft.answer,
                                         targetSeconds: draft.kind == .essay ? targetSeconds(book: book, kind: .essay) : target)
            context.insert(attempt)
            attempt.batchID = batchID
            attempt.solutionLaTeX = draft.solution
            attempt.changeNote = draft.changeNote
            attempt.verifyStatus = status
            attempt.verifyAnswer = verifyAnswer
            attempt.generatorModel = model
            attempts.append(attempt)
        }
        try? context.save()
        return attempts
    }

    /// Generated variants left unsolved for `staleDays` are marked abandoned (kept for statistics only).
    static let staleDays = 7

    static func abandonStale(in context: ModelContext, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(staleDays) * 86_400)
        let ready = VariantStatus.ready.rawValue
        let descriptor = FetchDescriptor<VariantAttempt>(
            predicate: #Predicate<VariantAttempt> { item in item.statusRaw == ready && item.createdAt < cutoff }
        )
        let stale = (try? context.fetch(descriptor)) ?? []
        guard !stale.isEmpty else { return }
        for attempt in stale {
            attempt.status = .abandoned
        }
        try? context.save()
    }

    /// The book's own target (honeypot cut time) or the global overtime limit.
    static func targetSeconds(book: StudyBook, kind: ProblemKind?) -> Double {
        AppPreferences.overtimeLimitSeconds(isMultiStep: kind == .essay, bookTarget: book.targetSecondsPerProblem)
    }

    /// Close-up of the problem when its box is known (plus a small page view for context), else the whole page.
    private static func sourceImages(source: VariantSource, book: StudyBook) async throws -> [ChatContentPart] {
        guard let page = await PageCompositeRenderer.pageRender(book: book, pageIndex: source.pageIndex) else {
            throw VariantError.pageRender
        }
        let composite = PageCompositeRenderer.make(page: page, drawing: PKDrawing(), filter: .fromSettings())
        var parts: [ChatContentPart] = []
        if let box = source.bbox, let crop = composite.cropJPEG(box, longSide: cropLongSide) {
            parts.append(.text("[\(source.numberLabel)번 문제 확대]"))
            parts.append(.jpeg(crop))
            if let pageJPEG = composite.pageJPEG(longSide: 1000, highlight: box) {
                parts.append(.text("[페이지 전체 (초록 상자 = 대상 문제, 참고용)]"))
                parts.append(.jpeg(pageJPEG))
            }
        } else if let pageJPEG = composite.pageJPEG(longSide: pageLongSide) {
            parts.append(.text("[페이지 이미지]"))
            parts.append(.jpeg(pageJPEG))
        } else {
            throw VariantError.pageRender
        }
        return parts
    }

    private static func requestVariants(source: VariantSource,
                                        images: [ChatContentPart],
                                        count: Int,
                                        model: String,
                                        precise: Bool,
                                        client: OpenAIClient,
                                        context: ModelContext,
                                        avoid: String?) async throws -> [RawVariant] {
        var parts = images
        var lines = ["[대상 번호] \(source.numberLabel)번", "[만들 변형 수] \(count)"]
        if let official = source.officialAnswer {
            lines.append("[원문 정답(정답표)] \(official) — 변형의 정답은 이와 달라야 합니다.")
        }
        if let avoid {
            lines.append("[주의] \(avoid)")
        }
        lines.append("JSON으로만 답하세요.")
        parts.append(.text(lines.joined(separator: "\n")))

        let chat = try await client.chat(model: model,
                                         messages: [.system(generateSystemPrompt), .user(parts)],
                                         maxTokens: precise ? preciseMaxTokens : generateMaxTokens)
        UsageRecorder.record(chat, purpose: .variantGenerate, in: context)
        guard !chat.wasTruncated else { throw VariantError.truncated }
        let reply = try LenientJSON.decode(RawVariantReply.self, from: chat.text)
        let feasible = reply.variants.filter { $0.feasible && !$0.problem.isEmpty && !$0.answer.isEmpty }
        if feasible.isEmpty {
            let reason = reply.variants.first(where: { !$0.feasible })?.changeNote ?? ""
            throw VariantError.infeasible(reason)
        }
        return Array(feasible.prefix(count))
    }

    private struct VerifyOutcome {
        let status: VariantVerifyStatus
        let answer: String?
    }

    /// Blind solve with the tutor model; `.equal` → verified, `.different` → mismatch, otherwise skipped.
    private static func verify(_ draft: RawVariant, model: String, client: OpenAIClient,
                               context: ModelContext) async -> VerifyOutcome {
        do {
            let chat = try await client.chat(model: model,
                                             messages: [.system(verifySystemPrompt),
                                                        .user([.text("[문제]\n\(draft.problem)\n\nJSON으로만 답하세요.")])],
                                             maxTokens: verifyMaxTokens)
            UsageRecorder.record(chat, purpose: .variantVerify, in: context)
            let reply = try LenientJSON.decode(RawVerifyReply.self, from: chat.text)
            guard let answer = reply.answer else { return VerifyOutcome(status: .skipped, answer: nil) }
            switch AnswerMatcher.compare(draft.answer, answer) {
            case .equal: return VerifyOutcome(status: .verified, answer: answer)
            case .different: return VerifyOutcome(status: .mismatch, answer: answer)
            case .undecidable: return VerifyOutcome(status: .skipped, answer: answer)
            }
        } catch {
            return VerifyOutcome(status: .skipped, answer: nil)
        }
    }
}

// MARK: - Raw replies

struct RawVariantReply: Decodable {
    var variants: [RawVariant]

    private enum CodingKeys: String, CodingKey { case variants }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let list = try? container.decode([RawVariant].self, forKey: .variants) {
            variants = list
        } else if let list = try? decoder.singleValueContainer().decode([RawVariant].self) {
            variants = list
        } else {
            variants = [try RawVariant(from: decoder)]
        }
    }
}

struct RawVariant: Decodable {
    var feasible: Bool
    var problem: String
    var answer: String
    var solution: String?
    var changeNote: String?
    var kind: ProblemKind?

    private enum CodingKeys: String, CodingKey {
        case feasible, problem, answer, solution, kind
        case changeNote = "change_note"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        feasible = LenientField.bool(container, .feasible, default: true)
        problem = LenientField.string(container, .problem) ?? ""
        answer = LenientField.string(container, .answer) ?? ""
        solution = LenientField.string(container, .solution)
        changeNote = LenientField.string(container, .changeNote)
        kind = PageReplyParsing.kind(LenientField.string(container, .kind))
    }
}

struct RawVerifyReply: Decodable {
    var answer: String?

    private enum CodingKeys: String, CodingKey { case answer }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        answer = LenientField.string(container, .answer)
    }
}

extension String {
    /// Trimmed, or nil when blank (variant-module helper; named apart from other files' helpers).
    var nilIfEmptyVariant: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
