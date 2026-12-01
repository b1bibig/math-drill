import Foundation

// MARK: - Raw model reply (lenient: every field may be missing or oddly typed)

struct RawPlanReply: Decodable {
    static let empty = RawPlanReply()

    var headline: String?
    var diagnosis: RawDiagnosis?
    var phases: [RawPhase]
    var todayQueue: [RawQueueItem]
    var skips: [RawSkip]

    private enum CodingKeys: String, CodingKey {
        case headline, diagnosis, phases
        case todayQueue = "today_queue"
        case todayQueueCamel = "todayQueue"
        case skips = "skip_recommendations"
        case skipsCamel = "skipRecommendations"
    }

    private init() {
        phases = []
        todayQueue = []
        skips = []
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        headline = LenientField.string(container, .headline)
        diagnosis = try? container.decodeIfPresent(RawDiagnosis.self, forKey: .diagnosis)
        phases = (try? container.decodeIfPresent([RawPhase].self, forKey: .phases)) ?? []
        todayQueue = (try? container.decodeIfPresent([RawQueueItem].self, forKey: .todayQueue))
            ?? (try? container.decodeIfPresent([RawQueueItem].self, forKey: .todayQueueCamel))
            ?? []
        skips = (try? container.decodeIfPresent([RawSkip].self, forKey: .skips))
            ?? (try? container.decodeIfPresent([RawSkip].self, forKey: .skipsCamel))
            ?? []
    }
}

/// `{"summary":"","weaknesses":[...]}` or just a string.
struct RawDiagnosis: Decodable {
    var summary: String?
    var weaknesses: [RawWeakness] = []

    private enum CodingKeys: String, CodingKey {
        case summary, weaknesses
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            summary = text
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = LenientField.string(container, .summary)
        weaknesses = (try? container.decodeIfPresent([RawWeakness].self, forKey: .weaknesses)) ?? []
    }
}

struct RawWeakness: Decodable {
    var unit: String?
    var evidence: String?
    var action: String?

    private enum CodingKeys: String, CodingKey {
        case unit, evidence, action
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        unit = LenientField.string(container, .unit)
        evidence = LenientField.string(container, .evidence)
        action = LenientField.string(container, .action)
    }
}

struct RawPhase: Decodable {
    var name: String?
    var fromDday: Int?
    var toDday: Int?
    var focus: String?

    private enum CodingKeys: String, CodingKey {
        case name, focus
        case fromDday = "from_dday"
        case toDday = "to_dday"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = LenientField.string(container, .name)
        focus = LenientField.string(container, .focus)
        // "D-14" parses as -14; D-day counts are never negative here.
        fromDday = LenientField.int(container, .fromDday).map(abs)
        toDday = LenientField.int(container, .toDday).map(abs)
    }
}

struct RawQueueItem: Decodable {
    var id: String?
    var book: String?
    var kind: String?
    var startPage: Int?
    var endPage: Int?
    var number: String?
    var targetMinutes: Int?
    var goal: String?
    var reason: String?

    private enum CodingKeys: String, CodingKey {
        case id, book, kind, number, goal, reason
        case startPage = "start_page"
        case endPage = "end_page"
        case targetMinutes = "target_minutes"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = LenientField.string(container, .id)
        book = LenientField.string(container, .book)
        kind = LenientField.string(container, .kind)?.lowercased()
        startPage = LenientField.int(container, .startPage).map(abs)
        endPage = LenientField.int(container, .endPage).map(abs)
        number = LenientField.string(container, .number)
        targetMinutes = LenientField.int(container, .targetMinutes).map(abs)
        goal = LenientField.string(container, .goal)
        reason = LenientField.string(container, .reason)
    }
}

struct RawSkip: Decodable {
    var book: String?
    var startPage: Int?
    var endPage: Int?
    var reason: String?

    private enum CodingKeys: String, CodingKey {
        case book, reason
        case startPage = "start_page"
        case endPage = "end_page"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        book = LenientField.string(container, .book)
        startPage = LenientField.int(container, .startPage).map(abs)
        endPage = LenientField.int(container, .endPage).map(abs)
        reason = LenientField.string(container, .reason)
    }
}

