import Foundation
import PencilKit
import SwiftData
import UIKit

/// What to grade. Captured on the main actor when the student taps, so later ink never leaks in.
struct PageGradingJob {
    enum Scope {
        case page
        /// Review mode: only these printed numbers.
        case review(numbers: [String])
    }

    let book: StudyBook
    let pageWork: PageWork
    let drawing: PKDrawing
    let scope: Scope
    /// Hints opened before this instant are not counted (a review session starts fresh).
    let hintsSince: Date?

    var targetNumbers: Set<String>? {
        guard case .review(let numbers) = scope else { return nil }
        return Set(numbers.map(AnswerKey.normalizeNumber).filter { !$0.isEmpty })
    }

    var isReview: Bool { targetNumbers != nil }
}

enum PageGradingError: LocalizedError {
    case noInk
    case pageRender
    case noProblems
    case deepModelMissing
    case snapshotMissing

    var errorDescription: String? {
        switch self {
        case .noInk: return "이 페이지에 채점할 필기가 없습니다."
        case .pageRender: return "PDF 페이지를 렌더링하지 못했습니다."
        case .noProblems: return "채점할 문항을 찾지 못했습니다."
        case .deepModelMissing: return "설정에서 정밀 모델 이름을 입력하세요."
        case .snapshotMissing: return "채점 당시 필기 스냅샷을 찾지 못했습니다."
        }
    }
}

/// Page grading pipeline (M3):
/// ① OCR model reads every problem's final answer blind → ② local answer-key match (O fast) →
/// ③ tutor model grades only the flagged problems in one batch. No answer key, or ① failed → tutor grades the page.
@MainActor
enum PageGradingService {
    static let extractMaxTokens = 4000
    static let noKeyMaxTokens = 10_000
    static let deepMaxTokens = 12_000
    static let batchSize = 4
    static let parallelThreshold = 5

    static func tutorMaxTokens(count: Int) -> Int {
        min(8000, 1500 + 900 * max(1, count))
    }

    // MARK: - Prompts

    static let extractSystemPrompt = """
    You read a photo of ONE workbook page. Printed text is black/gray. The student's handwriting is drawn in BLUE
    (sometimes RED). You do not solve or grade anything.
    Return ONLY one JSON object, no code fences:
    {"printed_page":"","problems":[{"number":"","kind":"choice|short|essay","attempted":true,"student_answer":"",
    "answer_mark":"boxed|circled|choice_circled|last_line|labeled|none","confidence":"high|low",
    "bbox":[0,0,0,0],"ink_bbox":[0,0,0,0],"note":""}]}
    - List EVERY printed problem on the page in reading order (left column top to bottom, then right column),
      including ones with no handwriting (attempted=false, student_answer="").
    - number: exactly as printed ("12", "12(1)", "유제 3"). Sub-questions answered separately are separate entries.
    - bbox = the printed problem region; ink_bbox = the handwriting you attribute to it.
      Integers 0-1000, [x0,y0,x1,y1], origin top-left of the page.
    - Attribution: handwriting belongs to the problem whose printed region it sits in, or directly below/beside it in
      the same column. If work spills into a neighbouring problem's area, follow the continuity of the work (same lines,
      arrows). A written label such as "12)" or "→12" overrides position. If you cannot tell which problem some work
      belongs to, set confidence "low" for every problem involved and say so in note.
    - attempted=true only when there is handwriting for that problem beyond underlines/highlights of the problem text.
      Work with no final answer: attempted=true, student_answer="", answer_mark="none".
    - student_answer: the final answer only, math only (3, -1/2, 2√3, ㄱ,ㄷ). Prefer boxed/circled/underlined values.
      For multiple choice, a circled or checked printed option counts: give its number 1-5. Otherwise take the result on
      the last line of that problem's work. Crossed-out values are never answers.
    - confidence "high" only when exactly one final answer is clearly legible and clearly belongs to this problem.
    - printed_page: the page number printed on the page, "" if none. note: Korean, under 40 characters.
    """

