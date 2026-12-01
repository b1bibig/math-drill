import Foundation

// v1.1 curriculum value types. All of them live in String JSON columns with a `"v":1` version tag and decode
// leniently: a column that fails to decode reads as nil and the original text is kept until the user overwrites it.

enum CodableJSON {
    static func encode<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode<T: Decodable>(_ type: T.Type, from json: String?) -> T? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - Page ranges (0-based PDF page indexes, inclusive)

enum PageRanges {
    /// Sorted, overlapping/adjacent ranges joined.
    static func merge(_ ranges: [ClosedRange<Int>]) -> [ClosedRange<Int>] {
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Int>] = []
        for range in sorted {
            if let last = merged.last, range.lowerBound <= last.upperBound + 1 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// Ranges covering the given indexes.
    static func ranges(of indexes: [Int]) -> [ClosedRange<Int>] {
        merge(indexes.map { $0...$0 })
    }

    /// "p.12–40, 45" with 1-based page numbers as the app shows them.
    static func label(_ ranges: [ClosedRange<Int>], limit: Int = 8) -> String {
        guard !ranges.isEmpty else { return "없음" }
        var parts = ranges.prefix(limit).map { range -> String in
            range.lowerBound == range.upperBound
                ? "\(range.lowerBound + 1)"
                : "\(range.lowerBound + 1)–\(range.upperBound + 1)"
        }
        if ranges.count > limit {
            parts.append("외 \(ranges.count - limit)구간")
        }
        return "p." + parts.joined(separator: ", ")
    }

    static func count(_ ranges: [ClosedRange<Int>]) -> Int {
        ranges.reduce(0) { $0 + $1.count }
    }

    /// Parses "12-40, 55, 60~62" (1-based) into 0-based ranges clamped to the book; nil when any part is invalid.
    static func parse(_ text: String, pageCount: Int) -> [ClosedRange<Int>]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var result: [ClosedRange<Int>] = []
        let separators = CharacterSet(charactersIn: ",;\n")
        for rawPart in trimmed.components(separatedBy: separators) {
            let part = rawPart.trimmingCharacters(in: .whitespaces)
            if part.isEmpty { continue }
            let bounds = part.components(separatedBy: CharacterSet(charactersIn: "-~–")).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard (1...2).contains(bounds.count),
                  let first = Int(bounds[0]),
                  let last = Int(bounds.count == 2 ? bounds[1] : bounds[0]) else { return nil }
            let low = min(first, last), high = max(first, last)
            // A start inside the book is required; an end past the last page is clamped to it.
            guard low >= 1, low <= pageCount else { return nil }
            result.append((low - 1)...(min(high, pageCount) - 1))
        }
        return merge(result)
    }

    static func editText(_ ranges: [ClosedRange<Int>]) -> String {
        ranges.map { range in
            range.lowerBound == range.upperBound
                ? "\(range.lowerBound + 1)"
                : "\(range.lowerBound + 1)-\(range.upperBound + 1)"
        }.joined(separator: ", ")
    }
}

// MARK: - Table of contents

/// `StudyBook.tocJSON`: `{"v":1,"pageOffset":N?,"units":[...]}`.
/// Printed page numbers and PDF pages differ (covers, front matter), so each unit stores the resolved PDF page
/// (`startIndex`, 0-based) and keeps the printed number only for display / re-resolving with a new offset.
struct BookTOC: Codable, Equatable {
    var v: Int = 1
    /// PDF page (1-based) = printed page + pageOffset. Same meaning as `AnswerKey.pageOffset`.
    var pageOffset: Int?
    var units: [TOCUnit] = []

    static func decode(_ json: String?) -> BookTOC? {
        CodableJSON.decode(BookTOC.self, from: json)
    }

    var jsonString: String? { CodableJSON.encode(self) }

    /// Units sorted by start page with end pages filled in (next unit's start − 1, last unit to the book's end).
    func resolved(pageCount: Int) -> [ResolvedTOCUnit] {
        guard pageCount > 0 else { return [] }
        let sorted = units
            .map { unit -> TOCUnit in
                var copy = unit
                copy.startIndex = min(max(0, unit.startIndex), pageCount - 1)
                return copy
            }
            .sorted { $0.startIndex < $1.startIndex }
        var result: [ResolvedTOCUnit] = []
        for (index, unit) in sorted.enumerated() {
            let nextStart = index + 1 < sorted.count ? sorted[index + 1].startIndex : pageCount
            let end = max(unit.startIndex, nextStart - 1)
            result.append(ResolvedTOCUnit(index: index, unit: unit, range: unit.startIndex...min(end, pageCount - 1)))
        }
        return result
    }

