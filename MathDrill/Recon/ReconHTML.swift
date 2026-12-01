import Foundation

/// Pure text processing for AI-typeset (Recon) page fragments. Every render path goes through `renderable(_:)`.
enum ReconHTML {
    struct Prepared: Equatable {
        var html: String
        var unbalancedMath: Bool
    }

    /// Model reply → stored fragment (fences and document wrappers removed, nothing else changed).
    static func prepare(reply: String) -> Prepared {
        let fragment = extractFragment(from: reply)
        let escaped = escapeMathComparisons(fragment)
        return Prepared(html: fragment, unbalancedMath: escaped.unbalanced)
    }

    /// Stored (possibly hand-edited) fragment → HTML that is safe to hand to the web view.
    static func renderable(_ html: String) -> String {
        ReconSanitizer.sanitize(escapeMathComparisons(html).html)
    }

    // MARK: - Reply cleanup

    static func extractFragment(from reply: String) -> String {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fenced = firstFencedBlock(in: text) {
            text = fenced
        }
        if let body = innerContent(of: "body", in: text) {
            text = body
        }
        text = removing(pattern: "<!DOCTYPE[^>]*>", from: text)
        text = removing(pattern: "<head\\b[^>]*>[\\s\\S]*?</head\\s*>", from: text)
        text = removing(pattern: "</?(?:html|body)\\b[^>]*>", from: text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstFencedBlock(in text: String) -> String? {
        guard let open = text.range(of: "```") else { return nil }
        guard let lineEnd = text[open.upperBound...].firstIndex(of: "\n") else { return nil }
        let contentStart = text.index(after: lineEnd)
        guard let close = text.range(of: "```", range: contentStart..<text.endIndex) else {
            return String(text[contentStart...])
        }
        return String(text[contentStart..<close.lowerBound])
    }

    private static func innerContent(of tag: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "<\(tag)\\b[^>]*>([\\s\\S]*?)(?:</\(tag)\\s*>|$)",
                                                   options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func removing(pattern: String, from text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    // MARK: - Math `<` / `>`

    /// Rewrites `<`/`>` inside `$…$`, `$$…$$`, `\(…\)`, `\[…\]` as `\lt `/`\gt ` so the HTML parser never sees
    /// them as tags (`$x<a$` would otherwise open an `<a>` element). Tags, comments and whole `<svg>` blocks are
    /// copied untouched. A span that would cross a closing tag is treated as an unpaired `$` and reported.
    static func escapeMathComparisons(_ html: String) -> (html: String, unbalanced: Bool) {
        let chars = Array(html)
        var out = ""
        out.reserveCapacity(chars.count + 16)
        var unbalanced = false
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if c == "<", i + 1 < chars.count, isTagStart(chars[i + 1]) {
                let end = endOfMarkup(chars, from: i)
                out.append(contentsOf: chars[i..<end])
                i = end
                continue
            }
            if c == "\\", i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "$" {
                    out.append("\\$")
                    i += 2
                    continue
                }
                if next == "(" || next == "[" {
                    let close: [Character] = next == "(" ? ["\\", ")"] : ["\\", "]"]
                    if let (math, end) = mathSpan(chars, contentStart: i + 2, closer: close) {
                        out.append(contentsOf: chars[i..<(i + 2)])
                        out.append(escapeComparisons(math))
                        out.append(contentsOf: close)
                        i = end
                    } else {
                        unbalanced = true
                        out.append(contentsOf: chars[i..<(i + 2)])
                        i += 2
                    }
                    continue
                }
            }
            if c == "$" {
                let display = i + 1 < chars.count && chars[i + 1] == "$"
                let delimiter: [Character] = display ? ["$", "$"] : ["$"]
                if let (math, end) = mathSpan(chars, contentStart: i + delimiter.count, closer: delimiter) {
                    out.append(contentsOf: delimiter)
                    out.append(escapeComparisons(math))
                    out.append(contentsOf: delimiter)
                    i = end
                } else {
                    unbalanced = true
                    out.append(contentsOf: delimiter)
                    i += delimiter.count
                }
                continue
            }
            out.append(c)
            i += 1
        }
        return (out, unbalanced)
    }

    private static func isTagStart(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c == "/" || c == "!" || c == "?")
    }

    /// Index just past the tag/comment/svg block starting at `start` (end of input if unterminated).
    private static func endOfMarkup(_ chars: [Character], from start: Int) -> Int {
        if matches(chars, at: start, "<!--") {
            return indexAfter(chars, "-->", from: start + 4) ?? chars.count
        }
        if matchesIgnoringCase(chars, at: start, "<svg"),
           start + 4 < chars.count, !(chars[start + 4].isLetter || chars[start + 4].isNumber) {
            return indexAfterIgnoringCase(chars, "</svg", from: start + 4).map { endOfTag(chars, from: $0 - 1) } ?? chars.count
        }
        return endOfTag(chars, from: start)
    }

    /// Index just past the `>` that closes the tag starting at `start`, honouring quoted attribute values.
    static func endOfTag(_ chars: [Character], from start: Int) -> Int {
        var quote: Character?
        var i = start + 1
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == ">" {
                return i + 1
            }
            i += 1
        }
        return chars.count
    }

