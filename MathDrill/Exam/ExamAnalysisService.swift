import Foundation
import SwiftData
import UIKit

/// School past-exam tendency analysis (v1.1 요구 4), map-reduce:
/// map = one call per exam paper (≤ 8 low-res page images, tutor model), reduce = one text-only call over the
/// per-exam JSONs (deep model when set). Per-exam results are cached in `StudyBook.examProfileJSON`, so a rerun
/// only redoes failed or new papers. The short summary feeds `ExamPlan.examProfileSummary` → the curriculum prompt.
@MainActor
enum ExamAnalysisService {
    static let maxPagesPerExam = 8
    static let defaultPages = 24
    static let defaultExamPages = 4
    static let imageLongSide: CGFloat = 1400
    static let jpegQuality: CGFloat = 0.7
    static let mapMaxTokens = 6000
    static let reduceMaxTokens = 8000
    static let summaryLimit = 600
    static let planSummaryLimit = 800
    static let unitNameLimit = 60

    enum AnalysisError: LocalizedError {
        case noPages
        case pageRender(Int)
        case allFailed(String)
        case reduceFailed(String)

        var errorDescription: String? {
            switch self {
            case .noPages: return "분석할 쪽이 없습니다. 쪽 범위를 확인하세요."
            case .pageRender(let page): return "p.\(page + 1)을 렌더링하지 못했습니다."
            case .allFailed(let detail): return "모든 시험지 분석이 실패했습니다: \(detail)"
            case .reduceFailed(let detail):
                return "시험지별 분석은 저장했지만 종합 요약에 실패했습니다: \(detail). 다시 시도하면 요약만 다시 합니다."
            }
        }
    }

    // MARK: - Page grouping

