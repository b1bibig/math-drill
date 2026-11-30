import Foundation
import PencilKit

struct StrokeInterval: Equatable {
    let start: Date
    let end: Date
}

struct StrokeTimingMetrics: Equatable {
    var firstStrokeAt: Date?
    var lastStrokeAt: Date?
    var readSeconds: Double
    var solveSeconds: Double
    var stallCount: Int
    var stallSeconds: Double
    var strokeCount: Int
    var pausedSeconds: Double
    var activeSeconds: Double
}

/// Derives reading/solving/stall times from `PKStroke.path.creationDate`, so no start/stop buttons are needed.
/// Strokes are remembered once seen, which keeps the history intact after erase or undo.
struct StrokeTimingAnalyzer {
    static let stallThreshold: TimeInterval = 25

    let openedAt: Date
    private(set) var intervals: [StrokeInterval] = []
    private(set) var pauses: [DateInterval] = []
    private var seenStrokeKeys: Set<Int64> = []
    private var pauseStartedAt: Date?

    init(openedAt: Date) {
        self.openedAt = openedAt
    }

    var isPaused: Bool { pauseStartedAt != nil }

    /// Returns true when at least one stroke drawn during this attempt was seen for the first time.
    @discardableResult
    mutating func observe(_ strokes: [PKStroke]) -> Bool {
        var added = false
        for stroke in strokes {
            let interval = StrokeTimeline.interval(of: stroke)
            // Strokes restored from an earlier attempt belong to that attempt.
            guard interval.start >= openedAt else { continue }
            let key = StrokeTimeline.key(of: stroke)
            guard !seenStrokeKeys.contains(key) else { continue }
            seenStrokeKeys.insert(key)
            intervals.append(interval)
            added = true
        }
        if added {
            intervals.sort { $0.start < $1.start }
        }
        return added
    }

    mutating func pause(at date: Date = Date()) {
        guard pauseStartedAt == nil else { return }
        pauseStartedAt = date
    }

    mutating func resume(at date: Date = Date()) {
        guard let started = pauseStartedAt else { return }
        pauses.append(DateInterval(start: started, end: max(started, date)))
        pauseStartedAt = nil
    }

    func pausedSeconds(from start: Date, to end: Date) -> Double {
        guard end > start else { return 0 }
        var all = pauses
        if let open = pauseStartedAt, end > open {
            all.append(DateInterval(start: open, end: end))
        }
        return StrokeTimeline.pausedSeconds(in: all, from: start, to: end)
    }

    /// Foreground time since the problem was opened.
    func activeSeconds(now: Date = Date()) -> Double {
        max(0, now.timeIntervalSince(openedAt) - pausedSeconds(from: openedAt, to: now))
    }

    func metrics(now: Date = Date()) -> StrokeTimingMetrics {
        let paused = pausedSeconds(from: openedAt, to: now)
        let active = activeSeconds(now: now)

        guard let first = intervals.first else {
            return StrokeTimingMetrics(firstStrokeAt: nil,
                                       lastStrokeAt: nil,
                                       readSeconds: active,
                                       solveSeconds: 0,
                                       stallCount: 0,
                                       stallSeconds: 0,
                                       strokeCount: 0,
                                       pausedSeconds: paused,
                                       activeSeconds: active)
        }

        let lastEnd = intervals.map { $0.end }.max() ?? first.end
        let read = max(0, first.start.timeIntervalSince(openedAt) - pausedSeconds(from: openedAt, to: first.start))
        let solve = max(0, lastEnd.timeIntervalSince(first.start) - pausedSeconds(from: first.start, to: lastEnd))

        var allPauses = pauses
        if let open = pauseStartedAt, now > open {
            allPauses.append(DateInterval(start: open, end: now))
        }
        // Same gap rule as before v1.0 (no idle cutoff), now shared with the page timer.
        let summary = StrokeTimeline.summarize(intervals,
                                               pauses: allPauses,
                                               stallThreshold: StrokeTimingAnalyzer.stallThreshold,
                                               idleCutoff: nil)
        let stallCount = summary.stallCount
        let stallSeconds = summary.stallSeconds

        return StrokeTimingMetrics(firstStrokeAt: first.start,
                                   lastStrokeAt: lastEnd,
                                   readSeconds: read,
                                   solveSeconds: solve,
                                   stallCount: stallCount,
                                   stallSeconds: stallSeconds,
                                   strokeCount: intervals.count,
                                   pausedSeconds: paused,
                                   activeSeconds: active)
    }
}

