import Foundation

/// Decisions around a recon job that do not touch UIKit: call counts, the pre-PDF gate and library placement.
enum ReconPlanning {
    /// One OCR call per page: single photos are one page, spreads are two.
    static func callCount(for sources: [ReconSource]) -> Int {
        sources.reduce(0) { $0 + ReconSplit.sides(for: $1.layout).count }
    }

    static func confirmationMessage(pageCount: Int, model: String) -> String {
        "\(pageCount)쪽 → \(model) \(pageCount)회 호출합니다. 쪽마다 결과가 바로 저장되어, 중간에 끊겨도 끝난 쪽은 다시 호출하지 않습니다."
    }

    struct Gate: Equatable {
        /// Page numbers (1-based, in job order) for each condition.
        var failed: [Int] = []
        var unfinished: [Int] = []
        var empty: [Int] = []
        var truncated: [Int] = []
        var unbalancedMath: [Int] = []
        var unknownMarks = 0
        var figureSlots = 0

        /// Failed, unrun or empty pages would silently vanish from the PDF, so they block it.
        var isBlocked: Bool { !failed.isEmpty || !unfinished.isEmpty || !empty.isEmpty }

        var blockMessage: String? {
            var lines: [String] = []
            if !failed.isEmpty { lines.append("실패한 쪽: \(list(failed))") }
            if !unfinished.isEmpty { lines.append("아직 조판하지 않은 쪽: \(list(unfinished))") }
            if !empty.isEmpty { lines.append("내용이 빈 쪽: \(list(empty))") }
            guard !lines.isEmpty else { return nil }
            return lines.joined(separator: "\n") + "\n재시도하거나 HTML을 채운 뒤 다시 만드세요."
        }

        /// Things worth a second look but not fatal; nil when the PDF can be made without asking.
        var warningMessage: String? {
            var lines: [String] = []
            if unknownMarks > 0 { lines.append("[?] \(unknownMarks)개 남음 (확인한 뒤 지우는 표시입니다)") }
            if figureSlots > 0 { lines.append("그림 생략 \(figureSlots)곳 (탭해서 원본에서 잘라 넣을 수 있습니다)") }
            if !truncated.isEmpty { lines.append("응답이 잘린 쪽: \(list(truncated))") }
            if !unbalancedMath.isEmpty { lines.append("$ 짝이 안 맞는 쪽: \(list(unbalancedMath))") }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }

        private func list(_ pages: [Int]) -> String {
            pages.map { "\($0)" }.joined(separator: ", ")
        }
    }

    static func gate(for job: ReconJob) -> Gate {
        var gate = Gate()
        for (offset, page) in job.pages.enumerated() {
            let number = offset + 1
            switch page.status {
            case .failed:
                gate.failed.append(number)
                continue
            case .pending, .running:
                gate.unfinished.append(number)
                continue
            case .done:
                break
            }
            if page.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                gate.empty.append(number)
                continue
            }
            if page.truncated { gate.truncated.append(number) }
            if ReconHTML.escapeMathComparisons(page.html).unbalanced { gate.unbalancedMath.append(number) }
            gate.unknownMarks += page.unknownMarks
            gate.figureSlots += page.figureSlots
        }
        return gate
    }

    /// Only reconstructed books are appended to: rewriting a large scanned or imported PDF with PDFKit is slow
    /// and can break it, and their page-indexed work (ink, gradings, TOC) must never shift.
    static func canAppend(to kind: BookSourceKind) -> Bool {
        kind == .reconstructedPDF
    }

    /// New pages always go after the existing ones, so existing page indexes (ink, gradings, TOC) stay valid.
    static func appendedRange(existingPageCount: Int, addedPageCount: Int) -> Range<Int> {
        let start = max(0, existingPageCount)
        return start..<(start + max(0, addedPageCount))
    }

    static func defaultTitle(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "AI 조판 " + formatter.string(from: date)
    }

    /// Text placed before the photo in the user message.
    static func scopeText(side: ReconSide, note: String) -> String {
        var text: String
        switch side {
        case .full:
            text = "SCOPE: the whole page in this photo. If a neighbouring page shows at an edge, ignore it."
        case .left:
            text = "SCOPE: this image is the LEFT page of an open book, cut with a small overlap past the gutter. Transcribe the left page only; ignore any text bleeding in from the right page at the right edge."
        case .right:
            text = "SCOPE: this image is the RIGHT page of an open book, cut with a small overlap past the gutter. Transcribe the right page only; ignore any text bleeding in from the left page at the left edge."
        }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            text += "\nStudent note: \(trimmed)"
        }
        return text
    }
}