// MARK: - Validation

/// Turns a raw model reply into a `CurriculumPlan` the app can act on: aliases become book ids, 1-based pages become
/// clamped 0-based indexes inside the book (and inside the exam scope for in-scope books), unknown kinds and books
/// are dropped, minutes are bounded and the queue is cut once it runs well past the daily budget. Everything that
/// was changed is listed in `notes` so the student can see it.
enum CurriculumPlanValidator {
    static let maxQueueItems = 10
    static let maxWeaknesses = 3
    static let maxPhases = 8
    static let maxSkips = 8
    static let minutesRange: ClosedRange<Int> = 5...240
    static let defaultMinutes = 20
    /// The queue may run this far past the daily budget before the tail is dropped.
    static let budgetSlack = 1.3

    static func validate(_ raw: RawPlanReply,
                         telemetry: CurriculumTelemetry,
                         model: String?,
                         variantsEnabled: Bool,
                         fallback: CurriculumPlan) -> CurriculumPlan {
        var notes: [String] = []
        var dropped: [String] = []

        // Queue
        var items: [CurriculumPlan.QueueItem] = []
        var usedIDs = Set<String>()
        var totalMinutes = 0
        let budgetCap = Int(Double(telemetry.dailyBudgetMinutes) * budgetSlack)
        for (index, rawItem) in raw.todayQueue.enumerated() {
            guard items.count < maxQueueItems else {
                dropped.append("\(index + 1)번 항목(개수 초과)")
                continue
            }
            let item: CurriculumPlan.QueueItem
            switch makeItem(rawItem, telemetry: telemetry, variantsEnabled: variantsEnabled) {
            case .failure(let reason):
                dropped.append("\(index + 1)번 항목(\(reason))")
                continue
            case .success(let built):
                item = built
            }
            if totalMinutes + item.targetMinutes > budgetCap && !items.isEmpty {
                dropped.append("\(index + 1)번 항목(하루 예산 초과)")
                continue
            }
            var unique = item
            var id = rawItem.id ?? "q\(index + 1)"
            if !usedIDs.insert(id).inserted {
                id = "q\(index + 1)-\(items.count)"
                usedIDs.insert(id)
            }
            unique.id = id
            totalMinutes += unique.targetMinutes
            items.append(unique)
        }
        if !dropped.isEmpty {
            notes.append("검증에서 제외: " + dropped.joined(separator: ", "))
        }
        if items.isEmpty {
            items = fallback.todayQueue
            notes.append("AI 큐가 비었거나 모두 무효라 앱 기본 큐로 채웠습니다.")
        }

        // Diagnosis
        let weaknesses = (raw.diagnosis?.weaknesses ?? []).compactMap { weak -> CurriculumPlan.Weakness? in
            guard let unit = weak.unit else { return nil }
            return CurriculumPlan.Weakness(unit: clip(unit, 60),
                                           evidence: clip(weak.evidence ?? "", 160),
                                           action: clip(weak.action ?? "", 160))
        }

        // Phases
        let phases = raw.phases.prefix(maxPhases).compactMap { phase -> CurriculumPlan.Phase? in
            guard let name = phase.name else { return nil }
            return CurriculumPlan.Phase(name: clip(name, 40),
                                        fromDday: phase.fromDday,
                                        toDday: phase.toDday,
                                        focus: clip(phase.focus ?? "", 200))
        }

        // Skips
        var skips: [CurriculumPlan.Skip] = []
        for rawSkip in raw.skips where skips.count < maxSkips {
            guard let alias = rawSkip.book, let book = resolveBook(alias, telemetry: telemetry),
                  let start = rawSkip.startPage else { continue }
            let range = clampedRange(start: start, end: rawSkip.endPage ?? start, pageCount: book.pageCount)
            skips.append(CurriculumPlan.Skip(bookID: book.bookID,
                                             startIndex: range.lowerBound,
                                             endIndex: range.upperBound,
                                             reason: clip(rawSkip.reason ?? "", 160)))
        }

        let headline = raw.headline.map { clip($0, 80) } ?? fallback.headline
        return CurriculumPlan(source: "ai",
                              createdAtEpoch: telemetry.now.timeIntervalSince1970,
                              model: model,
                              headline: headline,
                              diagnosis: clip(raw.diagnosis?.summary ?? "", 400),
                              weaknesses: Array(weaknesses.prefix(maxWeaknesses)),
                              phases: Array(phases),
                              todayQueue: items,
                              skips: skips,
                              notes: notes)
    }