    static let tutorSystemPrompt = """
    You are a Korean high-school math teacher grading SPECIFIC problems on one workbook page. Printed text is black;
    the student's handwriting is BLUE (RED = the student's own marks). For each requested problem you get its number,
    the official answer when available, what a first reader thought the final answer was (it may be misread), timing,
    and a close-up crop. Grade only the requested numbers; ignore other work on the page.
    Return ONLY one JSON object: {"results":[{"number":"","verdict":"correct|partial|wrong|unfinished",
    "student_answer":"","error_line":"","diagnosis":"","shortcut_solution":"","concept_tags":[],"time_feedback":"",
    "answer_key_suspect":false,"attribution_issue":false}]}
    - One entry per requested number, in the given order.
    - verdict: correct = right final answer with sound reasoning; partial = right direction but a gap or slip, or right
      answer with broken reasoning; wrong = wrong answer or approach; unfinished = stopped before a final answer.
    - With an official answer, correct/partial are possible only when the student's final answer is equivalent to it.
      If the work is mathematically sound but disagrees with the official answer, or the official answer contradicts the
      problem, set answer_key_suspect true.
    - error_line: copy the FIRST incorrect line of the student's work as written ("" if correct).
    - diagnosis 1-3 sentences; shortcut_solution: fastest exam-day solution, 3-8 short lines; concept_tags 1-4 Korean.
    - attribution_issue: true if the work shown for this number seems to belong to another problem or mixes two.
    Write in Korean. Math in $...$. Inside JSON strings escape every backslash as \\\\ (e.g. \\\\frac).
    """

    static let noKeySystemAddendum = """

    NO official answers are given this time. Find ONLY the problems the student actually worked on (blue handwriting
    present) and grade each one. Add to every entry: "bbox" (the printed problem region), "ink_bbox" (the handwriting you
    attribute to it), both integers 0-1000 [x0,y0,x1,y1] with the origin at the top-left of the page, and
    "reference_answer" (the answer you get when you solve it yourself). Skip problems without handwriting.
    """

    // MARK: - Run

    static func run(_ job: PageGradingJob, context: ModelContext, center: PageGradingCenter) async throws {
        let book = job.book
        let work = job.pageWork
        guard !job.drawing.strokes.isEmpty else { throw PageGradingError.noInk }

        let cutoff = job.drawing.strokes.map { StrokeTimeline.interval(of: $0).end }.max() ?? Date()
        let snapshotPath = FileStore.newRelativePath(in: .snapshots, fileExtension: "drawing")
        try? FileStore.write(job.drawing.dataRepresentation(), to: snapshotPath)

        let previous = job.isReview ? nil : work.latestPageGrading
        let answerKey = book.answerKey
        let hasKey = !(answerKey?.entries.isEmpty ?? true)
        let pipeline: PageGradingPipeline = job.isReview ? .review : (hasKey ? .keyed : .tutorOnly)

        let grading = PageGrading(pipeline: pipeline)
        context.insert(grading)
        grading.pageWork = work
        grading.snapshotDrawingRelativePath = snapshotPath
        grading.strokeCutoff = cutoff
        if !job.isReview {
            work.latestGradingID = grading.id
        }
        try? context.save()
        center.didSave()

        guard let pageRender = await PageCompositeRenderer.pageRender(book: book, pageIndex: work.pageIndex) else {
            finish(grading, status: .failed, message: PageGradingError.pageRender.localizedDescription, context: context)
            throw PageGradingError.pageRender
        }
        let composite = PageCompositeRenderer.make(page: pageRender,
                                                   drawing: job.drawing,
                                                   filter: .fromSettings(cutoff: cutoff))
        let hints = hintLevels(of: work, since: job.hintsSince)

        var extraction: PageExtractReply?
        let ocrModel = AppPreferences.ocrModel
        if (hasKey || job.isReview) && !ocrModel.isEmpty {
            center.setStage(.extracting, pageKey: work.pageKey)
            extraction = try? await extract(composite: composite,
                                            book: book,
                                            pageIndex: work.pageIndex,
                                            targets: job.targetNumbers,
                                            model: ocrModel,
                                            grading: grading,
                                            context: context,
                                            center: center)
        }

        if let extraction, !extraction.problems.isEmpty {
            grading.printedPage = extraction.printedPage
            grading.extractModel = ocrModel
            try await gradeKeyed(extraction: extraction,
                                 job: job,
                                 grading: grading,
                                 previous: previous,
                                 composite: composite,
                                 hints: hints,
                                 cutoff: cutoff,
                                 context: context,
                                 center: center)
        } else {
            if pipeline == .keyed {
                grading.pipeline = .tutorOnly
            }
            try await gradeWholePage(job: job,
                                     grading: grading,
                                     composite: composite,
                                     hints: hints,
                                     cutoff: cutoff,
                                     context: context,
                                     center: center)
        }
    }

