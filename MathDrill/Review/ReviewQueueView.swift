import SwiftUI
import SwiftData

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
    static var recentGraded: FetchDescriptor<AttemptRecord> {
        var descriptor = FetchDescriptor<AttemptRecord>(
            predicate: #Predicate<AttemptRecord> { attempt in attempt.gradedAt != nil },
            sortBy: [SortDescriptor(\AttemptRecord.openedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 30
        return descriptor
    }
}

/// Today's due reviews, upcoming and graduated counts, and recent grading results.
struct ReviewQueueView: View {
    @Query(sort: \ReviewItem.dueAt) private var items: [ReviewItem]
    @Query(ReviewQueries.recentGraded) private var recentGraded: [AttemptRecord]

    @Environment(\.modelContext) private var modelContext
    @State private var now = Date()

    private var center: GradingCenter { GradingCenter.shared }

    private var activeItems: [ReviewItem] {
        items.filter { !$0.isGraduated && $0.problem != nil }
    }

    private var dueItems: [ReviewItem] {
        var seen = Set<UUID>()
        return activeItems.filter { item in
            guard item.dueAt <= now, let problem = item.problem else { return false }
            return seen.insert(problem.id).inserted
        }
    }

    private var upcomingItems: [ReviewItem] {
        activeItems.filter { $0.dueAt > now }
    }

    private var graduatedCount: Int {
        items.filter { $0.isGraduated }.count
    }

    var body: some View {
        let due = dueItems
        let dueProblems = due.compactMap { $0.problem }
        List {
            Section {
                if let first = dueProblems.first {
                    NavigationLink {
                        SolveView(problems: dueProblems, startProblemID: first.id)
                    } label: {
                        Label("복습 시작 (\(dueProblems.count)문제)", systemImage: "play.circle.fill")
                            .font(.headline)
                    }
                    ForEach(due) { item in
                        if let problem = item.problem {
                            NavigationLink {
                                SolveView(problems: dueProblems, startProblemID: problem.id)
                            } label: {
                                ReviewItemRow(item: item, now: now)
                            }
                        }
                    }
                } else {
                    Text("오늘 복습할 문제가 없습니다.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("오늘 복습")
            } footer: {
                Text("기준 시간 안에 정답(△ 없이)이면 1일 → 3일 → 7일 → 졸업, 틀리면 1일로 돌아갑니다.")
            }

            Section("예정 (\(upcomingItems.count))") {
                ForEach(upcomingItems) { item in
                    ReviewItemRow(item: item, now: now)
                }
                LabeledContent("졸업", value: "\(graduatedCount)문제")
            }

            gradingSection
        }
        .navigationTitle("복습")
        .onAppear { now = Date() }
        .refreshable { now = Date() }
    }

    @ViewBuilder
    private var gradingSection: some View {
        Section("최근 채점") {
            if !center.inFlight.isEmpty {
                Label("채점 중 \(center.inFlight.count)건", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
            }
            ForEach(center.failures) { failure in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failure.attempt.problem?.displayTitle ?? "문제")
                        Text(failure.message)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("다시 채점") {
                        center.retry(failure, context: modelContext)
                    }
                    .buttonStyle(.bordered)
                    Button(role: .destructive) {
                        center.dismissFailure(failure)
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                }
            }
            if recentGraded.isEmpty && center.inFlight.isEmpty && center.failures.isEmpty {
                Text("아직 채점한 풀이가 없습니다.")
                    .foregroundStyle(.secondary)
            }
            ForEach(recentGraded) { attempt in
                NavigationLink {
                    GradingResultView(attempt: attempt)
                } label: {
                    GradedAttemptRow(attempt: attempt)
                }
            }
        }
    }
}

private struct ReviewItemRow: View {
    let item: ReviewItem
    let now: Date

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.problem?.displayTitle ?? "삭제된 문제")
                    .font(.body)
                if let title = item.problem?.book?.title {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

private struct GradedAttemptRow: View {
    let attempt: AttemptRecord

    var body: some View {
        HStack(spacing: 10) {
            if let verdict = attempt.verdict {
                Image(systemName: verdict.symbol)
                    .foregroundStyle(verdict.tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(attempt.problem?.displayTitle ?? "삭제된 문제")
                Text(attempt.openedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if attempt.isOvertime {
                TagLabel(text: "시간초과", color: .red)
            }
            Text(ElapsedTimeBadge.format(attempt.totalWorkSeconds))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
