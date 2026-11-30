import Foundation

/// Local, model-free comparison of a final answer with the official one.
/// Pure functions so the fast grading path can decide "equal" without trusting any model's judgement.
enum AnswerMatcher {
    enum Outcome: Equatable {
        case equal
        case different
        case undecidable
    }

    /// Exact rational number; enough for integers, fractions and finite decimals.
    struct Rational: Equatable {
        let numerator: Int64
        let denominator: Int64

        init?(_ numerator: Int64, _ denominator: Int64) {
            guard denominator != 0 else { return nil }
            let sign: Int64 = denominator < 0 ? -1 : 1
            let divisor = Rational.gcd(Swift.abs(numerator), Swift.abs(denominator))
            self.numerator = sign * numerator / max(divisor, 1)
            self.denominator = sign * denominator / max(divisor, 1)
        }

        private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
            var (x, y) = (a, b)
            while y != 0 { (x, y) = (y, x % y) }
            return x
        }
    }

    enum Value: Equatable {
        case number(Rational)
        /// ㄱ/ㄴ/ㄷ combination answers; order and separators do not matter.
        case choiceSet(Set<Unicode.Scalar>)
        case text(String)

        var kind: Int {
            switch self {
            case .number: return 0
            case .choiceSet: return 1
            case .text: return 2
            }
        }
    }

    // MARK: - Public API

    static func compare(_ official: String, _ extracted: String) -> Outcome {
        let lhs = parse(official)
        let rhs = parse(extracted)
        if case .text(let a) = lhs, a.isEmpty { return .undecidable }
        if case .text(let b) = rhs, b.isEmpty { return .undecidable }

        switch (lhs, rhs) {
        case (.number(let a), .number(let b)):
            return a == b ? .equal : .different
        case (.choiceSet(let a), .choiceSet(let b)):
            return a == b ? .equal : .different
        default:
            if canonical(official) == canonical(extracted) { return .equal }
            return .undecidable
        }
    }

    /// Format hint for the blind OCR pass, derived from the official answer without revealing it.
    static func formatHint(for official: String) -> String {
        let raw = official.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.unicodeScalars.contains(where: { (0x2460...0x2473).contains($0.value) }) {
            return "객관식 번호(1~5)"
        }
        switch parse(raw) {
        case .number(let value):
            return value.denominator == 1 ? "정수" : "분수·식"
        case .choiceSet:
            return "ㄱㄴㄷ 조합"
        case .text:
            return "분수·식"
        }
    }

    // MARK: - Normalization

    /// NFKC (①→1, ½→1/2), unicode minus → "-", no `$`, `\left`, `\right`, spacing commands or whitespace,
    /// no trailing "번" or ".", `\dfrac`/`\tfrac` → `\frac`, one level of `\frac{a}{b}` → `a/b`,
    /// `√x` and `\sqrt{x}` → `sqrt(x)`, a single leading "x=" or "답:" dropped.
    static func canonical(_ raw: String) -> String {
        var text = raw.precomposedStringWithCompatibilityMapping
        let replacements: [(String, String)] = [
            ("\u{2044}", "/"), ("\u{2215}", "/"), ("÷", "/"),
            ("\u{2212}", "-"), ("–", "-"), ("—", "-"),
            ("$", ""), ("\\left", ""), ("\\right", ""),
            ("\\,", ""), ("\\;", ""), ("\\:", ""), ("\\!", ""), ("\\ ", ""),
            ("\\displaystyle", ""), ("\\dfrac", "\\frac"), ("\\tfrac", "\\frac"),
            ("\\pi", "π"), ("\\times", "×"), ("\\cdot", "·")
        ]
        for (target, replacement) in replacements {
            text = text.replacingOccurrences(of: target, with: replacement)
        }
        text.removeAll { $0.isWhitespace }

        for prefix in ["정답:", "정답", "답:", "답="] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
            break
        }
        if let range = text.range(of: #"^[A-Za-z]="#, options: .regularExpression),
           text.filter({ $0 == "=" }).count == 1 {
            text.removeSubrange(range)
        }

        var trimmed = true
        while trimmed && !text.isEmpty {
            trimmed = false
            for suffix in ["번", "."] where text.hasSuffix(suffix) {
                text.removeLast()
                trimmed = true
            }
        }

        text = replaceFrac(text)
        text = replaceSqrt(text)
        return text
    }

    /// `\frac{a}{b}` and `\frac12` → `a/b`; non-atomic parts keep parentheses so `\frac{1+x}{2}` → `(1+x)/2`.
    private static func replaceFrac(_ input: String) -> String {
        let chars = Array(input)
        let command = Array("\\frac")
        var index = 0
        var output = ""
        while index < chars.count {
            if index + command.count <= chars.count, Array(chars[index..<index + command.count]) == command {
                if let numerator = argument(chars, from: index + command.count),
                   let denominator = argument(chars, from: numerator.next) {
                    output += atomOrGroup(numerator.body) + "/" + atomOrGroup(denominator.body)
                    index = denominator.next
                    continue
                }
            }
            output.append(chars[index])
            index += 1
        }
        return output
    }

    /// `√3`, `√(x+1)`, `\sqrt{3}`, `\sqrt3` → `sqrt(3)`, `sqrt(x+1)`.
    private static func replaceSqrt(_ input: String) -> String {
        let chars = Array(input)
        let command = Array("\\sqrt")
        var index = 0
        var output = ""
        while index < chars.count {
            var bodyStart: Int?
            if chars[index] == "√" {
                bodyStart = index + 1
            } else if index + command.count <= chars.count, Array(chars[index..<index + command.count]) == command {
                bodyStart = index + command.count
            }
            if let start = bodyStart {
                if let group = argument(chars, from: start) {
                    output += "sqrt(" + group.body + ")"
                    index = group.next
                    continue
                }
                // √ followed by a bare number or letter run (√12, √x).
                var end = start
                while end < chars.count, chars[end].isNumber || chars[end].isLetter || chars[end] == "." { end += 1 }
                if end > start {
                    output += "sqrt(" + String(chars[start..<end]) + ")"
                    index = end
                    continue
                }
            }
            output.append(chars[index])
            index += 1
        }
        return output
    }

    /// A `{...}` / `(...)` group (balanced) or a single character.
    private static func argument(_ chars: [Character], from start: Int) -> (body: String, next: Int)? {
        guard start < chars.count else { return nil }
        let open = chars[start]
        let close: Character? = open == "{" ? "}" : (open == "(" ? ")" : nil)
        guard let close else {
            guard open.isNumber || open.isLetter else { return nil }
            return (body: String(open), next: start + 1)
        }
        var depth = 0
        var index = start
        while index < chars.count {
            if chars[index] == open { depth += 1 }
            if chars[index] == close {
                depth -= 1
                if depth == 0 {
                    return (body: String(chars[(start + 1)..<index]), next: index + 1)
                }
            }
            index += 1
        }
        return nil
    }

    private static func atomOrGroup(_ text: String) -> String {
        let isAtom = text.allSatisfy { $0.isNumber || $0.isLetter || $0 == "." || $0 == "π" }
            || (text.hasPrefix("-") && text.dropFirst().allSatisfy { $0.isNumber || $0 == "." })
        return isAtom ? text : "(" + text + ")"
    }

    // MARK: - Parsing

    /// NFKC turns compatibility jamo (ㄱ, ㉠) into conjoining jamo, so compare in that form. Works on scalars:
    /// a run of conjoining jamo ("ᄀᄃ") is a single grapheme `Character`, which would hide the letters.
    private static let choiceScalars: Set<Unicode.Scalar> = Set("ㄱㄴㄷㄹㅁㅂ".precomposedStringWithCompatibilityMapping.unicodeScalars)
    private static let choiceSeparators: Set<Unicode.Scalar> = Set(",、·/와과및&+".precomposedStringWithCompatibilityMapping.unicodeScalars)

    static func parse(_ raw: String) -> Value {
        let text = canonical(raw)
        if let number = parseNumber(text) { return .number(number) }

        let letters = text.unicodeScalars.filter { !choiceSeparators.contains($0) }
        if !letters.isEmpty, letters.allSatisfy({ choiceScalars.contains($0) }) {
            return .choiceSet(Set(letters))
        }
        return .text(text.lowercased())
    }

    /// Integers, decimals and simple fractions (`-1/2`, `(-1)/2`, `-(1/2)`, `1/-2`).
    static func parseNumber(_ raw: String) -> Rational? {
        var text = raw
        while text.hasPrefix("(") && text.hasSuffix(")") && text.count > 2
                && !text.dropFirst().dropLast().contains(where: { $0 == "(" || $0 == ")" }) {
            text = String(text.dropFirst().dropLast())
        }
        var sign: Int64 = 1
        if text.hasPrefix("+") { text.removeFirst() }
        if text.hasPrefix("-") {
            sign = -1
            text.removeFirst()
            if text.hasPrefix("(") && text.hasSuffix(")") {
                text = String(text.dropFirst().dropLast())
            }
        }

        let pieces = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch pieces.count {
        case 1:
            guard let value = decimal(pieces[0]) else { return nil }
            return Rational(sign * value.numerator, value.denominator)
        case 2:
            guard let top = decimal(unwrapParens(pieces[0])),
                  let bottom = decimal(unwrapParens(pieces[1])),
                  bottom.numerator != 0 else { return nil }
            return Rational(sign * top.numerator * bottom.denominator, top.denominator * bottom.numerator)
        default:
            return nil
        }
    }

    private static func unwrapParens(_ text: String) -> String {
        if text.hasPrefix("(") && text.hasSuffix(")") && text.count > 2 {
            return String(text.dropFirst().dropLast())
        }
        return text
    }

    /// "-12", "0.5", ".5" → exact rational; at most 9 digits so cross-multiplying fractions never overflows Int64.
    private static func decimal(_ raw: String) -> Rational? {
        var text = raw
        var sign: Int64 = 1
        if text.hasPrefix("-") {
            sign = -1
            text.removeFirst()
        } else if text.hasPrefix("+") {
            text.removeFirst()
        }
        guard !text.isEmpty, text.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." }) else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let whole = String(parts[0])
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard !(whole.isEmpty && fraction.isEmpty), whole.count + fraction.count <= 9 else { return nil }
        let digits = (whole.isEmpty ? "0" : whole) + fraction
        guard let value = Int64(digits) else { return nil }
        var denominator: Int64 = 1
        for _ in 0..<fraction.count { denominator *= 10 }
        return Rational(sign * value, denominator)
    }
}