    // MARK: - ① Blind extraction

    private static func extract(composite: PageComposite,
                                book: StudyBook,
                                pageIndex: Int,
                                targets: Set<String>?,
                                model: String,
                                grading: PageGrading,
                                context: ModelContext,
                                center: PageGradingCenter) async throws -> PageExtractReply {
        guard let jpeg = composite.pageJPEG() else { throw PageGradingError.pageRender }
        let client = try OpenAIClient.fromSettings()
        var parts: [ChatContentPart] = [.text("[페이지 이미지]"), .jpeg(jpeg)]
        if let key = book.answerKey, let offset = key.pageOffset {
            let numbers = numbersInKey(key, printedPage: pageIndex + 1 - offset)
            if !numbers.isEmpty {
                parts.append(.text("[이 쪽 정답표 번호] \(numbers.joined(separator: ", ")) (정답은 제공하지 않음)"))
            }
        }
        if let targets, !targets.isEmpty {
            parts.append(.text("[대상 번호] \(targets.sorted().joined(separator: ", "))만 보세요. 다른 문항은 목록에서 빼도 됩니다."))
        }
        parts.append(.text("JSON으로만 답하세요."))

        let result = try await client.chat(model: model,
                                           messages: [.system(extractSystemPrompt), .user(parts)],
                                           maxTokens: extractMaxTokens)
        UsageRecorder.record(result, purpose: .pageExtract, in: context)
        center.countCall(.pageExtract, gradingID: grading.id)
        // A cut-off list would silently drop problems; let the tutor grade the page instead.
        guard !result.wasTruncated else { throw OpenAIClientError.emptyContent }
        var reply = try LenientJSON.decode(PageExtractReply.self, from: result.text)
        reply.problems = reply.problems.filter { !AnswerKey.normalizeNumber($0.number).isEmpty }
        if let targets {
            reply.problems = reply.problems.filter { targets.contains(AnswerKey.normalizeNumber($0.number)) }
        }
        return reply
    }

    /// Printed numbers the key lists for one printed page (helps ① read numbers; answers are never sent).
    private static func numbersInKey(_ key: AnswerKey, printedPage: Int) -> [String] {
        var seen = Set<String>()
        return key.entries.compactMap { entry -> String? in
            guard entry.pageNumber == printedPage else { return nil }
            let number = entry.number.trimmingCharacters(in: .whitespaces)
            guard !number.isEmpty, seen.insert(number).inserted else { return nil }
            return number
        }
    }

    // MARK: - ② Local judgement + ③ tutor for flagged problems

    private struct Flagged {
        let result: PageProblemResult
        /// What the local step concluded, for the tutor's context.
        let firstPass: String
    }