    /// "1-4, 5-8, 9-12" (1-based PDF pages): every comma-separated part is one exam paper; papers longer than
    /// `maxPagesPerExam` are split. nil when a part can't be read.
    static func examRanges(from text: String, pageCount: Int) -> [ClosedRange<Int>]? {
        let parts = text.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return [] }
        var result: [ClosedRange<Int>] = []
        for part in parts {
            guard let ranges = PageRanges.parse(part, pageCount: pageCount), !ranges.isEmpty else { return nil }
            result.append(contentsOf: chunked(ranges))
        }
        return result
    }

    /// The first `defaultPages` pages in `defaultExamPages`-page papers.
    static func defaultRanges(pageCount: Int) -> [ClosedRange<Int>] {
        let last = min(pageCount, defaultPages) - 1
        guard last >= 0 else { return [] }
        return stride(from: 0, through: last, by: defaultExamPages).map { start in
            start...min(last, start + defaultExamPages - 1)
        }
    }

    static func chunked(_ ranges: [ClosedRange<Int>]) -> [ClosedRange<Int>] {
        ranges.flatMap { range -> [ClosedRange<Int>] in
            stride(from: range.lowerBound, through: range.upperBound, by: maxPagesPerExam).map { start in
                start...min(range.upperBound, start + maxPagesPerExam - 1)
            }
        }
    }

    /// One comma part per paper, for the editor.
    static func editText(_ ranges: [ClosedRange<Int>]) -> String {
        PageRanges.editText(ranges)
    }

    // MARK: - Unit names (so the map step uses the student's own unit names)

    /// TOC unit names of the active plan's in-scope books (else of every book with a TOC), deduplicated.
    static func unitNames(context: ModelContext) -> [String] {
        let books = (try? context.fetch(FetchDescriptor<StudyBook>(sortBy: [SortDescriptor(\StudyBook.createdAt)]))) ?? []
        let plan = ExamPlanStore.active(in: context)
        let scope = plan?.scope ?? ExamScope()
        var names: [String] = []
        var seen = Set<String>()

        func collect(_ book: StudyBook, onlyInScope: Bool) {
            guard let toc = book.toc, !toc.units.isEmpty else { return }
            let scopeRanges = onlyInScope ? scope.ranges(for: book) : nil
            for unit in toc.resolved(pageCount: book.pageCount) {
                if let scopeRanges, !scopeRanges.contains(where: { $0.overlaps(unit.range) }) { continue }
                let name = unit.unit.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, seen.insert(name).inserted else { continue }
                names.append(name)
            }
        }

        if !scope.books.isEmpty {
            for book in books where scope.contains(book.id) && book.effectiveRole != .pastExam {
                collect(book, onlyInScope: true)
            }
        }
        if names.isEmpty {
            for book in books where book.effectiveRole != .pastExam {
                collect(book, onlyInScope: false)
            }
        }
        return Array(names.prefix(unitNameLimit))
    }

    // MARK: - Prompts

    static let mapSystemPrompt = """
    You analyze ONE Korean high-school math school exam paper (내신 기출) from photos of its pages. The pages may also
    contain answer keys or worked solutions; ignore those when counting problems.
    Return ONLY one JSON object, no code fences:
    {"title":"","problem_count":0,"units":[{"unit":"","value":0}],"difficulty":{"easy":0,"medium":0,"hard":0,"killer":0},
    "killer_patterns":[""],"essay_features":[""],"notes":""}
    - title: the exam as printed (year, semester, midterm/final, school, grade), "" if not shown.
    - units: how many problems test each unit. Use a name from the given unit list whenever one fits; otherwise a
      short standard curriculum unit name.
    - difficulty: problem counts for a typical 내신 student: easy (basic, one step), medium (standard 유형),
      hard (several steps or a less common idea), killer (the 1-3 problems that decide the top grade).
    - killer_patterns: 1-4 short notes on what makes the hardest problems hard (concept combination, condition
      type, figure reading, heavy computation). essay_features: what the 서술형 problems ask and how they are scored,
      [] when there are none.
    - notes: format facts (객관식/서술형 counts, points, time) under 120 characters.
    - If the pages are not an exam paper, return problem_count 0 and say so in notes.
    Write in Korean. Math in $...$; inside JSON strings escape every backslash (\\\\frac).
    """

    static let reduceSystemPrompt = """
    You combine per-exam analyses of ONE school's past math exams into that school's tendencies, for a student planning
    how to study for the next exam of the same school.
    Return ONLY one JSON object, no code fences:
    {"difficulty":"","unit_weights":[{"unit":"","value":0.0}],"killer_patterns":[""],"essay":"","time_strategy":"","summary":""}
    - difficulty: overall level and spread in 1-2 sentences. unit_weights: share of problems per unit (0-1, summing
      to about 1), biggest first, at most 10. killer_patterns: the recurring kinds of top-grade problems (at most 4).
    - essay: recurring 서술형 habits (what is graded, typical steps). time_strategy: how to split exam time.
    - summary: at most 500 Korean characters with the facts that should change what the student practices.
    - Base everything on the analyses given; when there are few exams, say how sure you are.
    Write in Korean.
    """

    // MARK: - Run

    /// Analyzes `ranges` of `book` (each range = one paper). Cached papers are reused unless `force`.
    /// Partial progress is saved after every paper, so a failed run keeps what succeeded.
    static func analyze(book: StudyBook,
                        ranges: [ClosedRange<Int>],
                        force: Bool,
                        context: ModelContext,
                        progress: @escaping (String) -> Void) async throws -> ExamProfile {
        guard !ranges.isEmpty else { throw AnalysisError.noPages }
        let mapModel = try APIConfiguration.requireTutorModel()
        let reduceModel = APIConfiguration.deepModelIfSet() ?? mapModel
        let client = try OpenAIClient.fromSettings(timeout: OpenAIClient.deepTimeout)
        let units = unitNames(context: context)

        var profile = book.examProfile ?? ExamProfile()
        let cached = Dictionary((profile.exams ?? []).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var exams: [ExamProfile.Exam] = []
        var lastError: String?

        for (index, range) in ranges.enumerated() {
            let key = ExamProfile.Exam.key(startIndex: range.lowerBound, endIndex: range.upperBound)
            if !force, let hit = cached[key], hit.succeeded {
                exams.append(hit)
                continue
            }
            progress("시험지 \(index + 1)/\(ranges.count) 분석 중 (p.\(range.lowerBound + 1)–\(range.upperBound + 1))")
            var exam = ExamProfile.Exam(key: key, startIndex: range.lowerBound, endIndex: range.upperBound)
            do {
                exam = try await mapExam(book: book, range: range, units: units, model: mapModel,
                                         client: client, context: context)
            } catch {
                exam.error = error.localizedDescription
                lastError = exam.error
            }
            exams.append(exam)
            // Cache partial progress at once.
            profile.exams = exams + (profile.exams ?? []).filter { old in
                !exams.contains { $0.key == old.key } && ranges.contains { ExamProfile.Exam.key(startIndex: $0.lowerBound, endIndex: $0.upperBound) == old.key }
            }
            book.examProfile = profile
            try? context.save()
        }
        profile.exams = exams
        book.examProfile = profile
        try? context.save()

        let succeeded = exams.filter { $0.succeeded && ($0.problemCount ?? 0) > 0 }
        guard !succeeded.isEmpty else {
            throw AnalysisError.allFailed(lastError ?? "시험지로 인식된 쪽이 없습니다")
        }

        progress("시험지 \(succeeded.count)개 종합 중")
        do {
            let reduced = try await reduce(succeeded, units: units, model: reduceModel, client: client, context: context)
            profile.profile = reduced.detail
            profile.summary = clip(reduced.summary, summaryLimit)
            profile.analyzedAt = Date().timeIntervalSince1970
            profile.model = reduceModel
        } catch {
            book.examProfile = profile
            try? context.save()
            throw AnalysisError.reduceFailed(error.localizedDescription)
        }
        book.examProfile = profile
        refreshPlanSummary(context: context)
        try? context.save()
        return profile
    }

    // MARK: - Map

    private static func mapExam(book: StudyBook,
                                range: ClosedRange<Int>,
                                units: [String],
                                model: String,
                                client: OpenAIClient,
                                context: ModelContext) async throws -> ExamProfile.Exam {
        var parts: [ChatContentPart] = []
        for pageIndex in range {
            guard let image = await PageImageStore.shared.image(pdfRelativePath: book.pdfRelativePath,
                                                                cacheKey: book.id.uuidString,
                                                                pageIndex: pageIndex,
                                                                longSide: imageLongSide,
                                                                whitened: book.whitenByDefault),
                  let jpeg = ImageEncoder.jpegData(image, maxLongSide: imageLongSide, quality: jpegQuality) else {
                throw AnalysisError.pageRender(pageIndex)
            }
            parts.append(.text("[p.\(pageIndex + 1)]"))
            parts.append(.jpeg(jpeg))
        }
        if !units.isEmpty {
            parts.append(.text("[단원 목록] " + units.joined(separator: " / ")))
        }
        parts.append(.text("이 시험지 한 회분을 분석해 JSON으로만 답하세요."))

        let chat = try await client.chat(model: model,
                                         messages: [.system(mapSystemPrompt), .user(parts)],
                                         maxTokens: mapMaxTokens)
        UsageRecorder.record(chat, purpose: .examAnalysis, in: context)
        guard !chat.wasTruncated else { throw CurriculumService.PlanError.truncated }
        let raw = try LenientJSON.decode(RawExamMap.self, from: chat.text)

        var exam = ExamProfile.Exam(key: ExamProfile.Exam.key(startIndex: range.lowerBound, endIndex: range.upperBound),
                                    startIndex: range.lowerBound,
                                    endIndex: range.upperBound)
        exam.title = raw.title
        exam.problemCount = raw.problemCount
        exam.units = raw.units
        exam.difficulty = raw.difficulty
        exam.killerPatterns = raw.killerPatterns
        exam.essayFeatures = raw.essayFeatures
        exam.notes = raw.notes
        exam.model = chat.model
        exam.analyzedAt = Date().timeIntervalSince1970
        return exam
    }

    // MARK: - Reduce

    private static func reduce(_ exams: [ExamProfile.Exam],
                               units: [String],
                               model: String,
                               client: OpenAIClient,
                               context: ModelContext) async throws -> (detail: ExamProfile.Detail, summary: String) {
        var lines: [String] = ["[시험지별 분석 \(exams.count)회]"]
        for exam in exams {
            var line = "- \(exam.title?.nilIfBlank ?? "p.\(exam.startIndex + 1)–\(exam.endIndex + 1)")"
            line += " · 문항 \(exam.problemCount ?? 0)"
            if let units = exam.units, !units.isEmpty {
                line += " · 단원 " + units.map { "\($0.unit) \(Int($0.value))" }.joined(separator: ", ")
            }
            if let d = exam.difficulty {
                line += " · 난이도 쉬움\(d.easy ?? 0)/보통\(d.medium ?? 0)/어려움\(d.hard ?? 0)/킬러\(d.killer ?? 0)"
            }
            if let killers = exam.killerPatterns, !killers.isEmpty {
                line += " · 킬러: " + killers.joined(separator: "; ")
            }
            if let essay = exam.essayFeatures, !essay.isEmpty {
                line += " · 서술형: " + essay.joined(separator: "; ")
            }
            if let notes = exam.notes?.nilIfBlank {
                line += " · 메모: " + notes
            }
            lines.append(line)
        }
        if !units.isEmpty {
            lines.append("[단원 목록] " + units.joined(separator: " / "))
        }
        lines.append("이 학교의 출제 경향을 종합해 JSON으로만 답하세요.")

        let chat = try await client.chat(model: model,
                                         messages: [.system(reduceSystemPrompt), .user([.text(lines.joined(separator: "\n"))])],
                                         maxTokens: reduceMaxTokens)
        UsageRecorder.record(chat, purpose: .examSummary, in: context)
        guard !chat.wasTruncated else { throw CurriculumService.PlanError.truncated }
        let raw = try LenientJSON.decode(RawExamReduce.self, from: chat.text)
        let detail = ExamProfile.Detail(difficulty: raw.difficulty,
                                        unitWeights: raw.unitWeights,
                                        killerPatterns: raw.killerPatterns,
                                        essay: raw.essay,
                                        timeStrategy: raw.timeStrategy)
        let summary = raw.summary?.nilIfBlank ?? [raw.difficulty, raw.essay, raw.timeStrategy]
            .compactMap { $0?.nilIfBlank }
            .joined(separator: " ")
        guard !summary.isEmpty else { throw LenientJSON.DecodeError.noJSONFound }
        return (detail, summary)
    }

    // MARK: - Plan summary

    /// Rewrites the active plan's `examProfileSummary` from the past-exam books' summaries (in-scope past-exam
    /// books first; every analyzed past-exam book when none is in scope). ≤ `planSummaryLimit` characters.
    static func refreshPlanSummary(context: ModelContext) {
        guard let plan = ExamPlanStore.active(in: context) else { return }
        let books = (try? context.fetch(FetchDescriptor<StudyBook>(sortBy: [SortDescriptor(\StudyBook.createdAt)]))) ?? []
        let analyzed = books.filter { $0.effectiveRole == .pastExam && ($0.examProfile?.summary?.nilIfBlank != nil) }
        let scope = plan.scope
        let inScope = analyzed.filter { scope.contains($0.id) }
        let chosen = inScope.isEmpty ? analyzed : inScope
        guard !chosen.isEmpty else {
            // No analyzed past exam left (e.g. the book was deleted): drop the stale summary.
            if plan.examProfileSummary != nil {
                plan.examProfileSummary = nil
                plan.updatedAt = Date()
            }
            return
        }
        let text = chosen.compactMap { book -> String? in
            guard let summary = book.examProfile?.summary?.nilIfBlank else { return nil }
            return chosen.count == 1 ? summary : "「\(book.title)」 \(summary)"
        }.joined(separator: "\n")
        plan.examProfileSummary = clip(text, planSummaryLimit)
        plan.updatedAt = Date()
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit - 1)) + "…" : trimmed
    }
}

