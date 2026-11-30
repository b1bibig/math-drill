import Foundation

/// Tolerant decoding for LLM output: strips code fences, cuts to the outermost JSON value,
/// and repairs LaTeX backslashes that models forget to escape (`\frac` would otherwise decode as form-feed + "rac").
enum LenientJSON {
    enum DecodeError: LocalizedError {
        case noJSONFound
        case decodingFailed(String)

        var errorDescription: String? {
            switch self {
            case .noJSONFound: return "응답에서 JSON을 찾지 못했습니다."
            case .decodingFailed(let detail): return "JSON 해석 실패: \(detail)"
            }
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        guard let extracted = extractJSON(from: text) else { throw DecodeError.noJSONFound }
        let repaired = repairBackslashes(extracted)
        do {
            return try JSONDecoder().decode(T.self, from: Data(repaired.utf8))
        } catch {
            throw DecodeError.decodingFailed(String(describing: error))
        }
    }

    /// Returns the substring from the first `{` or `[` to the matching last `}` or `]`.
    static func extractJSON(from text: String) -> String? {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```") {
            if let firstNewline = body.firstIndex(of: "\n") {
                body = String(body[body.index(after: firstNewline)...])
            }
            if let fenceRange = body.range(of: "```", options: .backwards) {
                body = String(body[..<fenceRange.lowerBound])
            }
        }

        guard let start = body.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        let closing: Character = body[start] == "{" ? "}" : "]"
        guard let end = body.lastIndex(of: closing), end > start else { return nil }
        return String(body[start...end])
    }

    // LaTeX commands that begin with "n"; anything else after "\n" is treated as a real newline escape.
    private static let latexNCommands: Set<String> = [
        "nabla", "natural", "ne", "nearrow", "neg", "neq", "newline", "nexists", "ngeq", "ngtr",
        "ni", "nleq", "nless", "nmid", "nolimits", "nonumber", "normalsize", "not", "notin",
        "nparallel", "nsubseteq", "nsupseteq", "nu", "nwarrow"
    ]

    /// Doubles a lone backslash when it is clearly LaTeX rather than a JSON escape.
    /// Already-escaped `\\` pairs are left alone, so valid JSON passes through unchanged.
    static func repairBackslashes(_ json: String) -> String {
        let chars = Array(json)
        var output = String()
        output.reserveCapacity(chars.count + 16)
        var index = 0

        while index < chars.count {
            let char = chars[index]
            guard char == "\\" else {
                output.append(char)
                index += 1
                continue
            }

            var runEnd = index
            while runEnd < chars.count && chars[runEnd] == "\\" { runEnd += 1 }
            let runLength = runEnd - index
            output.append(String(repeating: "\\", count: runLength))
            index = runEnd

            guard runLength % 2 == 1 else { continue }
            if index >= chars.count || needsExtraBackslash(chars, at: index) {
                output.append("\\")
            }
        }
        return output
    }

    private static func needsExtraBackslash(_ chars: [Character], at index: Int) -> Bool {
        let next = chars[index]
        switch next {
        case "\"", "/":
            return false
        case "u":
            let hexEnd = index + 5
            guard hexEnd <= chars.count else { return true }
            return !chars[(index + 1)..<hexEnd].allSatisfy { $0.isHexDigit }
        case "b", "f", "r", "t":
            let following = index + 1
            return following < chars.count && isASCIILetter(chars[following])
        case "n":
            var wordEnd = index
            while wordEnd < chars.count && isASCIILetter(chars[wordEnd]) { wordEnd += 1 }
            return latexNCommands.contains(String(chars[index..<wordEnd]))
        default:
            return true
        }
    }

    private static func isASCIILetter(_ char: Character) -> Bool {
        guard let ascii = char.asciiValue else { return false }
        return (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122)
    }
}