    private static func gradeKeyed(extraction: PageExtractReply,
                                   job: PageGradingJob,
                                   grading: PageGrading,
                                   previous: PageGrading?,
                                   composite: PageComposite,
                                   hints: [String: Int],
                                   cutoff: Date,
                                   context: ModelContext,
                                   center: PageGradingCenter) async throws {
        let work = job.pageWork
        let key = job.book.answerKey
        let groups = key.map(AnswerKeyBinder.groups(for:)) ?? [:]
        let previousResults = Dictionary((previous?.results ?? []).map { ($0.normalizedNumber, $0) },
                                         uniquingKeysWith: { first, _ in first })

        var results: [PageProblemResult] = []
        var seenNumbers = Set<String>()
        for problem in extraction.problems {
            let normalized = AnswerKey.normalizeNumber(problem.number)
            guard seenNumbers.insert(normalized).inserted else { continue }
            let result = PageProblemResult(bookID: job.book.id, pageIndex: work.pageIndex, numberLabel: problem.number)
            context.insert(result)
            result.grading = grading
            result.kind = problem.kind
            result.attempted = problem.attempted
            result.studentAnswer = problem.studentAnswer
            result.confidenceRaw = problem.isHighConfidence ? "high" : "low"
            result.bbox = problem.bbox
            result.inkBBox = problem.inkBBox
            result.hintsUsed = hints[normalized] ?? 0
            if !problem.attempted {
                result.verdict = .unattempted
            }
            results.append(result)
        }

        attributeTiming(results: results, drawing: job.drawing, pageSize: composite.pageSize,
                        cutoff: cutoff, pauses: work.pauses, bookTarget: job.book.targetSecondsPerProblem)

        var flagged: [Flagged] = []
        for result in results where result.attempted {
            if let old = previousResults[result.normalizedNumber],
               canReuse(old, for: result, drawing: job.drawing, previousCutoff: previous?.strokeCutoff,
                        pageSize: composite.pageSize) {
                copyVerdict(from: old, to: result)
                continue
            }

            var official: String?
            if case .bound(let entry)? = key.map({ AnswerKeyBinder.resolve(number: result.numberLabel,
                                                                          pageIndex: work.pageIndex,
                                                                          groups: groups,
                                                                          pageOffset: $0.pageOffset) }),
               !AnswerKey.isReferenceOnly(entry.answer) {
                official = entry.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            result.officialAnswer = official

            let answer = result.studentAnswer ?? ""
            let isHigh = result.confidenceRaw == "high"
            if let official, isHigh, !answer.isEmpty {
                switch AnswerMatcher.compare(official, answer) {
                case .equal:
                    result.verdict = .correct
                    result.tier = .fast
                    result.diagnosis = "인식한 답: \(answer) · 공식 정답: \(official)"
                case .different:
                    result.verdict = .pending
                    flagged.append(Flagged(result: result, firstPass: "\(answer) (high, 오답 가능)"))
                case .undecidable:
                    result.verdict = .pending
                    flagged.append(Flagged(result: result, firstPass: "\(answer) (high, 비교 불가)"))
                }
            } else {
                result.verdict = .pending
                let read = answer.isEmpty ? "\"\" (최종 답 없음)" : "\(answer) (\(isHigh ? "high" : "low"))"
                flagged.append(Flagged(result: result, firstPass: read))
            }
        }

        if results.isEmpty {
            finish(grading, status: .failed, message: PageGradingError.noProblems.localizedDescription, context: context)
            throw PageGradingError.noProblems
        }

        // Progressive display: O's show now, the rest say "분석 중…".
        try? context.save()
        center.didSave()

        var failure: String?
        if !flagged.isEmpty {
            do {
                try await gradeFlagged(flagged, composite: composite, grading: grading, context: context, center: center,
                                       pageKey: work.pageKey)
            } catch {
                failure = error.localizedDescription
            }
        }

        let stillPending = results.contains { $0.isPending }
        if stillPending {
            finish(grading, status: .partial, message: failure ?? "일부 문항을 분석하지 못했습니다. 다시 시도해 주세요.", context: context)
        } else {
            finish(grading, status: .done, message: nil, context: context)
        }
        scheduleReviews(results, context: context)
        try? context.save()
        center.didSave()
    }

    private static func gradeFlagged(_ flagged: [Flagged],
                                     composite: PageComposite,
                                     grading: PageGrading,
                                     context: ModelContext,
                                     center: PageGradingCenter,
                                     pageKey: String) async throws {
        let model = try APIConfiguration.requireTutorModel()
        let client = try OpenAIClient.fromSettings()
        guard let pageJPEG = composite.pageJPEG() else { throw PageGradingError.pageRender }
        grading.tutorModel = model
        center.setStage(.tutoring(flagged.count), pageKey: pageKey)

        let bookTarget = grading.pageWork?.book?.targetSecondsPerProblem
        let chunks: [[Flagged]] = flagged.count >= parallelThreshold
            ? stride(from: 0, to: flagged.count, by: batchSize).map { Array(flagged[$0..<min($0 + batchSize, flagged.count)]) }
            : [flagged]

        var pending = chunks
        var lastError: Error?
        // One extra round asks again only for numbers a cut-off (finish_reason "length") reply left out.
        for round in 0..<2 where !pending.isEmpty {
            let requests = pending.map { chunk in
                tutorMessages(for: chunk, pageJPEG: pageJPEG, composite: composite, bookTarget: bookTarget)
            }
            let replies = await sendInParallel(requests, client: client, model: model)
            var retry: [[Flagged]] = []
            for (index, outcome) in replies {
                let chunk = pending[index]
                switch outcome {
                case .failure(let error):
                    lastError = error
                case .success(let chat):
                    UsageRecorder.record(chat, purpose: .pageGrading, in: context)
                    center.countCall(.pageGrading, gradingID: grading.id)
                    let parsed = (try? LenientJSON.decode(PageTutorReply.self, from: chat.text))?.results ?? []
                    let missing = apply(parsed, to: chunk)
                    if !missing.isEmpty {
                        if chat.wasTruncated && round == 0 {
                            retry.append(missing)
                        } else {
                            lastError = LenientJSON.DecodeError.noJSONFound
                        }
                    }
                }
            }
            try? context.save()
            center.didSave()
            pending = retry
        }
        if let lastError, flagged.contains(where: { $0.result.isPending }) {
            throw lastError
        }
    }

    private static func tutorMessages(for chunk: [Flagged],
                                      pageJPEG: Data,
                                      composite: PageComposite,
                                      bookTarget: Double?) -> (messages: [ChatMessage], maxTokens: Int) {
        var parts: [ChatContentPart] = [.text("[페이지 이미지]"), .jpeg(pageJPEG)]
        var table: [String] = ["[대상 문항]"]
        for item in chunk {
            let result = item.result
            let official = result.officialAnswer ?? "없음"
            table.append("- \(result.numberLabel) | 공식 정답: \(official) | 1차 판독: \(item.firstPass) | \(timingLine(result, bookTarget: bookTarget))")
        }
        parts.append(.text(table.joined(separator: "\n")))
        for item in chunk {
            guard let box = item.result.focusBox, let crop = composite.cropJPEG(box) else { continue }
            parts.append(.text("[\(item.result.numberLabel)번 확대]"))
            parts.append(.jpeg(crop))
        }
        let numbers = chunk.map { $0.result.numberLabel }.joined(separator: ", ")
        parts.append(.text("\(numbers)번만 채점해 JSON으로만 답하세요."))
        return ([.system(tutorSystemPrompt), .user(parts)], tutorMaxTokens(count: chunk.count))
    }

    /// Sends every request at once; results keep their request index.
    private static func sendInParallel(_ requests: [(messages: [ChatMessage], maxTokens: Int)],
                                       client: OpenAIClient,
                                       model: String) async -> [(Int, Result<ChatResult, Error>)] {
        await withTaskGroup(of: (Int, Result<ChatResult, Error>).self) { group in
            for (index, request) in requests.enumerated() {
                let messages = request.messages
                let maxTokens = request.maxTokens
                group.addTask {
                    do {
                        // No `temperature`: current Claude models reject non-default sampling values.
                        let chat = try await client.chat(model: model, messages: messages, maxTokens: maxTokens)
                        return (index, .success(chat))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var collected: [(Int, Result<ChatResult, Error>)] = []
            for await item in group {
                collected.append(item)
            }
            return collected.sorted { $0.0 < $1.0 }
        }
    }

    /// Writes tutor verdicts into the chunk's results. Returns the problems the reply did not cover.
    private static func apply(_ replies: [PageTutorResult], to chunk: [Flagged]) -> [Flagged] {
        var byNumber: [String: PageTutorResult] = [:]
        for reply in replies {
            let key = AnswerKey.normalizeNumber(reply.number)
            if !key.isEmpty && byNumber[key] == nil {
                byNumber[key] = reply
            }
        }
        var missing: [Flagged] = []
        for (index, item) in chunk.enumerated() {
            let result = item.result
            var reply = byNumber[result.normalizedNumber]
            if reply == nil, replies.count == chunk.count, AnswerKey.normalizeNumber(replies[index].number).isEmpty {
                reply = replies[index]
            }
            guard let reply, let verdict = reply.verdict, verdict != .pending else {
                missing.append(item)
                continue
            }
            let tier: PageGradingTier = result.officialAnswer == nil ? .tutorNoKey : .tutor
            write(reply, verdict: verdict, to: result, tier: tier)
        }
        return missing
    }

    private static func write(_ reply: PageTutorResult, verdict: PageVerdict, to result: PageProblemResult, tier: PageGradingTier) {
        result.verdict = verdict
        result.tier = tier
        if let answer = reply.studentAnswer {
            result.studentAnswer = answer
        }
        result.errorLine = verdict == .correct ? nil : reply.errorLine
        var diagnosis = reply.diagnosis
        if let reference = reply.referenceAnswer, result.officialAnswer == nil {
            let line = "모델이 구한 답(참고): \(reference)"
            diagnosis = diagnosis.map { "\(line)\n\($0)" } ?? line
        }
        result.diagnosis = diagnosis
        result.shortcutSolution = reply.shortcutSolution
        result.conceptTags = reply.conceptTags
        result.timeFeedback = reply.timeFeedback
        result.answerKeySuspect = result.officialAnswer != nil && reply.answerKeySuspect
        result.attributionIssue = reply.attributionIssue
    }

    // MARK: - No answer key / ① failed: tutor grades the whole page

    private static func gradeWholePage(job: PageGradingJob,
                                       grading: PageGrading,
                                       composite: PageComposite,
                                       hints: [String: Int],
                                       cutoff: Date,
                                       context: ModelContext,
                                       center: PageGradingCenter) async throws {
        let work = job.pageWork
        do {
            let model = try APIConfiguration.requireTutorModel()
            let client = try OpenAIClient.fromSettings()
            guard let jpeg = composite.pageJPEG() else { throw PageGradingError.pageRender }
            grading.tutorModel = model
            center.setStage(.wholePage, pageKey: work.pageKey)

            var parts: [ChatContentPart] = [.text("[페이지 이미지]"), .jpeg(jpeg)]
            parts.append(.text("[이 페이지 필기 시간] \(ElapsedTimeBadge.format(work.writingSeconds)) · 멈춤 \(work.stallCount)회"))
            if let targets = job.targetNumbers, !targets.isEmpty {
                parts.append(.text("[대상 번호] \(targets.sorted().joined(separator: ", "))번만 채점하세요."))
            }
            parts.append(.text("학생이 실제로 푼 문항만 찾아서 채점하고 JSON으로만 답하세요."))

            let chat = try await client.chat(model: model,
                                             messages: [.system(tutorSystemPrompt + noKeySystemAddendum), .user(parts)],
                                             maxTokens: noKeyMaxTokens)
            UsageRecorder.record(chat, purpose: .pageGrading, in: context)
            center.countCall(.pageGrading, gradingID: grading.id)
            var replies = try LenientJSON.decode(PageTutorReply.self, from: chat.text).results
            if let targets = job.targetNumbers {
                replies = replies.filter { targets.contains(AnswerKey.normalizeNumber($0.number)) }
            }

            var results: [PageProblemResult] = []
            var seen = Set<String>()
            for reply in replies {
                let normalized = AnswerKey.normalizeNumber(reply.number)
                guard !normalized.isEmpty, seen.insert(normalized).inserted,
                      let verdict = reply.verdict, verdict != .unattempted, verdict != .pending else { continue }
                let result = PageProblemResult(bookID: job.book.id, pageIndex: work.pageIndex, numberLabel: reply.number)
                context.insert(result)
                result.grading = grading
                result.kind = reply.kind
                result.bbox = reply.bbox
                result.inkBBox = reply.inkBBox
                result.confidenceRaw = "low"
                result.hintsUsed = hints[normalized] ?? 0
                write(reply, verdict: verdict, to: result, tier: .tutorNoKey)
                results.append(result)
            }
            guard !results.isEmpty else { throw PageGradingError.noProblems }

            attributeTiming(results: results, drawing: job.drawing, pageSize: composite.pageSize,
                            cutoff: cutoff, pauses: work.pauses, bookTarget: job.book.targetSecondsPerProblem)
            finish(grading, status: .done, message: nil, context: context)
            scheduleReviews(results, context: context)
            try? context.save()
            center.didSave()
        } catch {
            finish(grading, status: .failed, message: error.localizedDescription, context: context)
            center.didSave()
            throw error
        }
    }

    // MARK: - Optional deep re-diagnosis (one problem)

    static func deepRegrade(_ result: PageProblemResult, book: StudyBook, context: ModelContext, center: PageGradingCenter) async throws {
        guard let model = APIConfiguration.deepModelIfSet() else { throw PageGradingError.deepModelMissing }
        guard let grading = result.grading,
              let path = grading.snapshotDrawingRelativePath,
              let data = FileStore.read(path),
              let drawing = try? PKDrawing(data: data) else { throw PageGradingError.snapshotMissing }
        guard let pageRender = await PageCompositeRenderer.pageRender(book: book, pageIndex: result.pageIndex) else {
            throw PageGradingError.pageRender
        }
        let composite = PageCompositeRenderer.make(page: pageRender,
                                                   drawing: drawing,
                                                   filter: .fromSettings(cutoff: grading.strokeCutoff))
        guard let pageJPEG = composite.pageJPEG() else { throw PageGradingError.pageRender }

        var parts: [ChatContentPart] = [.text("[페이지 이미지]"), .jpeg(pageJPEG)]
        if let box = result.focusBox, let crop = composite.cropJPEG(box) {
            parts.append(.text("[\(result.numberLabel)번 확대]"))
            parts.append(.jpeg(crop))
        }
        var previous = ["[대상 문항] \(result.numberLabel)",
                        "[공식 정답] \(result.officialAnswer ?? "없음")",
                        "[1차 판독] \(result.studentAnswer ?? "\"\"")",
                        timingLine(result, bookTarget: book.targetSecondsPerProblem)]
        if let verdict = result.verdict {
            previous.append("[이전 판정] \(verdict.rawValue)")
        }
        if let diagnosis = result.diagnosis {
            previous.append("[이전 진단] \(diagnosis)")
        }
        parts.append(.text(previous.joined(separator: "\n")))
        parts.append(.text("\(result.numberLabel)번 하나만 정밀하게 다시 채점해 JSON으로만 답하세요."))

        let client = try OpenAIClient.fromSettings(timeout: OpenAIClient.deepTimeout)
        let system = tutorSystemPrompt + (result.officialAnswer == nil ? noKeySystemAddendum : "")
        let chat = try await client.chat(model: model,
                                         messages: [.system(system), .user(parts)],
                                         maxTokens: deepMaxTokens)
        UsageRecorder.record(chat, purpose: .pageDeepGrading, in: context)
        center.countCall(.pageDeepGrading, gradingID: grading.id)

        let replies = try LenientJSON.decode(PageTutorReply.self, from: chat.text).results
        let reply = replies.first { AnswerKey.normalizeNumber($0.number) == result.normalizedNumber } ?? replies.first
        guard let reply, let verdict = reply.verdict, verdict != .pending, verdict != .unattempted else {
            throw LenientJSON.DecodeError.noJSONFound
        }
        write(reply, verdict: verdict, to: result, tier: .deep)
        result.deepModel = chat.model
        result.deepAt = Date()
        ReviewScheduler.apply(result: result, in: context)
        try? context.save()
    }

    // MARK: - Helpers

    private static func finish(_ grading: PageGrading, status: PageGradingStatus, message: String?, context: ModelContext) {
        grading.status = status
        grading.errorMessage = message
        grading.finishedAt = Date()
        if status != .failed {
            grading.pageWork?.lastGradedAt = Date()
        }
        try? context.save()
    }

    private static func scheduleReviews(_ results: [PageProblemResult], context: ModelContext) {
        for result in results where result.attempted {
            ReviewScheduler.apply(result: result, in: context)
        }
    }

    static func timingLine(_ result: PageProblemResult, bookTarget: Double? = nil) -> String {
        let limit = AppPreferences.overtimeLimitSeconds(isMultiStep: result.kind == .essay, bookTarget: bookTarget)
        return "풀이 \(ElapsedTimeBadge.format(result.solveSeconds)) · 멈춤 \(result.stallCount)회(\(Int(result.stallSeconds))초) · "
            + "기준 \(ElapsedTimeBadge.format(limit)) · 힌트 \(result.hintsUsed)단계"
    }

    /// Highest hint level opened per normalized number on this page.
    static func hintLevels(of work: PageWork, since: Date?) -> [String: Int] {
        var levels: [String: Int] = [:]
        for hint in work.hints ?? [] {
            if let since, hint.createdAt < since { continue }
            levels[hint.normalizedNumber] = max(levels[hint.normalizedNumber] ?? 0, hint.level)
        }
        return levels
    }

    /// The previous verdict stands when no stroke drawn after the previous grading lands in the problem's area.
    private static func canReuse(_ old: PageProblemResult,
                                 for result: PageProblemResult,
                                 drawing: PKDrawing,
                                 previousCutoff: Date?,
                                 pageSize: CGSize) -> Bool {
        guard let previousCutoff, old.attempted, !old.isPending,
              let box = result.focusBox ?? old.focusBox else { return false }
        let area = old.focusBox.map { box.union($0) } ?? box
        for stroke in drawing.strokes where stroke.path.creationDate > previousCutoff {
            let bounds = stroke.renderBounds
            guard !bounds.isNull, !bounds.isInfinite else { continue }
            let center = NormalizedRect.fromCanonical(CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0),
                                                      pageSize: pageSize)
            if area.contains(x: center.x0, y: center.y0) { return false }
        }
        return true
    }

    private static func copyVerdict(from old: PageProblemResult, to result: PageProblemResult) {
        result.verdictRaw = old.verdictRaw
        result.tierRaw = old.tierRaw
        result.studentAnswer = old.studentAnswer ?? result.studentAnswer
        result.officialAnswer = old.officialAnswer
        result.errorLine = old.errorLine
        result.diagnosis = old.diagnosis
        result.shortcutSolution = old.shortcutSolution
        result.conceptTagsJSON = old.conceptTagsJSON
        result.timeFeedback = old.timeFeedback
        result.answerKeySuspect = old.answerKeySuspect
        result.attributionIssue = old.attributionIssue
        result.markedUneasy = old.markedUneasy
        result.userOverrideRaw = old.userOverrideRaw
        result.deepModel = old.deepModel
        result.deepAt = old.deepAt
    }

    /// D6: a stroke belongs to the problem whose ink box (else printed box) holds its center; when boxes overlap,
    /// the one sharing more area with the stroke wins. Times come from the shared stroke-timestamp math.
    static func attributeTiming(results: [PageProblemResult],
                                drawing: PKDrawing,
                                pageSize: CGSize,
                                cutoff: Date,
                                pauses: [DateInterval],
                                bookTarget: Double? = nil) {
        let boxes: [(PageProblemResult, NormalizedRect)] = results.compactMap { result in
            guard result.attempted, let box = result.inkBBox ?? result.bbox else { return nil }
            return (result, box)
        }
        guard !boxes.isEmpty else { return }

        var intervals: [UUID: [StrokeInterval]] = [:]
        var seen = Set<Int64>()
        for stroke in drawing.strokes where stroke.path.creationDate <= cutoff {
            guard seen.insert(StrokeTimeline.key(of: stroke)).inserted else { continue }
            let bounds = stroke.renderBounds
            guard !bounds.isNull, !bounds.isInfinite else { continue }
            let strokeBox = NormalizedRect.fromCanonical(bounds, pageSize: pageSize)
            let centerX = (strokeBox.x0 + strokeBox.x1) / 2
            let centerY = (strokeBox.y0 + strokeBox.y1) / 2
            let owner = boxes
                .filter { $0.1.contains(x: centerX, y: centerY) }
                .max { $0.1.intersectionArea(with: strokeBox) < $1.1.intersectionArea(with: strokeBox) }
            guard let owner else { continue }
            intervals[owner.0.id, default: []].append(StrokeTimeline.interval(of: stroke))
        }

        for (result, _) in boxes {
            let summary = StrokeTimeline.summarize(intervals[result.id] ?? [], pauses: pauses)
            result.solveSeconds = summary.writingSeconds + summary.stallSeconds
            result.stallCount = summary.stallCount
            result.stallSeconds = summary.stallSeconds
            result.firstStrokeAt = summary.firstStrokeAt
            // v1.1: the book's own target (e.g. a honeypot cut time) wins over the global setting.
            let limit = AppPreferences.overtimeLimitSeconds(isMultiStep: result.kind == .essay, bookTarget: bookTarget)
            result.isOvertime = result.solveSeconds > limit
        }
    }
}
