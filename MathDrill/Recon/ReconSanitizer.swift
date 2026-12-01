import Foundation

/// Allow-list HTML sanitizer for model-written page fragments. recon.js runs a DOM-based pass with the
/// same lists before `innerHTML`; this one keeps what is stored and sent to the web view clean too.
enum ReconSanitizer {
    static let allowedTags: Set<String> = [
        "div", "span", "p", "br", "b", "i", "u", "strong", "em", "sup", "sub", "small", "hr",
        "table", "thead", "tbody", "tr", "td", "th", "colgroup", "col", "ol", "ul", "li", "img",
        "svg", "g", "path", "line", "polyline", "polygon", "rect", "circle", "ellipse", "text", "tspan",
        "defs", "marker"
    ]

    /// Removed together with everything inside them.
    static let droppedWithContent: Set<String> = [
        "script", "style", "iframe", "object", "embed", "foreignobject", "template", "noscript", "textarea",
        "title", "head", "select", "button", "form", "math", "video", "audio", "canvas", "applet", "frame",
        "frameset", "xmp", "plaintext", "noembed", "noframes", "iframe", "a", "link", "meta", "base", "use",
        "image", "animate", "set", "animatetransform", "animatemotion", "filter", "pattern", "mask", "clippath"
    ]

    static let allowedAttributes: Set<String> = [
        "class", "style", "colspan", "rowspan", "alt", "data-desc", "src", "id",
        "viewbox", "width", "height", "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "dx", "dy",
        "d", "points", "fill", "stroke", "stroke-width", "stroke-dasharray", "stroke-linecap", "stroke-linejoin",
        "fill-opacity", "stroke-opacity", "opacity", "font-size", "font-family", "font-style", "font-weight",
        "text-anchor", "dominant-baseline", "transform", "marker-start", "marker-mid", "marker-end",
        "refx", "refy", "markerwidth", "markerheight", "markerunits", "orient", "xmlns", "preserveaspectratio"
    ]

    private static let voidTags: Set<String> = ["br", "img", "hr", "col"]

    static func isAllowedImageSource(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: "^data:image/(png|jpeg|jpg|webp|gif);base64,[A-Za-z0-9+/=\\s]+$",
                             options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func sanitize(_ html: String) -> String {
        let chars = Array(html)
        var out = ""
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "<" {
                if let consumed = consumeMarkup(chars, at: i, into: &out) {
                    i = consumed
                    continue
                }
                out.append("&lt;")
            } else if c == ">" {
                out.append("&gt;")
            } else {
                out.append(c)
            }
            i += 1
        }
        return out
    }

    // MARK: - Tags

    /// Handles markup starting at `start` (a `<`). Returns the index after it, or nil when it is not markup.
    private static func consumeMarkup(_ chars: [Character], at start: Int, into out: inout String) -> Int? {
        guard start + 1 < chars.count else { return nil }
        let next = chars[start + 1]
        if next == "!" || next == "?" {
            if hasPrefix(chars, at: start, "<!--") {
                return index(after: "-->", in: chars, from: start + 4) ?? chars.count
            }
            return index(after: ">", in: chars, from: start + 2) ?? chars.count
        }
        let closing = next == "/"
        let nameStart = closing ? start + 2 : start + 1
        guard nameStart < chars.count, chars[nameStart].isASCII, chars[nameStart].isLetter else { return nil }

        var nameEnd = nameStart
        while nameEnd < chars.count, chars[nameEnd].isASCII,
              chars[nameEnd].isLetter || chars[nameEnd].isNumber || chars[nameEnd] == "-" {
            nameEnd += 1
        }
        let rawName = String(chars[nameStart..<nameEnd])
        let name = rawName.lowercased()

        guard let parsed = parseAttributes(chars, from: nameEnd) else { return nil }
        let afterTag = parsed.end

        if closing {
            if allowedTags.contains(name) && !voidTags.contains(name) {
                out.append("</\(rawName)>")
            }
            return afterTag
        }

        if droppedWithContent.contains(name) {
            if parsed.selfClosing { return afterTag }
            return endOfElement(named: name, in: chars, from: afterTag)
        }
        guard allowedTags.contains(name) else { return afterTag }

        var attributes: [(String, String)] = []
        for (attrName, value) in parsed.attributes {
            guard let kept = filterAttribute(tag: name, name: attrName, value: value) else { continue }
            attributes.append((attrName, kept))
        }
        if name == "img" && !attributes.contains(where: { $0.0.lowercased() == "src" }) {
            return afterTag
        }

        out.append("<\(rawName)")
        for (attrName, value) in attributes {
            out.append(" \(attrName)=\"\(escapeAttribute(value))\"")
        }
        out.append(parsed.selfClosing && !voidTags.contains(name) ? "/>" : ">")
        return afterTag
    }

