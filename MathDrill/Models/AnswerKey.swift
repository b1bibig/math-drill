import Foundation

/// One row of a quick answer key ("빠른 정답표"). Stored as an array, not a `{number: answer}` map,
/// because many workbooks restart numbering in every unit and a map would silently drop duplicates.
struct AnswerKeyEntry: Codable, Identifiable, Equatable {
    /// UI identity only; never encoded.
    var id = UUID()
    /// Printed textbook page the answer belongs to ("" when the key is not grouped by page).
    var page: String
    /// Problem number as printed (e.g. "12", "12(1)", "유제3").
    var number: String
    /// Answer as printed (e.g. "④", "-1/2", "해설참조").
    var answer: String

    init(page: String = "", number: String, answer: String) {
        self.page = page
        self.number = number
        self.answer = answer
    }

    enum CodingKeys: String, CodingKey {
        case page = "p"
        case number = "n"
        case answer = "a"
    }

    /// Tolerant of numbers for strings and of the long key names some models emit.
    private enum AlternateKeys: String, CodingKey {
        case page
        case number
        case answer
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alternate = try decoder.container(keyedBy: AlternateKeys.self)
        func string(_ key: CodingKeys, _ fallback: AlternateKeys) -> String {
            let primary = try? container.decodeIfPresent(FlexibleString.self, forKey: key)
            let secondary = try? alternate.decodeIfPresent(FlexibleString.self, forKey: fallback)
            let value = primary?.value ?? secondary?.value ?? ""
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        page = string(.page, .page)
        number = string(.number, .number)
        answer = string(.answer, .answer)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(page, forKey: .page)
        try container.encode(number, forKey: .number)
        try container.encode(answer, forKey: .answer)
    }

    static func == (lhs: AnswerKeyEntry, rhs: AnswerKeyEntry) -> Bool {
        lhs.page == rhs.page && lhs.number == rhs.number && lhs.answer == rhs.answer
    }

    /// Printed page as an integer, when it is one.
    var pageNumber: Int? {
        let digits = page.precomposedStringWithCompatibilityMapping.filter { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : Int(digits)
    }
}

/// Stored on `StudyBook.answerKeyJSON` as `{"v":1,"pageOffset":N?,"entries":[...]}`.
struct AnswerKey: Codable, Equatable {
    var v: Int = 1
    /// PDF page − printed page. Only needed to disambiguate duplicate numbers by page.
    var pageOffset: Int?
    var entries: [AnswerKeyEntry] = []

    init(pageOffset: Int? = nil, entries: [AnswerKeyEntry] = []) {
        self.pageOffset = pageOffset
        self.entries = entries
    }

    var jsonString: String {
        guard let data = try? JSONEncoder().encode(self) else { return "{\"v\":1,\"entries\":[]}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ json: String?) -> AnswerKey? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AnswerKey.self, from: data)
    }

    // MARK: - Number normalization

    /// Same rule for answer-key numbers and `ProblemItem.number`:
    /// NFKC (①→1, full-width → ASCII), no spaces, no "제"/"번", wrapping brackets and trailing "." / ")" removed,
    /// sub-questions unified as "12-1" (12(1), 12_1, 12-1 — never collapsed to "121"),
    /// leading zeros dropped per digit run ("0312" → "312", "00" → "0"), Latin letters upper-cased.
    /// Korean prefixes such as "유제3" stay part of the key. Returns "" when nothing usable is left.
    static func normalizeNumber(_ raw: String) -> String {
        var text = raw.precomposedStringWithCompatibilityMapping
        text.removeAll { $0.isWhitespace }
        if text.hasPrefix("제") { text.removeFirst() }

        var changed = true
        while changed && !text.isEmpty {
            changed = false
            for suffix in ["번", "."] where text.hasSuffix(suffix) {
                text.removeLast()
                changed = true
            }
            if let unwrapped = unwrapWholeToken(text) {
                text = unwrapped
                changed = true
            }
        }

        // Sub-question in brackets at the end: 12(1) / 12[1] → 12-1.
        if let match = text.range(of: #"^(.*[^\(\[\-_])[\(\[]([^\(\)\[\]]+)[\)\]]$"#, options: .regularExpression),
           match == text.startIndex..<text.endIndex,
           let open = text.lastIndex(where: { $0 == "(" || $0 == "[" }) {
            let head = String(text[..<open])
            let inner = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
            text = head + "-" + inner
        }

        // A dangling closer with no opener ("6)") is list punctuation.
        while let last = text.last, last == ")" || last == "]",
              !text.contains("("), !text.contains("[") {
            text.removeLast()
        }
        while text.hasSuffix(".") { text.removeLast() }

        text = String(text.map { char -> Character in
            switch char {
            case "_", "–", "—", "‐", "‑", "−", "~": return "-"
            default: return char
            }
        })

        text = stripLeadingZeros(text)
        return text.uppercased()
    }

    private static let bracketPairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "<": ">"]

    /// "(6)" → "6"; only when the brackets wrap the whole token with nothing nested.
    private static func unwrapWholeToken(_ text: String) -> String? {
        guard let first = text.first, let last = text.last,
              let closer = bracketPairs[first], closer == last, text.count >= 3 else { return nil }
        let inner = text.dropFirst().dropLast()
        guard !inner.contains(where: { bracketPairs.keys.contains($0) || bracketPairs.values.contains($0) }) else {
            return nil
        }
        return String(inner)
    }

    private static func stripLeadingZeros(_ text: String) -> String {
        var output = ""
        var pendingZeros = 0
        var inDigitRun = false
        for char in text {
            if char.isASCII && char.isNumber {
                if !inDigitRun {
                    inDigitRun = true
                    pendingZeros = 0
                }
                if char == "0" && pendingZeros >= 0 {
                    pendingZeros += 1
                    continue
                }
                pendingZeros = -1
                output.append(char)
            } else {
                if inDigitRun && pendingZeros > 0 { output.append("0") }
                inDigitRun = false
                pendingZeros = 0
                output.append(char)
            }
        }
        if inDigitRun && pendingZeros > 0 { output.append("0") }
        return output
    }

    // MARK: - Answer usability

    /// Answers that cannot be checked locally ("해설참조", blank, long written answers) bind as nil.
    static func isReferenceOnly(_ answer: String) -> Bool {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return true }
        let compact = text.filter { !$0.isWhitespace }
        for marker in ["참조", "해설", "풀이", "생략", "서술", "본문"] where compact.contains(marker) {
            return true
        }
        return text.contains("\n") || text.count > 40
    }
}

extension StudyBook {
    var answerKey: AnswerKey? {
        get { AnswerKey.decode(answerKeyJSON) }
        set { answerKeyJSON = newValue?.jsonString }
    }
}

/// Binding counts shown after saving an answer key or editing problems.
struct AnswerKeyBindingSummary: Equatable {
    var total = 0
    var bound = 0
    var notInKey = 0
    var duplicateHeld = 0
    var referenceOnly = 0