    /// Problems that block saving: empty titles, pages outside the book, start pages that do not increase.
    func issues(pageCount: Int) -> [String] {
        var problems: [String] = []
        if units.isEmpty { problems.append("단원이 하나도 없습니다.") }
        var previous = -1
        for (index, unit) in units.enumerated() {
            let name = unit.title.trimmingCharacters(in: .whitespaces).isEmpty ? "\(index + 1)번째 단원" : unit.title
            if unit.title.trimmingCharacters(in: .whitespaces).isEmpty {
                problems.append("\(index + 1)번째 단원의 이름이 비어 있습니다.")
            }
            if unit.startIndex < 0 || unit.startIndex >= pageCount {
                problems.append("\(name): 시작 쪽이 책 범위(1–\(pageCount)) 밖입니다.")
            } else if unit.startIndex <= previous {
                problems.append("\(name): 시작 쪽이 앞 단원보다 커야 합니다.")
            }
            previous = max(previous, unit.startIndex)
        }
        return problems
    }
}

struct TOCUnit: Codable, Equatable, Identifiable {
    /// Editing identity only; not stored.
    var id = UUID()
    /// 대단원 (optional parent heading).
    var chapter: String?
    /// 중단원 / 소단원 name.
    var title: String
    /// As printed in the table of contents.
    var printedStart: Int?
    /// 0-based PDF page index where the unit starts.
    var startIndex: Int

    enum CodingKeys: String, CodingKey {
        case chapter, title, printedStart, startIndex
    }

    init(chapter: String? = nil, title: String, printedStart: Int? = nil, startIndex: Int) {
        self.chapter = chapter
        self.title = title
        self.printedStart = printedStart
        self.startIndex = startIndex
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chapter = LenientField.string(container, .chapter)
        title = LenientField.string(container, .title) ?? ""
        printedStart = LenientField.int(container, .printedStart)
        startIndex = LenientField.int(container, .startIndex) ?? 0
    }

    var displayTitle: String {
        if let chapter, !chapter.isEmpty { return "\(chapter) › \(title)" }
        return title
    }
}

struct ResolvedTOCUnit: Identifiable {
    let index: Int
    let unit: TOCUnit
    let range: ClosedRange<Int>

    var id: Int { index }
    var title: String { unit.displayTitle }
}

// MARK: - Exam scope

/// `ExamPlan.scopeJSON`: `{"v":1,"books":[{"bookID":"…","units":[0,1,2],"ranges":[[s,e]]}]}`.
/// `units` index into the book's resolved TOC; `ranges` are 0-based inclusive PDF pages. A listed book with
/// neither is in scope as a whole.
struct ExamScope: Codable, Equatable {
    var v: Int = 1
    var books: [Entry] = []

    struct Entry: Codable, Equatable {
        var bookID: UUID
        var units: [Int]?
        var ranges: [[Int]]?
    }

    static func decode(_ json: String?) -> ExamScope? {
        CodableJSON.decode(ExamScope.self, from: json)
    }

    var jsonString: String? { CodableJSON.encode(self) }

    func entry(for bookID: UUID) -> Entry? {
        books.first { $0.bookID == bookID }
    }

    func contains(_ bookID: UUID) -> Bool {
        entry(for: bookID) != nil
    }

    /// The book's in-scope pages; nil when the book is not in scope.
    func ranges(for book: StudyBook) -> [ClosedRange<Int>]? {
        guard let entry = entry(for: book.id), book.pageCount > 0 else { return nil }
        let last = book.pageCount - 1
        var result: [ClosedRange<Int>] = []
        if let units = entry.units, !units.isEmpty, let toc = book.toc {
            let resolved = toc.resolved(pageCount: book.pageCount)
            for index in units where resolved.indices.contains(index) {
                result.append(resolved[index].range)
            }
        }
        for pair in entry.ranges ?? [] where pair.count == 2 {
            let low = min(max(0, min(pair[0], pair[1])), last)
            let high = min(max(0, max(pair[0], pair[1])), last)
            result.append(low...high)
        }
        if result.isEmpty && (entry.units ?? []).isEmpty && (entry.ranges ?? []).isEmpty {
            return [0...last]
        }
        return PageRanges.merge(result)
    }
}

// MARK: - Past-exam profile (filled by the exam analysis in M2)

/// `StudyBook.examProfileJSON` (past-exam books): per-exam "map" results (kept as a cache so a re-run only redoes
/// failed or new exams), the "reduce" profile, and a short summary that is injected into the curriculum prompt.
struct ExamProfile: Codable, Equatable {
    var v: Int = 1
    var summary: String?
    var analyzedAt: Double?
    var exams: [Exam]?
    var profile: Detail?
    var model: String?

