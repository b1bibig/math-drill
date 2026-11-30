import Foundation
import PencilKit

/// One stay on one PDF page. Timing comes from stroke timestamps (no start/stop buttons);
/// background and break time is recorded as pauses on the `PageWork` so later math can skip it.
final class PageVisitTimer {
    /// A visit counts as a finished page for break pacing when graded, or when both of these hold.
    static let minimumNewStrokes = 20
    static let minimumWritingSeconds: Double = 60
    /// Shorter pauses (e.g. a Control Center glance) are not worth storing.
    static let minimumStoredPauseSeconds: Double = 1

    let pageWork: PageWork
    private var analyzer: StrokeTimingAnalyzer
    private(set) var gradedThisVisit = false

    init(pageWork: PageWork, openedAt: Date = Date()) {
        self.pageWork = pageWork
        self.analyzer = StrokeTimingAnalyzer(openedAt: openedAt)
    }

    var isPaused: Bool { analyzer.isPaused }

    /// Only strokes started during this visit are counted; bitmap-eraser pieces of older ink are ignored.
    func observe(_ drawing: PKDrawing) {
        analyzer.observe(drawing.strokes)
    }

    func pause(at date: Date = Date()) {
        analyzer.pause(at: date)
    }

    func resume(at date: Date = Date()) {
        let before = analyzer.pauses.count
        analyzer.resume(at: date)
        guard analyzer.pauses.count > before, let closed = analyzer.pauses.last,
              closed.duration >= PageVisitTimer.minimumStoredPauseSeconds else { return }
        pageWork.pauses = pageWork.pauses + [closed]
    }

    /// Phase 2 grading calls this so a graded page always counts as finished.
    func markGraded() {
        gradedThisVisit = true
    }

    func activeSeconds(now: Date = Date()) -> Double {
        analyzer.activeSeconds(now: now)
    }

    var newStrokeCount: Int { analyzer.intervals.count }

    /// Writing time of this visit only (same gap rule as the page totals).
    var visitWritingSeconds: Double {
        StrokeTimeline.summarize(analyzer.intervals, pauses: analyzer.pauses).writingSeconds
    }

    var meetsCompletionRule: Bool {
        gradedThisVisit
            || (newStrokeCount >= PageVisitTimer.minimumNewStrokes
                && visitWritingSeconds >= PageVisitTimer.minimumWritingSeconds)
    }

    /// Recomputes the page's cached totals from the whole drawing (all visits) and its stored pauses.
    func refreshPageTotals(from drawing: PKDrawing) {
        var seen = Set<Int64>()
        var intervals: [StrokeInterval] = []
        for stroke in drawing.strokes where seen.insert(StrokeTimeline.key(of: stroke)).inserted {
            intervals.append(StrokeTimeline.interval(of: stroke))
        }
        let summary = StrokeTimeline.summarize(intervals, pauses: pageWork.pauses)
        pageWork.strokeCount = summary.strokeCount
        pageWork.firstStrokeAt = summary.firstStrokeAt
        pageWork.lastStrokeAt = summary.lastStrokeAt
        pageWork.writingSeconds = summary.writingSeconds
        pageWork.stallCount = summary.stallCount
        pageWork.stallSeconds = summary.stallSeconds
        pageWork.updatedAt = Date()
    }

    /// Closes an open pause, refreshes the totals and returns whether this visit finished the page.
    func finish(drawing: PKDrawing, at date: Date = Date()) -> Bool {
        observe(drawing)
        resume(at: date)
        refreshPageTotals(from: drawing)
        return meetsCompletionRule
    }
}