    /// Math content up to `closer` (exclusive) and the index after the closer; nil when unpaired or the span
    /// crosses a closing tag / block boundary (a sign the delimiters are mispaired).
    private static func mathSpan(_ chars: [Character], contentStart: Int, closer: [Character]) -> (String, Int)? {
        var i = contentStart
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, closer.first != "\\" || chars[i + 1] != closer.last {
                i += 2
                continue
            }
            if matches(chars, at: i, closer) {
                guard i > contentStart || closer.count == 1 else { return nil }
                return (String(chars[contentStart..<i]), i + closer.count)
            }
            if c == "<", i + 1 < chars.count, chars[i + 1] == "/" || chars[i + 1] == "!" {
                return nil
            }
            if closer == ["$"], c == "\n", i + 1 < chars.count, chars[i + 1] == "\n" {
                return nil
            }
            i += 1
        }
        return nil
    }

    private static func escapeComparisons(_ math: String) -> String {
        math.replacingOccurrences(of: "<", with: "\\lt ").replacingOccurrences(of: ">", with: "\\gt ")
    }

    private static func matches(_ chars: [Character], at index: Int, _ needle: [Character]) -> Bool {
        guard index + needle.count <= chars.count else { return false }
        for (offset, ch) in needle.enumerated() where chars[index + offset] != ch { return false }
        return true
    }

    private static func matches(_ chars: [Character], at index: Int, _ needle: String) -> Bool {
        matches(chars, at: index, Array(needle))
    }

    private static func matchesIgnoringCase(_ chars: [Character], at index: Int, _ needle: String) -> Bool {
        let lower = Array(needle.lowercased())
        guard index + lower.count <= chars.count else { return false }
        for (offset, ch) in lower.enumerated() where Character(chars[index + offset].lowercased()) != ch { return false }
        return true
    }

    private static func indexAfter(_ chars: [Character], _ needle: String, from start: Int) -> Int? {
        let n = Array(needle)
        var i = start
        while i + n.count <= chars.count {
            if matches(chars, at: i, n) { return i + n.count }
            i += 1
        }
        return nil
    }

    private static func indexAfterIgnoringCase(_ chars: [Character], _ needle: String, from start: Int) -> Int? {
        var i = start
        while i + needle.count <= chars.count {
            if matchesIgnoringCase(chars, at: i, needle) { return i + needle.count }
            i += 1
        }
        return nil
    }

    // MARK: - Review counters

    static let unknownMark = "[?]"

    static func unknownMarkCount(_ html: String) -> Int {
        html.components(separatedBy: unknownMark).count - 1
    }

    // MARK: - Figure slots

    private static let figureSlotRegex = try? NSRegularExpression(
        pattern: "<div\\b[^>]*\\bclass\\s*=\\s*[\"'][^\"']*\\bfig-missing\\b[^\"']*[\"'][^>]*>[\\s\\S]*?</div\\s*>",
        options: [.caseInsensitive])

    private static func figureSlotRanges(_ html: String) -> [NSRange] {
        figureSlotRegex?.matches(in: html, range: NSRange(html.startIndex..., in: html)).map(\.range) ?? []
    }

    static func figureSlotCount(_ html: String) -> Int {
        figureSlotRanges(html).count
    }

    /// Description the model wrote for slot `index` (data-desc, else the bracket text).
    static func figureSlotDescription(_ html: String, index: Int) -> String? {
        let ranges = figureSlotRanges(html)
        guard ranges.indices.contains(index), let range = Range(ranges[index], in: html) else { return nil }
        let slot = String(html[range])
        if let regex = try? NSRegularExpression(pattern: "data-desc\\s*=\\s*\"([^\"]*)\"", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: slot, range: NSRange(slot.startIndex..., in: slot)),
           let value = Range(match.range(at: 1), in: slot) {
            return String(slot[value])
        }
        let text = removing(pattern: "<[^>]*>", from: slot)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Replaces the `index`-th `fig-missing` placeholder with a cropped image; nil when the slot does not exist
    /// or the data URI is not an inline raster image.
    static func replacingFigureSlot(in html: String, index: Int, imageDataURI: String) -> String? {
        guard ReconSanitizer.isAllowedImageSource(imageDataURI) else { return nil }
        let ranges = figureSlotRanges(html)
        guard ranges.indices.contains(index), let range = Range(ranges[index], in: html) else { return nil }
        let alt = escapeAttribute(figureSlotDescription(html, index: index) ?? "")
        let replacement = "<div class=\"figure fig-crop\"><img src=\"\(imageDataURI)\" alt=\"\(alt)\"></div>"
        return html.replacingCharacters(in: range, with: replacement)
    }

    static func escapeAttribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