    var text: String {
        var parts = ["바인딩 \(bound)", "정답표에 없음 \(notInKey)"]
        if duplicateHeld > 0 { parts.append("중복 보류 \(duplicateHeld)") }
        if referenceOnly > 0 { parts.append("해설참조 \(referenceOnly)") }
        return parts.joined(separator: " · ")
    }
}

enum AnswerKeyBinder {
    enum Resolution: Equatable {
        case bound(AnswerKeyEntry)
        case notInKey
        case duplicateHeld(Int)
    }

    /// Finds the entry for a problem. Duplicated numbers are never matched by order: only by printed page
    /// (problem's PDF page − pageOffset), picking the closest page group at or before the problem's page
    /// so a problem that spills onto the next page still matches. Anything ambiguous stays unbound.
    static func resolve(number: String,
                        pageIndex: Int,
                        groups: [String: [AnswerKeyEntry]],
                        pageOffset: Int?) -> Resolution {
        let key = AnswerKey.normalizeNumber(number)
        guard !key.isEmpty, let candidates = groups[key], !candidates.isEmpty else { return .notInKey }
        if candidates.count == 1 { return .bound(candidates[0]) }
        guard let pageOffset else { return .duplicateHeld(candidates.count) }

        let printedPage = pageIndex + 1 - pageOffset
        let eligible = candidates.compactMap { entry -> (Int, AnswerKeyEntry)? in
            guard let page = entry.pageNumber, page <= printedPage else { return nil }
            return (page, entry)
        }
        guard let closest = eligible.map({ $0.0 }).max() else { return .duplicateHeld(candidates.count) }
        let matches = eligible.filter { $0.0 == closest }
        guard matches.count == 1 else { return .duplicateHeld(candidates.count) }
        return .bound(matches[0].1)
    }

    static func groups(for key: AnswerKey) -> [String: [AnswerKeyEntry]] {
        var groups: [String: [AnswerKeyEntry]] = [:]
        for entry in key.entries {
            let normalized = AnswerKey.normalizeNumber(entry.number)
            guard !normalized.isEmpty else { continue }
            groups[normalized, default: []].append(entry)
        }
        return groups
    }

    /// Counts what `rebindAll` would do with `key`, without touching the book.
    static func preview(book: StudyBook, key: AnswerKey) -> AnswerKeyBindingSummary {
        bind(problems: book.problems, key: key, apply: false)
    }

    /// Rebinds every problem of the book from its stored answer key (cheap string work; call right before
    /// `context.save()` whenever the key or problems change). Problems not in the key are reset to nil.
    /// Returns nil and leaves problems untouched when the book has no answer key.
    @discardableResult
    static func rebindAll(book: StudyBook) -> AnswerKeyBindingSummary? {
        guard let key = book.answerKey else { return nil }
        return bind(problems: book.problems, key: key, apply: true)
    }

    private static func bind(problems: [ProblemItem], key: AnswerKey, apply: Bool) -> AnswerKeyBindingSummary {
        let groups = groups(for: key)
        var summary = AnswerKeyBindingSummary()
        for problem in problems where !problem.isDeleted {
            summary.total += 1
            var official: String?
            switch resolve(number: problem.number, pageIndex: problem.pageIndex, groups: groups, pageOffset: key.pageOffset) {
            case .bound(let entry):
                if AnswerKey.isReferenceOnly(entry.answer) {
                    summary.referenceOnly += 1
                } else {
                    official = entry.answer.trimmingCharacters(in: .whitespacesAndNewlines)
                    summary.bound += 1
                }
            case .notInKey:
                summary.notInKey += 1
            case .duplicateHeld:
                summary.duplicateHeld += 1
            }
            if apply && problem.officialAnswer != official {
                problem.officialAnswer = official
            }
        }
        return summary
    }
}
