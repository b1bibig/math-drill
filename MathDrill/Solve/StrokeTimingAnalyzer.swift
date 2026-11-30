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
            let start = stroke.path.creationDate
            // Strokes restored from an earlier attempt belong to that attempt.
            guard start >= openedAt else { continue }
            let key = Int64((start.timeIntervalSinceReferenceDate * 1000).rounded())
            guard !seenStrokeKeys.contains(key) else { continue }
            seenStrokeKeys.insert(key)
            let duration = max(0, stroke.path.last?.timeOffset ?? 0)
            intervals.append(StrokeInterval(start: start, end: start.addingTimeInterval(duration)))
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
        var total: Double = 0
        var all = pauses
        if let open = pauseStartedAt, end > open {
            all.append(DateInterval(start: open, end: end))
        }
        for pause in all {
            let overlapStart = max(pause.start, start)
            let overlapEnd = min(pause.end, end)
            if overlapEnd > overlapStart {
                total += overlapEnd.timeIntervalSince(overlapStart)
            }
        }
        return total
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

        var stallCount = 0
        var stallSeconds: Double = 0
        var furthestEnd = first.end
        for interval in intervals.dropFirst() {
            let rawGap = interval.start.timeIntervalSince(furthestEnd)
            if rawGap > 0 {
                let gap = rawGap - pausedSeconds(from: furthestEnd, to: interval.start)
                if gap >= StrokeTimingAnalyzer.stallThreshold {
                    stallCount += 1
                    stallSeconds += gap
                }
            }
            if interval.end > furthestEnd {
                furthestEnd = interval.end
            }
        }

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
