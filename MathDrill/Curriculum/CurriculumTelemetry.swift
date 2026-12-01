import Foundation
import SwiftData

/// Measured study state for the curriculum (v1.1): everything comes from SwiftData, nothing is self-reported.
/// Built on the main actor (the existing services' pattern) only when a plan or the local queue is computed,
/// never from a view's `body`. `promptText()` is the compact Korean text the planner model reads.
struct CurriculumTelemetry {
    struct Counts {
        var total = 0
        var correct = 0

        var rateText: String {
            guard total > 0 else { return "–" }
            return "\(Int((Double(correct) / Double(total) * 100).rounded()))%"
        }

        var rate: Double? { total > 0 ? Double(correct) / Double(total) : nil }
    }

    struct Segment {
        let name: String
        /// 0-based PDF pages.
        let range: ClosedRange<Int>
        let inScope: Bool
        var inkPages = 0
        var problems = 0
        var firstTry = Counts()
        var latest = Counts()
        var noHintCorrect = 0
        var solveSecondsSum = 0.0
        var solveSamples = 0
        var stallSecondsSum = 0.0
        var overtime = 0
        var noKey = 0
        var review = Counts()
        var variants = Counts()
        /// Variants failed (by verdict) whose source problem was last solved correctly: a memorized answer.
        var memorizationSuspects = 0

        var hasActivity: Bool { inkPages > 0 || problems > 0 || review.total > 0 || variants.total > 0 }
        var averageSolve: Double? { solveSamples > 0 ? solveSecondsSum / Double(solveSamples) : nil }
        var averageStall: Double? { solveSamples > 0 ? stallSecondsSum / Double(solveSamples) : nil }
    }

    struct Book {
        let alias: String
        let bookID: UUID
        let title: String
        let role: BookRole
        let roleIsSet: Bool
        let pageCount: Int
        let hasTOC: Bool
        /// In-scope pages (0-based); nil = the book is outside the exam scope.
        let scopeRanges: [ClosedRange<Int>]?
        let targetSeconds: Double?
        var segments: [Segment] = []
        var inkPages: [Int] = []
        /// In-scope pages without any ink, front first.
        var untouchedInScope: [Int] = []
        /// Measured writing minutes per finished page (ink-based, reading time not included).
        var minutesPerPage: Double?
        var dueReviews = 0
        var variants = Counts()
        var memorizationSuspects = 0
        var gradedProblems = 0

        var inScope: Bool { scopeRanges != nil }
    }

    /// Source problem was right (latest page grading) but its variant was not.
    struct SuspectNote {
        let alias: String
        let pageIndex: Int
        let number: String
        let createdAt: Date
    }

    struct ErrorNote {
        let alias: String
        let pageIndex: Int
        let number: String
        let mark: String
        let isReview: Bool
        let diagnosis: String?
        let errorLine: String?
        let createdAt: Date
    }

    struct ReviewSummary {
        var dueNow = 0
        var overdue = 0
        var upcoming7Days = 0
        var reviewedToday = 0
        var graduated = 0
        var reasons: [ReviewReason: Int] = [:]
    }

    struct Activity {
        var pagesTouchedToday = 0
        var problemsGradedToday = 0
        var problemsGraded7Days = 0
        var activeDays7 = 0
    }

    let now: Date
    let planTitle: String?
    let examDate: Date?
    let dDay: Int?
    var dailyBudgetMinutes: Int
    let notes: String
    let examProfileSummary: String?
    let scopeIsActive: Bool
    var books: [Book]
    var recentErrors: [ErrorNote]
    var review: ReviewSummary
    var activity: Activity
    /// Previous plan (headline + how much of its queue got done), for stability.
    var previousPlanLine: String?
    /// Newest first, at most `suspectLimit`.
    var memorizationSuspects: [SuspectNote] = []
    /// The plan's default daily budget; `dailyBudgetMinutes` is today's budget (the schedule's entry when it has one).
    var baseBudgetMinutes: Int?
    var scheduleNotes: String?
    var dailySchedule: DailySchedule?

    static let defaultBudgetMinutes = 120
    static let recentErrorLimit = 12
    static let suspectLimit = 8
    static let fallbackSegmentPages = 10
    static let scheduleDaysInPrompt = 21
    /// A scheduled 0-minute day still gets a token queue rather than none.
    static let minimumDayBudget = 10

