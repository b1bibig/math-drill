import Foundation
import Observation
import PencilKit
import SwiftData

/// One open problem: creates its AttemptRecord on open, keeps timing metrics current,
/// and autosaves the drawing to a relative-path file.
@Observable
final class SolveSession {
    let problem: ProblemItem
    let attempt: AttemptRecord
    private(set) var analyzer: StrokeTimingAnalyzer
    /// After submission the attempt's timing is frozen; later ink only updates the problem's drawing file.
    private(set) var isSubmitted = false
    @ObservationIgnored private var submittedActiveSeconds: Double?

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var latestDrawing: PKDrawing?
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var hasUnsavedDrawing = false

    static let autosaveDelayNanoseconds: UInt64 = 1_500_000_000
    /// Opening a problem for a moment without writing is browsing, not an attempt.
    static let minimumAttemptSeconds: Double = 5

    var overtimeLimitSeconds: Double { attempt.overtimeLimitSeconds }

    init(problem: ProblemItem, context: ModelContext) {
        let openedAt = Date()
        let attempt = AttemptRecord(openedAt: openedAt,
                                    overtimeLimitSeconds: AppPreferences.overtimeLimitSeconds(isMultiStep: problem.isMultiStep))
        context.insert(attempt)
        attempt.problem = problem
        problem.lastOpenedAt = openedAt

        self.problem = problem
        self.attempt = attempt
        self.context = context
        self.analyzer = StrokeTimingAnalyzer(openedAt: openedAt)
    }

    func savedDrawing() -> PKDrawing {
        guard let path = problem.drawingRelativePath,
              let data = FileStore.read(path),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }

    func activeSeconds(now: Date) -> Double {
        submittedActiveSeconds ?? analyzer.activeSeconds(now: now)
    }

    func drawingChanged(_ drawing: PKDrawing) {
        latestDrawing = drawing
        hasUnsavedDrawing = true
        if analyzer.observe(drawing.strokes) {
            applyMetrics()
        }
        scheduleAutosave()
    }

    func pause() {
        analyzer.pause()
        applyMetrics()
        saveDrawingIfNeeded()
        try? context.save()
    }

    func resume() {
        analyzer.resume()
    }

    func toggleUneasy() {
        attempt.markedUneasy.toggle()
        problem.isUneasy = attempt.markedUneasy
    }

    /// Freezes timing, snapshots the ink and closes the attempt so it can be graded.
    func submit(finalDrawing: PKDrawing) {
        guard !isSubmitted else { return }
        autosaveTask?.cancel()
        autosaveTask = nil
        analyzer.resume()
        _ = analyzer.observe(finalDrawing.strokes)
        latestDrawing = finalDrawing
        saveDrawingIfNeeded()
        applyMetrics()
        submittedActiveSeconds = analyzer.activeSeconds(now: Date())
        attempt.closedAt = Date()
        if !finalDrawing.strokes.isEmpty {
            attempt.drawingSnapshotRelativePath = writeSnapshot(of: finalDrawing)
        }
        isSubmitted = true
        try? context.save()
    }

    /// Final bookkeeping when leaving the problem. Returns false when the attempt was discarded as browsing.
    @discardableResult
    func finish(finalDrawing: PKDrawing) -> Bool {
        autosaveTask?.cancel()
        autosaveTask = nil
        if isSubmitted {
            latestDrawing = finalDrawing
            saveDrawingIfNeeded()
            if attempt.markedUneasy {
                ReviewScheduler.apply(attempt, in: context)
            }
            try? context.save()
            return true
        }
        analyzer.resume()
        _ = analyzer.observe(finalDrawing.strokes)
        latestDrawing = finalDrawing
        saveDrawingIfNeeded()
        applyMetrics()

        let isEmptyAttempt = analyzer.intervals.isEmpty
            && attempt.totalWorkSeconds < SolveSession.minimumAttemptSeconds
            && !attempt.markedUneasy
        if isEmptyAttempt {
            context.delete(attempt)
        } else {
            attempt.closedAt = Date()
            if !analyzer.intervals.isEmpty {
                attempt.drawingSnapshotRelativePath = writeSnapshot(of: finalDrawing)
            }
            if attempt.markedUneasy {
                ReviewScheduler.apply(attempt, in: context)
            }
        }
        try? context.save()
        return !isEmptyAttempt
    }

    // MARK: - Private

    private func applyMetrics() {
        guard !isSubmitted else { return }
        let metrics = analyzer.metrics()
        attempt.firstStrokeAt = metrics.firstStrokeAt
        attempt.lastStrokeAt = metrics.lastStrokeAt
        attempt.readSeconds = metrics.readSeconds
        attempt.solveSeconds = metrics.solveSeconds
        attempt.stallCount = metrics.stallCount
        attempt.stallSeconds = metrics.stallSeconds
        attempt.strokeCount = metrics.strokeCount
        attempt.pausedSeconds = metrics.pausedSeconds
        attempt.isOvertime = metrics.activeSeconds > attempt.overtimeLimitSeconds
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: SolveSession.autosaveDelayNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.saveDrawingIfNeeded()
            self.applyMetrics()
            try? self.context.save()
        }
    }

    private func saveDrawingIfNeeded() {
        guard hasUnsavedDrawing, let drawing = latestDrawing else { return }
        let path = problem.drawingRelativePath ?? FileStore.newRelativePath(in: .drawings, fileExtension: "drawing")
        do {
            try FileStore.write(drawing.dataRepresentation(), to: path)
            problem.drawingRelativePath = path
            hasUnsavedDrawing = false
        } catch {
            // Keep the flag set so the next autosave retries.
        }
    }

    private func writeSnapshot(of drawing: PKDrawing) -> String? {
        let path = FileStore.newRelativePath(in: .snapshots, fileExtension: "drawing")
        do {
            try FileStore.write(drawing.dataRepresentation(), to: path)
            return path
        } catch {
            return nil
        }
    }
}
