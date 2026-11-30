import Foundation
import Observation
import SwiftData

/// Runs page gradings independently of any screen (leaving the page or taking a break doesn't stop them).
/// At most one grading per page at a time; Opus re-diagnosis runs per problem.
@MainActor
@Observable
final class PageGradingCenter {
    static let shared = PageGradingCenter()

    enum Stage: Equatable {
        case extracting
        case tutoring(Int)
        case wholePage

        var label: String {
            switch self {
            case .extracting: return "① 답 읽는 중…"
            case .tutoring(let count): return "③ \(count)문항 분석 중…"
            case .wholePage: return "정답표 없이 페이지 채점 중…"
            }
        }
    }

    struct CallTally: Equatable {
        var extract = 0
        var tutor = 0
        var deep = 0

        var total: Int { extract + tutor + deep }

        var text: String {
            var parts: [String] = []
            if extract > 0 { parts.append("추출 \(extract)") }
            if tutor > 0 { parts.append("채점 \(tutor)") }
            if deep > 0 { parts.append("정밀 \(deep)") }
            return parts.isEmpty ? "호출 없음" : "호출 " + parts.joined(separator: " · ")
        }
    }

    /// Keyed by `PageWork.pageKey`.
    private(set) var stages: [String: Stage] = [:]
    private(set) var failures: [String: String] = [:]
    /// `PageProblemResult.id`s with an Opus re-diagnosis in flight.
    private(set) var deepInFlight: Set<UUID> = []
    private(set) var deepFailures: [UUID: String] = [:]
    /// Calls made this session per `PageGrading.id`.
    private(set) var calls: [UUID: CallTally] = [:]
    /// Bumped whenever a grading finishes.
    private(set) var completedCount = 0
    /// Bumped on every intermediate save so open panels refresh progressively.
    private(set) var revision = 0

    func isGrading(pageKey: String) -> Bool {
        stages[pageKey] != nil
    }

    func stage(for pageKey: String) -> Stage? {
        stages[pageKey]
    }

    func failure(for pageKey: String) -> String? {
        failures[pageKey]
    }

    func dismissFailure(pageKey: String) {
        failures[pageKey] = nil
    }

    func tally(for gradingID: UUID) -> CallTally {
        calls[gradingID] ?? CallTally()
    }

    func grade(_ job: PageGradingJob, context: ModelContext, onFinished: (() -> Void)? = nil) {
        let key = job.pageWork.pageKey
        guard stages[key] == nil else { return }
        failures[key] = nil
        stages[key] = .extracting
        Task {
            do {
                try await PageGradingService.run(job, context: context, center: self)
                onFinished?()
            } catch {
                failures[key] = error.localizedDescription
            }
            stages[key] = nil
            completedCount += 1
            revision += 1
        }
    }

    func deepRegrade(_ result: PageProblemResult, book: StudyBook, context: ModelContext) {
        let id = result.id
        guard !deepInFlight.contains(id) else { return }
        deepFailures[id] = nil
        deepInFlight.insert(id)
        Task {
            do {
                try await PageGradingService.deepRegrade(result, book: book, context: context, center: self)
            } catch {
                deepFailures[id] = error.localizedDescription
            }
            deepInFlight.remove(id)
            revision += 1
        }
    }

    func dismissDeepFailure(_ resultID: UUID) {
        deepFailures[resultID] = nil
    }

    // MARK: - Service hooks

    func setStage(_ stage: Stage, pageKey: String) {
        stages[pageKey] = stage
    }

    func didSave() {
        revision += 1
    }

    func countCall(_ purpose: APICallPurpose, gradingID: UUID) {
        var tally = calls[gradingID] ?? CallTally()
        switch purpose {
        case .pageExtract: tally.extract += 1
        case .pageDeepGrading: tally.deep += 1
        default: tally.tutor += 1
        }
        calls[gradingID] = tally
    }
}
