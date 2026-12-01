import Foundation

/// The rule-based queue (no AI, no cost). Shown before the first AI plan, when the API isn't set up, or when an AI
/// run failed, and used to fill an AI plan whose queue came back empty. Order: ① due reviews ② honeypot pages in
/// scope not yet touched (front first) ③ drill pages, weakest unit first ④ past-exam pages when time is left.
enum LocalQueueBuilder {
    /// Minutes per page when a book has no measured pace yet.
    static let defaultMinutesPerPage = 12.0
    static let minutesPerReview = 4
    /// Share of the budget the review item may take at most.
    static let reviewShare = 0.4
    /// Units weaker than this (latest accuracy) count as weak.
    static let weakRate = 0.7

    static func build(from telemetry: CurriculumTelemetry) -> CurriculumPlan {
        let budget = max(10, telemetry.dailyBudgetMinutes)
        var remaining = budget
        var items: [CurriculumPlan.QueueItem] = []

        // ① Reviews.
        if telemetry.review.dueNow > 0 {
            let minutes = min(max(10, telemetry.review.dueNow * minutesPerReview), Int(Double(budget) * reviewShare))
            items.append(CurriculumPlan.QueueItem(id: "",
                                                  kind: .review,
                                                  bookID: nil,
                                                  startIndex: nil,
                                                  endIndex: nil,
                                                  numberLabel: nil,
                                                  targetMinutes: minutes,
                                                  goal: "기한이 된 복습 \(telemetry.review.dueNow)문제 모두 처리",
                                                  reason: "간격 복습(1·3·7일) 기한이 지난 문제부터 먼저 비웁니다."))
            remaining -= minutes
        }

        let candidates = telemetry.books.filter { $0.inScope }
        let honeypots = candidates.filter { $0.role == .honeypot }
        let drills = candidates.filter { $0.role == .drill }
        let pastExams = candidates.filter { $0.role == .pastExam }

        // ② Honeypot pages (60% of what is left when drill books exist).
        if !honeypots.isEmpty, remaining >= 10 {
            let share = drills.isEmpty ? remaining : Int(Double(remaining) * 0.6)
            let perBook = max(10, share / honeypots.count)
            for book in honeypots where remaining >= 10 {
                if let item = nextPagesItem(book, minutes: min(perBook, remaining),
                                            goal: "인쇄본 그대로 풀고 노힌트·목표 시간 안에 정답",
                                            reason: "필수 출제풀(허니팟)의 아직 안 푼 시험 범위입니다.") {
                    items.append(item)
                    remaining -= item.targetMinutes
                } else if let item = weakSegmentItem(book, minutes: min(perBook, remaining)) {
                    items.append(item)
                    remaining -= item.targetMinutes
                }
            }
        }

        // ③ Drill books, weakest unit with untouched pages first.
        if !drills.isEmpty, remaining >= 10 {
            let perBook = max(10, remaining / drills.count)
            for book in drills where remaining >= 10 {
                let minutes = min(perBook, remaining)
                let weak = weakestSegments(book).first { segment in
                    book.untouchedInScope.contains { segment.range.contains($0) }
                }
                let item: CurriculumPlan.QueueItem?
                if let weak, let rate = weak.latest.rate {
                    let pages = book.untouchedInScope.filter { weak.range.contains($0) }
                    item = pagesItem(book, pages: pages, minutes: minutes,
                                     goal: "\(Self.short(weak.name)) 정답률 \(Int((rate * 100).rounded()))% → 80% 이상",
                                     reason: "최근 정답률이 낮은 단원의 남은 쪽입니다.")
                } else {
                    item = nextPagesItem(book, minutes: minutes,
                                         goal: "유형별 풀이 속도 확인",
                                         reason: "시험 범위에서 아직 안 푼 쪽(앞쪽부터)입니다.")
                }
                if let item {
                    items.append(item)
                    remaining -= item.targetMinutes
                }
            }
        }

        // ④ Past exams with what is left.
        if remaining >= 20, let book = pastExams.first,
           let item = nextPagesItem(book, minutes: remaining,
                                    goal: "실전처럼 시간 재고 한 회 풀기",
                                    reason: "남은 시간으로 학교 기출 감각을 맞춥니다.") {
            items.append(item)
            remaining -= item.targetMinutes
        }

        // Books without any role when nothing else produced work (e.g. no plan, roles not set yet).
        if items.allSatisfy({ $0.kind == .review }), remaining >= 10 {
            for book in candidates where book.role == .drill || book.role == .honeypot || !book.roleIsSet {
                guard remaining >= 10 else { break }
                if let item = nextPagesItem(book, minutes: min(remaining, 40),
                                            goal: "다음 쪽 이어 풀기",
                                            reason: "아직 안 푼 쪽입니다.") {
                    items.append(item)
                    remaining -= item.targetMinutes
                }
            }
        }

        for index in items.indices {
            items[index].id = "L\(index + 1)"
        }

        let headline: String
        if let title = telemetry.planTitle, let dDay = telemetry.dDay {
            let label = dDay > 0 ? "D-\(dDay)" : (dDay == 0 ? "D-Day" : "시험 지남")
            headline = "\(title) \(label) · 앱 기본 큐"
        } else {
            headline = "시험 계획 없이 만든 기본 큐"
        }

        let weaknesses = telemetry.books
            .flatMap { book in weakestSegments(book).map { (book, $0) } }
            .sorted { ($0.1.latest.rate ?? 1) < ($1.1.latest.rate ?? 1) }
            .prefix(3)
            .map { book, segment in
                CurriculumPlan.Weakness(unit: "\(book.alias) \(Self.short(segment.name))",
                                        evidence: "최근 정답 \(segment.latest.rateText) (\(segment.latest.total)문항)",
                                        action: "오답 복습 후 같은 단원 남은 문제 풀기")
            }

        var notes: [String] = []
        if telemetry.planTitle == nil {
            notes.append("커리 탭에서 시험 계획(날짜·하루 예산·범위)을 만들면 AI 커리를 짤 수 있습니다.")
        }
        if telemetry.books.contains(where: { !$0.roleIsSet }) {
            notes.append("역할이 없는 책은 유형서로 취급합니다. 서재에서 책을 길게 눌러 역할을 지정하세요.")
        }

        return CurriculumPlan(source: "local",
                              createdAtEpoch: telemetry.now.timeIntervalSince1970,
                              model: nil,
                              headline: headline,
                              diagnosis: "앱이 규칙으로 만든 큐입니다(AI 호출 없음): 복습 → 허니팟 미착수 쪽 → 유형서 약한 단원 → 기출.",
                              weaknesses: Array(weaknesses),
                              phases: [],
                              todayQueue: items,
                              skips: [],
                              notes: notes)
    }