/// Pure stroke-timestamp math shared by the per-problem analyzer (v0.x) and the per-page timer (v1.0).
/// Everything is derived from `PKStroke.path.creationDate` and the last point's `timeOffset`,
/// which PencilKit keeps inside the saved drawing, so timing survives relaunches.
enum StrokeTimeline {
    struct Summary: Equatable {
        var firstStrokeAt: Date?
        var lastStrokeAt: Date?
        /// Pen-on-paper time plus short thinking gaps (< stall threshold) between strokes.
        var writingSeconds: Double = 0
        var stallCount = 0
        var stallSeconds: Double = 0
        var strokeCount = 0
    }

    static let stallThreshold: TimeInterval = 25
    /// Gaps longer than this are "away from the page", not a stall.
    static let idleCutoff: TimeInterval = 300

    static func interval(of stroke: PKStroke) -> StrokeInterval {
        let start = stroke.path.creationDate
        let duration = max(0, stroke.path.last?.timeOffset ?? 0)
        return StrokeInterval(start: start, end: start.addingTimeInterval(duration))
    }

    /// Millisecond creation time; pieces of a stroke split by the bitmap eraser share it, so they count once.
    static func key(of stroke: PKStroke) -> Int64 {
        Int64((stroke.path.creationDate.timeIntervalSinceReferenceDate * 1000).rounded())
    }

    static func pausedSeconds(in pauses: [DateInterval], from start: Date, to end: Date) -> Double {
        guard end > start else { return 0 }
        var total: Double = 0
        for pause in pauses {
            let overlapStart = max(pause.start, start)
            let overlapEnd = min(pause.end, end)
            if overlapEnd > overlapStart {
                total += overlapEnd.timeIntervalSince(overlapStart)
            }
        }
        return total
    }

    /// Gap rule: < `stallThreshold` counts as writing, up to `idleCutoff` is a stall, longer is ignored.
    /// Paused time (background, breaks) is removed from every gap first. `idleCutoff == nil` keeps every long gap a stall.
    static func summarize(_ unsorted: [StrokeInterval],
                          pauses: [DateInterval],
                          stallThreshold: TimeInterval = StrokeTimeline.stallThreshold,
                          idleCutoff: TimeInterval? = StrokeTimeline.idleCutoff) -> Summary {
        let intervals = unsorted.sorted { $0.start < $1.start }
        guard let first = intervals.first else { return Summary() }

        var summary = Summary()
        summary.firstStrokeAt = first.start
        summary.strokeCount = intervals.count
        summary.writingSeconds = first.end.timeIntervalSince(first.start)
        var furthestEnd = first.end
        for interval in intervals.dropFirst() {
            let rawGap = interval.start.timeIntervalSince(furthestEnd)
            if rawGap > 0 {
                let gap = max(0, rawGap - pausedSeconds(in: pauses, from: furthestEnd, to: interval.start))
                if gap < stallThreshold {
                    summary.writingSeconds += gap
                } else if idleCutoff.map({ gap <= $0 }) ?? true {
                    summary.stallCount += 1
                    summary.stallSeconds += gap
                }
            }
            let busyStart = max(interval.start, furthestEnd)
            if interval.end > busyStart {
                summary.writingSeconds += interval.end.timeIntervalSince(busyStart)
            }
            if interval.end > furthestEnd {
                furthestEnd = interval.end
            }
        }
        summary.lastStrokeAt = furthestEnd
        return summary
    }
}