// MARK: - Raw replies

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct RawExamMap: Decodable {
    var title: String?
    var problemCount: Int?
    var units: [ExamProfile.UnitShare]
    var difficulty: ExamProfile.Difficulty?
    var killerPatterns: [String]
    var essayFeatures: [String]
    var notes: String?

    private enum CodingKeys: String, CodingKey {
        case title, units, difficulty, notes
        case problemCount = "problem_count"
        case killerPatterns = "killer_patterns"
        case essayFeatures = "essay_features"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = LenientField.string(container, .title)
        problemCount = LenientField.int(container, .problemCount).map(abs)
        units = (try? container.decodeIfPresent([RawUnitShare].self, forKey: .units))?.compactMap { $0.share } ?? []
        difficulty = (try? container.decodeIfPresent(RawDifficulty.self, forKey: .difficulty))?.value
        killerPatterns = LenientField.strings(container, .killerPatterns)
        essayFeatures = LenientField.strings(container, .essayFeatures)
        notes = LenientField.string(container, .notes)
    }
}

struct RawExamReduce: Decodable {
    var difficulty: String?
    var unitWeights: [ExamProfile.UnitShare]
    var killerPatterns: [String]
    var essay: String?
    var timeStrategy: String?
    var summary: String?

    private enum CodingKeys: String, CodingKey {
        case difficulty, essay, summary
        case unitWeights = "unit_weights"
        case killerPatterns = "killer_patterns"
        case timeStrategy = "time_strategy"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        difficulty = LenientField.string(container, .difficulty)
        unitWeights = (try? container.decodeIfPresent([RawUnitShare].self, forKey: .unitWeights))?.compactMap { $0.share } ?? []
        killerPatterns = LenientField.strings(container, .killerPatterns)
        essay = LenientField.string(container, .essay)
        timeStrategy = LenientField.string(container, .timeStrategy)
        summary = LenientField.string(container, .summary)
    }
}

/// `{"unit":"…","value":3}` (also `count` / `share`, numbers as strings).
private struct RawUnitShare: Decodable {
    var share: ExamProfile.UnitShare?

    private enum CodingKeys: String, CodingKey {
        case unit, value, count, share
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let unit = LenientField.string(container, .unit) else {
            share = nil
            return
        }
        let raw = LenientField.string(container, .value)
            ?? LenientField.string(container, .count)
            ?? LenientField.string(container, .share)
        let value = raw.flatMap { Double($0.replacingOccurrences(of: "%", with: "")) } ?? 0
        share = ExamProfile.UnitShare(unit: unit, value: value)
    }
}

private struct RawDifficulty: Decodable {
    var value: ExamProfile.Difficulty

    private enum CodingKeys: String, CodingKey {
        case easy, medium, hard, killer
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = ExamProfile.Difficulty(easy: LenientField.int(container, .easy),
                                       medium: LenientField.int(container, .medium),
                                       hard: LenientField.int(container, .hard),
                                       killer: LenientField.int(container, .killer))
    }
}