    var todayKey: String { DayKey.string(from: now) }

    var todaySchedule: DailySchedule.Day? {
        dailySchedule?.day(forKey: todayKey)
    }

    /// Today's budget: the schedule's entry for today, else the plan's default.
    static func effectiveBudget(base: Int, schedule: DailySchedule?, now: Date) -> Int {
        guard let day = schedule?.day(forKey: DayKey.string(from: now)) else { return base }
        return max(minimumDayBudget, day.budgetMinutes)
    }

    var aliasMap: [String: UUID] {
        Dictionary(books.map { ($0.alias.uppercased(), $0.bookID) }, uniquingKeysWith: { first, _ in first })
    }

    func book(_ id: UUID) -> Book? {
        books.first { $0.bookID == id }
    }

    // MARK: - Build

    @MainActor
    static func build(context: ModelContext, plan: ExamPlan?, now: Date = Date()) -> CurriculumTelemetry {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let weekAgo = calendar.date(byAdding: .day, value: -6, to: today) ?? today

        let allBooks = (try? context.fetch(FetchDescriptor<StudyBook>(sortBy: [SortDescriptor(\StudyBook.createdAt)]))) ?? []
        let works = (try? context.fetch(FetchDescriptor<PageWork>())) ?? []
        let results = (try? context.fetch(FetchDescriptor<PageProblemResult>(
            predicate: #Predicate<PageProblemResult> { result in result.attempted == true }))) ?? []
        let reviewItems = (try? context.fetch(FetchDescriptor<ReviewItem>())) ?? []
        let variants = (try? context.fetch(FetchDescriptor<VariantAttempt>())) ?? []

        let scope = plan?.scope ?? ExamScope()
        let scopeIsActive = !scope.books.isEmpty

        // Aliases: in-scope books first (honeypot → drill → past exam → reference), then the rest.
        func priority(_ book: StudyBook) -> Int {
            let inScope = !scopeIsActive || scope.contains(book.id)
            let rolePart: Int
            switch book.effectiveRole {
            case .honeypot: rolePart = 0
            case .drill: rolePart = 1
            case .pastExam: rolePart = 2
            case .reference: rolePart = 3
            }
            return (inScope ? 0 : 10) + rolePart
        }
        let ordered = allBooks.enumerated()
            .sorted { lhs, rhs in
                let a = priority(lhs.element), b = priority(rhs.element)
                return a != b ? a < b : lhs.offset < rhs.offset
            }
            .map { $0.element }

        let worksByBook = Dictionary(grouping: works, by: { $0.bookID })
        let resultsByBook = Dictionary(grouping: results, by: { $0.bookID })
        let variantsByBook = Dictionary(grouping: variants, by: { $0.bookID })

        // Due reviews: one per problem, like the review tab.
        var seenDue = Set<String>()
        var dueByBook: [UUID: Int] = [:]
        var review = ReviewSummary()
        let weekAhead = calendar.date(byAdding: .day, value: 7, to: today) ?? now
        for item in reviewItems.sorted(by: { $0.createdAt < $1.createdAt }) {
            if item.isGraduated {
                review.graduated += 1
                continue
            }
            if let reviewed = item.lastReviewedAt, reviewed >= today {
                review.reviewedToday += 1
            }
            guard item.isPageBased, let bookID = item.bookID else { continue }
            if item.dueAt <= now {
                guard seenDue.insert(item.problemKey ?? item.id.uuidString).inserted else { continue }
                review.dueNow += 1
                if item.dueAt < today { review.overdue += 1 }
                review.reasons[item.reason, default: 0] += 1
                dueByBook[bookID, default: 0] += 1
            } else if item.dueAt < weekAhead {
                review.upcoming7Days += 1
            }
        }

        var telemetryBooks: [CurriculumTelemetry.Book] = []
        var errors: [ErrorNote] = []
        var suspects: [SuspectNote] = []
        var activity = Activity()
        var activeDays = Set<Date>()

        for (offset, studyBook) in ordered.enumerated() {
            let alias = "B\(offset + 1)"
            let pageCount = max(0, studyBook.pageCount)
            let scopeRanges: [ClosedRange<Int>]? = scopeIsActive
                ? scope.ranges(for: studyBook)
                : (pageCount > 0 ? [0...(pageCount - 1)] : [])
            var book = CurriculumTelemetry.Book(alias: alias,
                                                bookID: studyBook.id,
                                                title: studyBook.title,
                                                role: studyBook.effectiveRole,
                                                roleIsSet: studyBook.role != nil,
                                                pageCount: pageCount,
                                                hasTOC: !(studyBook.toc?.units.isEmpty ?? true),
                                                scopeRanges: scopeRanges,
                                                targetSeconds: studyBook.targetSecondsPerProblem)
            let inScopePages = Set((scopeRanges ?? []).flatMap { Array($0) })

            // Segments: TOC units, else fixed-size page chunks.
            var segments: [Segment] = []
            if let toc = studyBook.toc, !toc.units.isEmpty, pageCount > 0 {
                for unit in toc.resolved(pageCount: pageCount) {
                    let inScope = unit.range.contains { inScopePages.contains($0) }
                    segments.append(Segment(name: unit.title, range: unit.range, inScope: inScope))
                }
            } else if pageCount > 0 {
                var start = 0
                while start < pageCount {
                    let end = min(pageCount - 1, start + fallbackSegmentPages - 1)
                    let range = start...end
                    let inScope = range.contains { inScopePages.contains($0) }
                    segments.append(Segment(name: "p.\(start + 1)–\(end + 1)", range: range, inScope: inScope))
                    start = end + 1
                }
            }
            func segmentIndex(_ page: Int) -> Int? {
                segments.firstIndex { $0.range.contains(page) }
            }

            // Pages.
            let bookWorks = worksByBook[studyBook.id] ?? []
            var inked = Set<Int>()
            var paceSamples: [Double] = []
            for work in bookWorks {
                if work.strokeCount > 0 || work.completedAt != nil {
                    inked.insert(work.pageIndex)
                }
                if let last = work.lastStrokeAt {
                    if last >= today { activity.pagesTouchedToday += 1 }
                    if last >= weekAgo { activeDays.insert(calendar.startOfDay(for: last)) }
                }
                let seconds = work.writingSeconds + work.stallSeconds
                if work.completedAt != nil, seconds >= 60 {
                    paceSamples.append(seconds / 60)
                }
            }
            for page in inked {
                if let index = segmentIndex(page) { segments[index].inkPages += 1 }
            }
            book.inkPages = inked.sorted()
            book.untouchedInScope = inScopePages.subtracting(inked).sorted()
            if paceSamples.count >= 2 {
                let sorted = paceSamples.sorted()
                book.minutesPerPage = sorted[sorted.count / 2]
            }

            // Problems: first and latest whole-page attempt per problem, review attempts apart.
            let byKey = Dictionary(grouping: resultsByBook[studyBook.id] ?? [], by: { $0.problemKey })
            var latestCorrectKeys = Set<String>()
            for (key, attempts) in byKey {
                let sorted = attempts.sorted { $0.createdAt < $1.createdAt }
                var pageAttempts: [(PageProblemResult, PageVerdict)] = []
                for attempt in sorted {
                    guard let verdict = attempt.displayVerdict, Self.isJudged(verdict) else { continue }
                    if attempt.createdAt >= today { activity.problemsGradedToday += 1 }
                    if attempt.createdAt >= weekAgo {
                        activity.problemsGraded7Days += 1
                        activeDays.insert(calendar.startOfDay(for: attempt.createdAt))
                    }
                    let isReview = attempt.grading?.pipeline == .review
                    if isReview {
                        if let index = segmentIndex(attempt.pageIndex) {
                            segments[index].review.total += 1
                            if verdict == .correct { segments[index].review.correct += 1 }
                        }
                    } else {
                        pageAttempts.append((attempt, verdict))
                    }
                    if verdict != .correct {
                        errors.append(ErrorNote(alias: alias,
                                                pageIndex: attempt.pageIndex,
                                                number: attempt.numberLabel,
                                                mark: verdict.mark,
                                                isReview: isReview,
                                                diagnosis: attempt.diagnosis,
                                                errorLine: attempt.errorLine,
                                                createdAt: attempt.createdAt))
                    }
                }
                guard let first = pageAttempts.first, let latest = pageAttempts.last,
                      let index = segmentIndex(latest.0.pageIndex) else { continue }
                book.gradedProblems += 1
                segments[index].problems += 1
                segments[index].firstTry.total += 1
                if first.1 == .correct { segments[index].firstTry.correct += 1 }
                segments[index].latest.total += 1
                let result = latest.0
                if latest.1 == .correct {
                    latestCorrectKeys.insert(key)
                    segments[index].latest.correct += 1
                    if result.hintsUsed == 0 { segments[index].noHintCorrect += 1 }
                }
                if result.tier == .tutorNoKey { segments[index].noKey += 1 }
                if result.solveSeconds > 0 {
                    segments[index].solveSecondsSum += result.solveSeconds
                    segments[index].stallSecondsSum += result.stallSeconds
                    segments[index].solveSamples += 1
                    // Re-judged against the book's current target (stored `isOvertime` used the old one).
                    let limit = AppPreferences.overtimeLimitSeconds(isMultiStep: result.kind == .essay,
                                                                    bookTarget: studyBook.targetSecondsPerProblem)
                    if result.solveSeconds > limit { segments[index].overtime += 1 }
                }
            }

            // Variant tests.
            for attempt in variantsByBook[studyBook.id] ?? [] where attempt.status == .graded {
                let passed = attempt.passed == true
                book.variants.total += 1
                if passed { book.variants.correct += 1 }
                if let index = segmentIndex(attempt.pageIndex) {
                    segments[index].variants.total += 1
                    if passed { segments[index].variants.correct += 1 }
                }
                if let verdict = attempt.effectiveVerdict, verdict != .correct,
                   latestCorrectKeys.contains(attempt.sourceProblemKey) {
                    book.memorizationSuspects += 1
                    if let index = segmentIndex(attempt.pageIndex) { segments[index].memorizationSuspects += 1 }
                    suspects.append(SuspectNote(alias: alias, pageIndex: attempt.pageIndex,
                                                number: attempt.sourceNumberLabel,
                                                createdAt: attempt.gradedAt ?? attempt.createdAt))
                }
            }

            book.dueReviews = dueByBook[studyBook.id] ?? 0
            book.segments = segments
            telemetryBooks.append(book)
        }
        activity.activeDays7 = activeDays.count

        errors.sort { $0.createdAt > $1.createdAt }

        let profileSummary = plan?.examProfileSummary.flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.joinedProfiles(allBooks)
        let baseBudget = plan?.dailyBudgetMinutes ?? defaultBudgetMinutes
        let schedule = plan?.dailySchedule

        var telemetry = CurriculumTelemetry(now: now,
                                            planTitle: plan?.title,
                                            examDate: plan?.examDate,
                                            dDay: plan.map { $0.dDay(from: now) },
                                            dailyBudgetMinutes: Self.effectiveBudget(base: baseBudget, schedule: schedule, now: now),
                                            notes: plan?.notes ?? "",
                                            examProfileSummary: profileSummary,
                                            scopeIsActive: scopeIsActive,
                                            books: telemetryBooks,
                                            recentErrors: Array(errors.prefix(recentErrorLimit)),
                                            review: review,
                                            activity: activity,
                                            previousPlanLine: nil)
        telemetry.memorizationSuspects = Array(suspects.sorted { $0.createdAt > $1.createdAt }.prefix(suspectLimit))
        telemetry.baseBudgetMinutes = baseBudget
        telemetry.scheduleNotes = plan?.scheduleNotes.flatMap { $0.isEmpty ? nil : $0 }
        telemetry.dailySchedule = schedule
        if let previous = plan?.latestPlan {
            let day = calendar.startOfDay(for: previous.createdAt)
            let progress = previous.todayQueue.map {
                CurriculumProgress.evaluate($0, dayStart: day, now: now, context: context)
            }
            let done = progress.filter { $0.isDone }.count
            telemetry.previousPlanLine = "\(previous.createdAt.formatted(.dateTime.month().day())) 계획(\(previous.isAI ? "AI" : "기본")): "
                + "\(previous.headline) · 큐 \(previous.todayQueue.count)개 중 \(done)개 완료"
        }
        return telemetry
    }

    static func isJudged(_ verdict: PageVerdict) -> Bool {
        switch verdict {
        case .correct, .partial, .wrong, .unfinished: return true
        case .unattempted, .pending: return false
        }
    }

    /// Past-exam books' own summaries, used until the plan stores a combined one.
    @MainActor
    private static func joinedProfiles(_ books: [StudyBook]) -> String? {
        let parts = books.compactMap { book -> String? in
            guard book.effectiveRole == .pastExam,
                  let summary = book.examProfile?.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !summary.isEmpty else { return nil }
            return "[\(book.title)] \(summary)"
        }
        guard !parts.isEmpty else { return nil }
        let joined = parts.joined(separator: "\n")
        return joined.count > 1200 ? String(joined.prefix(1200)) + "…" : joined
    }

    // MARK: - Prompt text

    func promptText() -> String {
        var lines: [String] = []
        let dateText = now.formatted(.dateTime.year().month().day().weekday())
        lines.append("[오늘] \(dateText)")

        if let planTitle, let examDate, let dDay {
            let dText = dDay > 0 ? "D-\(dDay)" : (dDay == 0 ? "D-Day" : "시험 지남")
            lines.append("[시험] \(planTitle) · \(examDate.formatted(.dateTime.month().day())) · \(dText)")
        } else {
            lines.append("[시험] 계획 없음 (날짜 미정) — 일반 진도 기준으로 짤 것")
        }
        if todaySchedule != nil, let baseBudgetMinutes {
            lines.append("[하루 예산] 오늘 \(dailyBudgetMinutes)분 (날짜별 일정 기준 · 기본 하루 \(baseBudgetMinutes)분)")
        } else {
            lines.append("[하루 예산] \(dailyBudgetMinutes)분")
        }
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            lines.append("[학생 메모] \(Self.clip(trimmedNotes, 600))")
        }
        if let scheduleNotes = scheduleNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !scheduleNotes.isEmpty {
            lines.append("[시간표·제약 메모] \(Self.clip(scheduleNotes, 800))")
        }
        lines.append(contentsOf: scheduleLines())
        if let examProfileSummary {
            lines.append("[학교 기출 경향]\n\(examProfileSummary)")
        }
        lines.append("[시험 범위] " + (scopeIsActive ? "지정됨 (책별 '범위' 표시)" : "지정 안 됨 → 모든 책 전체를 범위로 간주"))

        lines.append("")
        lines.append("[책] 쪽 번호는 앱의 PDF 쪽 번호(p.1 = PDF 첫 쪽). 정답률은 첫 시도/최근 시도, 노힌트 = 힌트 없이 맞힌 비율(최근 기준).")
        for book in books {
            lines.append(contentsOf: bookLines(book))
        }

        lines.append("")
        var reviewLine = "[복습(간격 반복)] 지금 due \(review.dueNow)문제"
        if review.overdue > 0 { reviewLine += " (밀린 것 \(review.overdue))" }
        reviewLine += " · 7일 내 예정 \(review.upcoming7Days) · 오늘 처리 \(review.reviewedToday) · 졸업 \(review.graduated)"
        if !review.reasons.isEmpty {
            let reasons = review.reasons.sorted { $0.value > $1.value }
                .map { "\($0.key.label) \($0.value)" }
                .joined(separator: ", ")
            reviewLine += " · 사유: \(reasons)"
        }
        lines.append(reviewLine)
        let dueBooks = books.filter { $0.dueReviews > 0 }.map { "\($0.alias) \($0.dueReviews)" }
        if !dueBooks.isEmpty {
            lines.append("  책별 due: \(dueBooks.joined(separator: ", "))")
        }

        lines.append("[활동] 오늘 손댄 쪽 \(activity.pagesTouchedToday) · 오늘 채점 문항 \(activity.problemsGradedToday) · "
            + "최근 7일 채점 문항 \(activity.problemsGraded7Days) (공부한 날 \(activity.activeDays7)일)")

        if !memorizationSuspects.isEmpty {
            lines.append("")
            lines.append("[암기 의심 — 원문은 맞혔는데 숫자만 바꾼 변형은 틀림 (최신순)]")
            for note in memorizationSuspects {
                lines.append("- \(note.alias) p.\(note.pageIndex + 1) \(note.number)번 (\(note.createdAt.formatted(.dateTime.month().day())))")
            }
        }

        if !recentErrors.isEmpty {
            lines.append("")
            lines.append("[최근 오답·불완전 (최신순)]")
            for note in recentErrors {
                var line = "- \(note.alias) p.\(note.pageIndex + 1) \(note.number)번 \(note.mark)"
                if note.isReview { line += "(복습)" }
                line += " \(note.createdAt.formatted(.dateTime.month().day()))"
                if let diagnosis = note.diagnosis?.trimmingCharacters(in: .whitespacesAndNewlines), !diagnosis.isEmpty {
                    line += ": " + Self.clip(diagnosis.replacingOccurrences(of: "\n", with: " "), 80)
                }
                if let errorLine = note.errorLine?.trimmingCharacters(in: .whitespacesAndNewlines), !errorLine.isEmpty {
                    line += " | 틀린 줄: " + Self.clip(errorLine.replacingOccurrences(of: "\n", with: " "), 40)
                }
                lines.append(line)
            }
        }

        if let previousPlanLine {
            lines.append("")
            lines.append("[직전 계획] \(previousPlanLine)")
        }
        return lines.joined(separator: "\n")
    }

    /// The agreed date-by-date math schedule from today on (read-only input for the planner).
    func scheduleLines() -> [String] {
        let upcoming = dailySchedule?.days(from: todayKey) ?? []
        guard !upcoming.isEmpty else { return [] }
        var lines = ["[날짜별 수학 일정 — 코치와 정한 것, 읽기 전용 (★ = 오늘)]"]
        for day in upcoming.prefix(Self.scheduleDaysInPrompt) {
            var line = (day.date == todayKey ? "★ " : "- ") + "\(DayKey.label(day.date)) \(day.budgetMinutes)분"
            if !day.label.isEmpty { line += " · \(Self.clip(day.label, 30))" }
            if !day.focus.isEmpty { line += " · \(Self.clip(day.focus, 80))" }
            if !day.tasks.isEmpty {
                line += " · 할 일: " + day.tasks.map { Self.clip($0, 60) }.joined(separator: "; ")
            }
            lines.append(line)
        }
        if upcoming.count > Self.scheduleDaysInPrompt {
            lines.append("  … 외 \(upcoming.count - Self.scheduleDaysInPrompt)일")
        }
        return lines
    }

    private func bookLines(_ book: Book) -> [String] {
        var header = "\(book.alias) 「\(Self.clip(book.title, 40))」 · \(book.role.label)"
        if !book.roleIsSet { header += "(역할 미지정)" }
        header += " · \(book.pageCount)쪽"
        if let target = book.targetSeconds {
            header += " · 목표 문항당 \(ElapsedTimeBadge.format(target))"
        }
        if let pace = book.minutesPerPage {
            header += " · 쪽당 필기 약 \(Int(pace.rounded()))분"
        }
        if !book.hasTOC { header += " · 목차 없음(10쪽 구간)" }

        guard let scopeRanges = book.scopeRanges else {
            // Out-of-scope books: one line unless they have recent work.
            let done = book.inkPages.isEmpty ? "" : " · 푼 쪽 \(PageRanges.label(PageRanges.ranges(of: book.inkPages), limit: 4))"
            return [header + " · 범위 외" + done]
        }

        var lines = [header]
        lines.append("  범위: \(PageRanges.label(scopeRanges, limit: 6)) · 푼 쪽: \(PageRanges.label(PageRanges.ranges(of: book.inkPages), limit: 6))"
            + " · 범위 내 미착수: \(PageRanges.label(PageRanges.ranges(of: book.untouchedInScope), limit: 6)) (\(book.untouchedInScope.count)쪽)")
        if book.variants.total > 0 {
            var variantLine = "  변형 테스트: \(book.variants.correct)/\(book.variants.total) 통과"
            if book.memorizationSuspects > 0 {
                variantLine += " · 암기 의심(원문 O·변형 X) \(book.memorizationSuspects)"
            }
            lines.append(variantLine)
        }
        for segment in book.segments where segment.inScope || segment.hasActivity {
            var line = "  - [\(Self.clip(segment.name, 30))] p.\(segment.range.lowerBound + 1)–\(segment.range.upperBound + 1)"
            if !segment.inScope { line += " (범위 외)" }
            line += " · 손댄 쪽 \(segment.inkPages)/\(segment.range.count)"
            if segment.problems > 0 {
                line += " · 문항 \(segment.problems) · 첫시도 \(segment.firstTry.rateText) · 최근 \(segment.latest.rateText)"
                let noHint = Counts(total: segment.latest.total, correct: segment.noHintCorrect)
                line += " · 노힌트 \(noHint.rateText)"
                if let solve = segment.averageSolve {
                    line += " · 평균 \(ElapsedTimeBadge.format(solve))"
                    if let stall = segment.averageStall, stall >= 1 {
                        line += "(멈춤 \(ElapsedTimeBadge.format(stall)))"
                    }
                }
                if segment.overtime > 0 { line += " · 시간초과 \(segment.overtime)" }
                if segment.noKey > 0 { line += " · 정답표 없이 채점 \(segment.noKey)" }
            }
            if segment.review.total > 0 {
                line += " · 복습 \(segment.review.correct)/\(segment.review.total)"
            }
            if segment.variants.total > 0 {
                line += " · 변형 \(segment.variants.correct)/\(segment.variants.total)"
                if segment.memorizationSuspects > 0 {
                    line += " · 암기 의심 \(segment.memorizationSuspects)"
                }
            }
            lines.append(line)
        }
        return lines
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}

// MARK: - Queue progress (auto-detected completion)

struct QueueProgress: Equatable {
    let isDone: Bool
    let label: String
}

/// Whether a queue item is done, read from page work / review / variant records since `dayStart`.
/// Replanning mid-day keeps what was already done because everything counts from local midnight.
enum CurriculumProgress {
    @MainActor
    static func evaluate(_ item: CurriculumPlan.QueueItem, dayStart: Date, now: Date, context: ModelContext) -> QueueProgress {
        switch item.kind {
        case .pages:
            guard let bookID = item.bookID, let range = item.pageRange else {
                return QueueProgress(isDone: false, label: "")
            }
            let id = bookID
            let works = (try? context.fetch(FetchDescriptor<PageWork>(
                predicate: #Predicate<PageWork> { work in work.bookID == id }))) ?? []
            let done = works.filter { work in
                guard range.contains(work.pageIndex) else { return false }
                return (work.completedAt ?? .distantPast) >= dayStart || (work.lastGradedAt ?? .distantPast) >= dayStart
            }
            let count = Set(done.map { $0.pageIndex }).count
            return QueueProgress(isDone: count >= range.count, label: "\(count)/\(range.count)쪽")

        case .review:
            let items = (try? context.fetch(FetchDescriptor<ReviewItem>(
                predicate: #Predicate<ReviewItem> { item in item.isGraduated == false }))) ?? []
            var seen = Set<String>()
            let due = items
                .filter { $0.isPageBased && $0.dueAt <= now && (item.bookID == nil || $0.bookID == item.bookID) }
                .sorted { $0.createdAt < $1.createdAt }
                .filter { seen.insert($0.problemKey ?? $0.id.uuidString).inserted }
            return QueueProgress(isDone: due.isEmpty, label: due.isEmpty ? "복습 끝" : "남은 \(due.count)문제")

        case .variant:
            guard let bookID = item.bookID else { return QueueProgress(isDone: false, label: "") }
            let attempts = VariantStore.attempts(bookID: bookID, in: context).filter { attempt in
                guard attempt.status == .graded, (attempt.gradedAt ?? .distantPast) >= dayStart else { return false }
                if let range = item.pageRange, !range.contains(attempt.pageIndex) { return false }
                return true
            }
            let passed = attempts.filter { $0.passed == true }.count
            return QueueProgress(isDone: passed > 0, label: attempts.isEmpty ? "" : "통과 \(passed)/\(attempts.count)")
        }
    }

    /// The first due review (oldest per problem) for the queue's review item.
    @MainActor
    static func firstDueReview(bookID: UUID?, now: Date, context: ModelContext) -> ReviewItem? {
        let items = (try? context.fetch(FetchDescriptor<ReviewItem>(
            predicate: #Predicate<ReviewItem> { item in item.isGraduated == false },
            sortBy: [SortDescriptor(\ReviewItem.dueAt)]))) ?? []
        return items.first { $0.isPageBased && $0.dueAt <= now && (bookID == nil || $0.bookID == bookID) }
    }
}