    private struct ParsedTag {
        var attributes: [(String, String)]
        var selfClosing: Bool
        var end: Int
    }

    private static func parseAttributes(_ chars: [Character], from start: Int) -> ParsedTag? {
        var attributes: [(String, String)] = []
        var i = start
        var selfClosing = false
        while i < chars.count {
            let c = chars[i]
            if c == ">" {
                return ParsedTag(attributes: attributes, selfClosing: selfClosing, end: i + 1)
            }
            if c.isWhitespace {
                i += 1
                continue
            }
            if c == "/" {
                selfClosing = true
                i += 1
                continue
            }
            selfClosing = false
            var nameEnd = i
            while nameEnd < chars.count, !chars[nameEnd].isWhitespace,
                  chars[nameEnd] != "=", chars[nameEnd] != ">", chars[nameEnd] != "/" {
                nameEnd += 1
            }
            let attrName = String(chars[i..<nameEnd])
            i = nameEnd
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            var value = ""
            if i < chars.count, chars[i] == "=" {
                i += 1
                while i < chars.count, chars[i].isWhitespace { i += 1 }
                if i < chars.count, chars[i] == "\"" || chars[i] == "'" {
                    let quote = chars[i]
                    var end = i + 1
                    while end < chars.count, chars[end] != quote { end += 1 }
                    guard end < chars.count else { return nil }
                    value = String(chars[(i + 1)..<end])
                    i = end + 1
                } else {
                    var end = i
                    while end < chars.count, !chars[end].isWhitespace, chars[end] != ">" { end += 1 }
                    value = String(chars[i..<end])
                    i = end
                }
            }
            if !attrName.isEmpty {
                attributes.append((attrName, value))
            }
        }
        return nil
    }

    static func filterAttribute(tag: String, name: String, value: String) -> String? {
        let lower = name.lowercased()
        guard !lower.hasPrefix("on"), allowedAttributes.contains(lower) else { return nil }
        let compact = value.lowercased().filter { !$0.isWhitespace && !$0.isNewline }
        if compact.contains("javascript:") || compact.contains("vbscript:") || compact.contains("expression(")
            || compact.contains("@import") || compact.contains("behavior:") {
            return nil
        }
        if lower == "src" {
            return tag == "img" && isAllowedImageSource(value) ? value : nil
        }
        if compact.contains("url(") {
            // Only same-document references such as marker-end="url(#arrow)".
            guard lower != "style",
                  compact.range(of: "^url\\(#[a-z0-9_-]+\\)$", options: .regularExpression) != nil else { return nil }
        }
        return value
    }

    // MARK: - Helpers

    private static func endOfElement(named name: String, in chars: [Character], from start: Int) -> Int {
        let closer = Array("</\(name)")
        var i = start
        while i + closer.count <= chars.count {
            if hasPrefix(chars, at: i, closer, ignoringCase: true) {
                return index(after: ">", in: chars, from: i + closer.count) ?? chars.count
            }
            i += 1
        }
        return chars.count
    }

    private static func hasPrefix(_ chars: [Character], at index: Int, _ prefix: String) -> Bool {
        hasPrefix(chars, at: index, Array(prefix), ignoringCase: false)
    }

    private static func hasPrefix(_ chars: [Character], at index: Int, _ prefix: [Character], ignoringCase: Bool) -> Bool {
        guard index + prefix.count <= chars.count else { return false }
        for (offset, p) in prefix.enumerated() {
            let c = chars[index + offset]
            if ignoringCase ? c.lowercased() != p.lowercased() : c != p { return false }
        }
        return true
    }

    private static func index(after needle: String, in chars: [Character], from start: Int) -> Int? {
        let n = Array(needle)
        var i = start
        while i + n.count <= chars.count {
            if hasPrefix(chars, at: i, n, ignoringCase: false) { return i + n.count }
            i += 1
        }
        return nil
    }

    private static func escapeAttribute(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
