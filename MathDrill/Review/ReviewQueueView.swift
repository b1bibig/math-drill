import SwiftUI
import SwiftData
import PencilKit

extension ReviewReason {
    var label: String {
        switch self {
        case .wrong: return "오답"
        case .partial: return "부분 정답"
        case .uneasy: return "찝찝 △"
        case .overtime: return "시간초과"
        case .unfinished: return "미완성"
        case .hinted: return "힌트 사용"
        }
    }

    var tint: Color {
        switch self {
        case .wrong: return .red
        case .partial: return .orange
        case .uneasy: return .yellow
        case .overtime: return .purple
        case .unfinished: return .pink
        case .hinted: return .teal
        }
    }
}

/// Kept outside the view so the `@Query` default value doesn't touch main-actor state.
enum ReviewQueries {
    static let recentLimit = 30

    /// A little more than shown: retried problems collapse to their newest result.
    static var recentResults: FetchDescriptor<PageProblemResult> {
        var descriptor = FetchDescriptor<PageProblemResult>(
            predicate: #Predicate<PageProblemResult> { result in result.attempted == true },
            sortBy: [SortDescriptor(\PageProblemResult.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = recentLimit * 2
        return descriptor
    }
}

/// Today's due page reviews (each opens its PDF page in review mode), upcoming and graduated counts,
/// and the most recent page grading results with retry for failures.
struct ReviewQueueView: View {
    @Query(sort: \ReviewItem.dueAt) private var items: [ReviewItem]
    @Query private var books: [StudyBook]
    @Query(ReviewQueries.recentResults) private var recentResults: [PageProblemResult]

    @Environment(\.modelContext) private var modelContext
    @State private var now = Date()

    private var center: PageGradingCenter { PageGradingCenter.shared }

    private var booksByID: [UUID: StudyBook] {
        Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var activeItems: [ReviewItem] {
        items.filter { !$0.isGraduated && $0.isPageBased }
    }

    /// One entry per problem (the oldest active item wins, like `ReviewScheduler.activeItem`).
    private var dueItems: [ReviewItem] {
        var seen = Set<String>()
        return activeItems
            .filter { $0.dueAt <= now }
            .sorted { $0.createdAt < $1.createdAt }
            .filter { item in seen.insert(item.problemKey ?? item.id.uuidString).inserted }
            .sorted { $0.dueAt < $1.dueAt }
    }

    private var upcomingItems: [ReviewItem] {
        activeItems.filter { $0.dueAt > now }
    }

    private var graduatedCount: Int {
        items.filter { $0.isGraduated }.count
    }

    /// v0.x items whose cropped problem has no book any more: kept as data, cannot open a page.
    private var orphanCount: Int {
        items.filter { !$0.isGraduated && !$0.isPageBased }.count
    }

    private var shownResults: [PageProblemResult] {
        var seen = Set<String>()
        let unique = recentResults.filter { seen.insert($0.problemKey).inserted }
        return Array(unique.prefix(ReviewQueries.recentLimit))
    }

    var body: some View {
        let books = booksByID
        let due = dueItems
        List {
            Section {
                if due.isEmpty {
                    Text("오늘 복습할 문제가 없습니다.")
                        .foregroundStyle(.secondary)
                } else {
                    if let first = due.first, let book = books[first.bookID ?? UUID()] {
                        NavigationLink {
                            PDFWorkbookView(book: book, mode: .review(first))
                        } label: {
                            Label("복습 시작 (\(due.count)문제)", systemImage: "play.circle.fill")
                                .font(.headline)
                        }
                    }
                    ForEach(due) { item in
                        reviewRow(item, book: item.bookID.flatMap { books[$0] })
                    }
                }
            } header: {
                Text("오늘 복습")
            } footer: {
                Text("탭하면 그 PDF 페이지가 복습 모드로 열립니다. 원래 필기는 숨기고 빈 레이어에 다시 풀어 그 번호만 채점해요. 맞히면(△ 없이) 1일 → 3일 → 7일 → 졸업, 틀리면 1일로 돌아갑니다.")
            }

            Section("예정 (\(upcomingItems.count))") {
                ForEach(upcomingItems) { item in
                    reviewRow(item, book: item.bookID.flatMap { books[$0] })
                }
                LabeledContent("졸업", value: "\(graduatedCount)문제")
                if orphanCount > 0 {
                    LabeledContent("열 수 없는 이전 항목", value: "\(orphanCount)개")
                }
            }

            recentSection(books: books)
        }
        .navigationTitle("복습")
        .onAppear { now = Date() }
        .refreshable { now = Date() }
    }

    @ViewBuilder
    private func reviewRow(_ item: ReviewItem, book: StudyBook?) -> some View {
        if let book {
            NavigationLink {
                PDFWorkbookView(book: book, mode: .review(item))
            } label: {
                ReviewItemRow(item: item, bookTitle: book.title, now: now)
            }
        } else {
            ReviewItemRow(item: item, bookTitle: nil, now: now)
        }
    }

    // MARK: - Recent gradings

    @ViewBuilder
    private func recentSection(books: [UUID: StudyBook]) -> some View {
        Section {
            let running = center.stages.count
            if running > 0 {
                Label("채점 중 \(running)페이지", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
            }
            ForEach(center.failures.keys.sorted(), id: \.self) { pageKey in
                failureRow(pageKey: pageKey, message: center.failures[pageKey] ?? "", books: books)
            }
            let results = shownResults
            if results.isEmpty && running == 0 && center.failures.isEmpty {
                Text("아직 채점한 풀이가 없습니다.")
                    .foregroundStyle(.secondary)
            }
            ForEach(results) { result in
                resultRow(result, book: books[result.bookID])
            }
        } header: {
            Text("최근 채점")
        } footer: {
            Text("최근 \(ReviewQueries.recentLimit)문항 · 같은 문항은 가장 최근 결과만 보여요.")
        }
    }

    @ViewBuilder
    private func resultRow(_ result: PageProblemResult, book: StudyBook?) -> some View {
        let pageKey = PageWork.key(bookID: result.bookID, pageIndex: result.pageIndex)
        if result.isPending && !center.isGrading(pageKey: pageKey) {
            HStack {
                RecentResultRow(result: result, bookTitle: book?.title, failed: true)
                Button("다시 시도") { retry(result) }
                    .buttonStyle(.bordered)
                    .disabled(book == nil)
            }
        } else if let book {
            NavigationLink {
                PDFWorkbookView(book: book, startPageIndex: result.pageIndex)
            } label: {
                RecentResultRow(result: result, bookTitle: book.title, failed: false)
            }
        } else {
            RecentResultRow(result: result, bookTitle: nil, failed: false)
        }
    }

    private func failureRow(pageKey: String, message: String, books: [UUID: StudyBook]) -> some View {
        let location = Self.parse(pageKey: pageKey)
        let book = location.flatMap { books[$0.bookID] }
        let title = book.map { "\($0.title) · p.\((location?.pageIndex ?? 0) + 1)" } ?? "삭제된 책"
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
            Spacer()
            Button("다시 채점") { retryPage(pageKey: pageKey) }
                .buttonStyle(.bordered)
                .disabled(book == nil)
            Button(role: .destructive) {
                center.dismissFailure(pageKey: pageKey)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
    }

    // MARK: - Retry

    private static func parse(pageKey: String) -> (bookID: UUID, pageIndex: Int)? {
        let parts = pageKey.split(separator: "#")
        guard parts.count == 2, let bookID = UUID(uuidString: String(parts[0])), let index = Int(parts[1]) else { return nil }
        return (bookID, index)
    }

    /// Re-grades a whole page from its current ink (a failed whole-page run).
    private func retryPage(pageKey: String) {
        guard let location = Self.parse(pageKey: pageKey),
              let book = booksByID[location.bookID],
              let work = PageWorkStore.fetch(bookID: location.bookID, pageIndex: location.pageIndex, context: modelContext)
        else { return }
        let drawing = DrawingStore.shared.load(relativePath: work.drawingRelativePath
                                               ?? PageWork.drawingPath(bookID: book.id, pageIndex: work.pageIndex))
        center.grade(PageGradingJob(book: book, pageWork: work, drawing: drawing, scope: .page, hintsSince: nil),
                     context: modelContext)
    }

    /// A problem left "분석 중" by a failed ③: page results re-grade the page's current ink (finished problems are
    /// reused); review results re-grade the exact ink of that review attempt.
    private func retry(_ result: PageProblemResult) {
        guard let book = booksByID[result.bookID] else { return }
        let work = result.grading?.pageWork
            ?? PageWorkStore.fetch(bookID: result.bookID, pageIndex: result.pageIndex, context: modelContext)
        guard let work else { return }

        if result.grading?.pipeline == .review {
            let snapshot = result.grading?.snapshotDrawingRelativePath.flatMap { FileStore.read($0) }
                .flatMap { try? PKDrawing(data: $0) }
            let layer = ReviewScheduler.activeItem(problemKey: result.problemKey, in: modelContext)?
                .reviewDrawingRelativePath
                .map { DrawingStore.shared.load(relativePath: $0) }
            guard let drawing = snapshot ?? layer else { return }
            // Hints opened before this attempt's first stroke belong to earlier rounds.
            let since = drawing.strokes.map { $0.path.creationDate }.min()
            center.grade(PageGradingJob(book: book, pageWork: work, drawing: drawing,
                                        scope: .review(numbers: [result.numberLabel]), hintsSince: since),
                         context: modelContext)
        } else {
            let drawing = DrawingStore.shared.load(relativePath: work.drawingRelativePath
                                                   ?? PageWork.drawingPath(bookID: book.id, pageIndex: work.pageIndex))
            center.grade(PageGradingJob(book: book, pageWork: work, drawing: drawing, scope: .page, hintsSince: nil),
                         context: modelContext)
        }
    }
}

private struct ReviewItemRow: View {
    let item: ReviewItem
    let bookTitle: String?
    let now: Date

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("p.\((item.pageIndex ?? 0) + 1) · \(item.numberLabel ?? "?")번")
                    .font(.body)
                Text(bookTitle ?? "삭제된 책")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let snippet = item.diagnosisSnippet {
                    Text(snippet)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            TagLabel(text: item.reason.label, color: item.reason.tint)
            Text(stageText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var stageText: String {
        let intervals = ReviewItem.intervalsInDays
        let days = intervals[min(max(item.stage, 0), intervals.count - 1)]
        if item.dueAt <= now {
            return "\(days)일 간격"
        }
        return "\(days)일 간격 · " + item.dueAt.formatted(.dateTime.month().day())
    }
}

private struct RecentResultRow: View {
    let result: PageProblemResult
    let bookTitle: String?
    let failed: Bool

    var body: some View {
        let verdict = result.displayVerdict ?? .pending
        HStack(spacing: 10) {
            Text(failed ? "!" : verdict.mark)
                .font(.headline.weight(.heavy))
                .foregroundStyle(failed ? Color.red : verdict.tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.displayTitle)
                Text("\(bookTitle ?? "삭제된 책") · \(result.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if failed {
                    Text("분석 실패 · 다시 시도")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            Spacer()
            if result.grading?.pipeline == .review {
                TagLabel(text: "복습", color: .teal)
            }
            if result.answerKeySuspect {
                TagLabel(text: "⚠ 정답표", color: .orange)
            }
            if result.isOvertime {
                TagLabel(text: "시간초과", color: .red)
            }
            Text(ElapsedTimeBadge.format(result.solveSeconds))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