    private enum ItemResult {
        case success(CurriculumPlan.QueueItem)
        case failure(String)
    }

    private static func makeItem(_ raw: RawQueueItem,
                                 telemetry: CurriculumTelemetry,
                                 variantsEnabled: Bool) -> ItemResult {
        guard let kindText = raw.kind, let kind = CurriculumQueueKind(rawValue: kindText) else {
            return .failure("종류 알 수 없음")
        }
        let minutes = min(max(raw.targetMinutes ?? defaultMinutes, minutesRange.lowerBound), minutesRange.upperBound)
        let goal = clip(raw.goal ?? "", 120)
        let reason = clip(raw.reason ?? "", 200)

        switch kind {
        case .review:
            // A book is optional; an unknown alias simply means "all books".
            let book = raw.book.flatMap { resolveBook($0, telemetry: telemetry) }
            return .success(CurriculumPlan.QueueItem(id: "", kind: .review, bookID: book?.bookID,
                                                     startIndex: nil, endIndex: nil, numberLabel: nil,
                                                     targetMinutes: minutes,
                                                     goal: goal.isEmpty ? "기한이 된 복습 모두 처리" : goal,
                                                     reason: reason))
        case .pages, .variant:
            if kind == .variant && !variantsEnabled {
                return .failure("변형 테스트는 다음 업데이트")
            }
            guard let alias = raw.book, let book = resolveBook(alias, telemetry: telemetry) else {
                return .failure("책 별칭 없음")
            }
            guard let start = raw.startPage else { return .failure("시작 쪽 없음") }
            var range = clampedRange(start: start, end: raw.endPage ?? start, pageCount: book.pageCount)
            if let scope = book.scopeRanges, telemetry.scopeIsActive {
                // In-scope books: keep only the part that lies inside the exam scope.
                guard let clipped = intersect(range, with: scope) else { return .failure("시험 범위 밖") }
                range = clipped
            }
            if kind == .variant && raw.number == nil {
                return .failure("변형 대상 번호 없음")
            }
            return .success(CurriculumPlan.QueueItem(id: "", kind: kind, bookID: book.bookID,
                                                     startIndex: range.lowerBound, endIndex: range.upperBound,
                                                     numberLabel: raw.number,
                                                     targetMinutes: minutes,
                                                     goal: goal, reason: reason))
        }
    }

    /// "B1", "b1", "B1 (쎈 수학)", or the exact book title.
    static func resolveBook(_ text: String, telemetry: CurriculumTelemetry) -> CurriculumTelemetry.Book? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = trimmed.split(whereSeparator: { $0 == " " || $0 == "(" || $0 == ":" || $0 == "·" })
            .first.map(String.init)?.uppercased() ?? ""
        if let id = telemetry.aliasMap[token], let book = telemetry.book(id) {
            return book
        }
        return telemetry.books.first { $0.title == trimmed }
    }

    /// 1-based pages → 0-based indexes inside the book, start ≤ end.
    static func clampedRange(start: Int, end: Int, pageCount: Int) -> ClosedRange<Int> {
        let last = max(0, pageCount - 1)
        let a = min(max(0, start - 1), last)
        let b = min(max(0, end - 1), last)
        return min(a, b)...max(a, b)
    }

    /// The first overlap of `range` with the scope ranges (a queue item stays one contiguous run).
    static func intersect(_ range: ClosedRange<Int>, with scope: [ClosedRange<Int>]) -> ClosedRange<Int>? {
        for part in scope where part.overlaps(range) {
            return max(part.lowerBound, range.lowerBound)...min(part.upperBound, range.upperBound)
        }
        return nil
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit)) + "…" : trimmed
    }
}