    /// One exam paper (a page range of the book) read by the map step.
    struct Exam: Codable, Equatable, Identifiable {
        /// `"<start>-<end>"` (0-based PDF pages); the cache key.
        var key: String
        var startIndex: Int
        var endIndex: Int
        var title: String?
        var problemCount: Int?
        var units: [UnitShare]?
        var difficulty: Difficulty?
        var killerPatterns: [String]?
        var essayFeatures: [String]?
        var notes: String?
        var error: String?
        var model: String?
        var analyzedAt: Double?

        var id: String { key }
        var succeeded: Bool { error == nil && analyzedAt != nil }

        static func key(startIndex: Int, endIndex: Int) -> String { "\(startIndex)-\(endIndex)" }
    }

    struct UnitShare: Codable, Equatable {
        var unit: String
        /// Problem count (map) or share 0...1 (reduce).
        var value: Double
    }

    struct Difficulty: Codable, Equatable {
        var easy: Int?
        var medium: Int?
        var hard: Int?
        var killer: Int?
    }

    /// The reduce step: the school's tendencies across all analyzed exams.
    struct Detail: Codable, Equatable {
        var difficulty: String?
        var unitWeights: [UnitShare]?
        var killerPatterns: [String]?
        var essay: String?
        var timeStrategy: String?
    }

    static func decode(_ json: String?) -> ExamProfile? {
        CodableJSON.decode(ExamProfile.self, from: json)
    }

    var jsonString: String? { CodableJSON.encode(self) }
}

// MARK: - Curriculum plan

enum CurriculumQueueKind: String, Codable, CaseIterable {
    /// Solve PDF pages startIndex...endIndex of a book.
    case pages
    /// Clear due SRS reviews (of one book, or all when bookID is nil).
    case review
    /// Honeypot variant test (M2).
    case variant

    var label: String {
        switch self {
        case .pages: return "풀이"
        case .review: return "복습"
        case .variant: return "변형 테스트"
        }
    }

    var systemImage: String {
        switch self {
        case .pages: return "pencil.and.outline"
        case .review: return "arrow.triangle.2.circlepath"
        case .variant: return "shuffle"
        }
    }
}

/// `ExamPlan.latestPlanJSON`: a validated plan. Book references are real ids, pages are 0-based and inside the book.
struct CurriculumPlan: Codable, Equatable {
    var v: Int = 1
    /// "ai" or "local".
    var source: String
    var createdAtEpoch: Double
    var model: String?
    var headline: String
    var diagnosis: String
    var weaknesses: [Weakness] = []
    var phases: [Phase] = []
    var todayQueue: [QueueItem] = []
    var skips: [Skip] = []
    /// What the validator changed or dropped, shown under the plan.
    var notes: [String] = []

    struct Weakness: Codable, Equatable, Identifiable {
        var unit: String
        var evidence: String
        var action: String
        var id: String { unit + evidence }
    }

    struct Phase: Codable, Equatable, Identifiable {
        var name: String
        /// D-day numbers, e.g. from 20 to 14.
        var fromDday: Int?
        var toDday: Int?
        var focus: String
        var id: String { name + "\(fromDday ?? -1)" }
    }

    struct QueueItem: Codable, Equatable, Identifiable {
        var id: String
        var kind: CurriculumQueueKind
        var bookID: UUID?
        var startIndex: Int?
        var endIndex: Int?
        /// Variant tests: the printed problem number, when the plan names one.
        var numberLabel: String?
        var targetMinutes: Int
        var goal: String
        var reason: String

        var pageRange: ClosedRange<Int>? {
            guard let startIndex else { return nil }
            return startIndex...max(startIndex, endIndex ?? startIndex)
        }
    }

    struct Skip: Codable, Equatable, Identifiable {
        var bookID: UUID
        var startIndex: Int
        var endIndex: Int
        var reason: String
        var id: String { "\(bookID.uuidString)#\(startIndex)-\(endIndex)" }
    }

    var isAI: Bool { source == "ai" }

    var createdAt: Date { Date(timeIntervalSince1970: createdAtEpoch) }

    var totalMinutes: Int { todayQueue.reduce(0) { $0 + $1.targetMinutes } }

    static func decode(_ json: String?) -> CurriculumPlan? {
        CodableJSON.decode(CurriculumPlan.self, from: json)
    }

    var jsonString: String? { CodableJSON.encode(self) }
}