    // MARK: - Helpers

    /// Weak units (at least 3 judged problems, latest accuracy below `weakRate`), weakest first.
    static func weakestSegments(_ book: CurriculumTelemetry.Book) -> [CurriculumTelemetry.Segment] {
        book.segments
            .filter { $0.latest.total >= 3 && ($0.latest.rate ?? 1) < weakRate }
            .sorted { ($0.latest.rate ?? 1) < ($1.latest.rate ?? 1) }
    }

    /// The first untouched in-scope pages of the book that fit `minutes`.
    static func nextPagesItem(_ book: CurriculumTelemetry.Book, minutes: Int, goal: String, reason: String) -> CurriculumPlan.QueueItem? {
        pagesItem(book, pages: book.untouchedInScope, minutes: minutes, goal: goal, reason: reason)
    }

    /// One contiguous run from the front of `pages`, as many pages as `minutes` allows (at least one).
    static func pagesItem(_ book: CurriculumTelemetry.Book, pages: [Int], minutes: Int, goal: String, reason: String) -> CurriculumPlan.QueueItem? {
        let sorted = pages.sorted()
        guard let first = sorted.first else { return nil }
        let pace = book.minutesPerPage ?? defaultMinutesPerPage
        let count = max(1, Int(Double(minutes) / max(1, pace)))
        var last = first
        for page in sorted.dropFirst() {
            guard page == last + 1, page - first + 1 <= count else { break }
            last = page
        }
        let pageCount = last - first + 1
        let target = max(5, min(minutes, Int((Double(pageCount) * pace).rounded())))
        return CurriculumPlan.QueueItem(id: "",
                                        kind: .pages,
                                        bookID: book.bookID,
                                        startIndex: first,
                                        endIndex: last,
                                        numberLabel: nil,
                                        targetMinutes: target,
                                        goal: goal,
                                        reason: reason)
    }

    /// All pages touched already: re-solve the weakest unit's first pages.
    static func weakSegmentItem(_ book: CurriculumTelemetry.Book, minutes: Int) -> CurriculumPlan.QueueItem? {
        guard let weak = weakestSegments(book).first else { return nil }
        let pages = Array(weak.range)
        return pagesItem(book, pages: pages, minutes: minutes,
                         goal: "다시 풀어 노힌트 정답률 80% 이상",
                         reason: "범위는 다 풀었지만 \(Self.short(weak.name)) 최근 정답률이 \(weak.latest.rateText)입니다.")
    }

    static func short(_ text: String, limit: Int = 24) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}
