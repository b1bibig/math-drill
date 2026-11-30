import Foundation

/// Decodes either a JSON string or number (models emit `"number": 12` as often as `"12"`).
struct FlexibleString: Decodable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            value = string
        } else if let int = try? container.decode(Int.self) {
            value = String(int)
        } else if let double = try? container.decode(Double.self) {
            value = String(double)
        } else if let flag = try? container.decode(Bool.self) {
            value = flag ? "true" : "false"
        } else {
            value = ""
        }
    }
}

/// Type-tolerant field readers for model replies (relays and models vary in what they emit).
enum LenientField {
    /// Trimmed string, numbers rendered as text; nil when missing or blank.
    static func string<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> String? {
        guard let raw = (try? container.decodeIfPresent(FlexibleString.self, forKey: key))?.value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Accepts true/false, "true"/"yes"/"예", or 1/0.
    static func bool<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K, default fallback: Bool = false) -> Bool {
        if let flag = try? container.decodeIfPresent(Bool.self, forKey: key) {
            return flag
        }
        guard let text = string(container, key)?.lowercased() else { return fallback }
        if ["true", "yes", "1", "예", "y"].contains(text) { return true }
        if ["false", "no", "0", "아니오", "n"].contains(text) { return false }
        return fallback
    }

    /// A string array, or one comma-separated string.
    static func strings<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> [String] {
        var values: [String] = []
        if let array = try? container.decodeIfPresent([FlexibleString].self, forKey: key) {
            values = array.map { $0.value }
        } else if let joined = string(container, key) {
            values = joined.split(separator: ",").map { String($0) }
        }
        return values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// `[x0,y0,x1,y1]` (numbers or numeric strings) or `{"x0":…}`; nil when missing, malformed or empty.
    static func rect<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> NormalizedRect? {
        var rect: NormalizedRect?
        if let numbers = try? container.decodeIfPresent([Double].self, forKey: key), numbers.count == 4 {
            rect = NormalizedRect(x0: numbers[0], y0: numbers[1], x1: numbers[2], y1: numbers[3])
        } else if let texts = try? container.decodeIfPresent([FlexibleString].self, forKey: key), texts.count == 4 {
            let numbers = texts.compactMap { Double($0.value.trimmingCharacters(in: .whitespaces)) }
            if numbers.count == 4 {
                rect = NormalizedRect(x0: numbers[0], y0: numbers[1], x1: numbers[2], y1: numbers[3])
            }
        } else if let object = try? container.decodeIfPresent(NormalizedRect.self, forKey: key) {
            rect = object
        }
        guard let clamped = rect?.clamped(), clamped.width >= 1, clamped.height >= 1 else { return nil }
        return clamped
    }
}

enum ModelText {
    /// Strips a wrapping ```markdown fence if the model added one.
    static func cleaned(_ text: String) -> String {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```") {
            if let newline = body.firstIndex(of: "\n") {
                body = String(body[body.index(after: newline)...])
            }
            if body.hasSuffix("```") {
                body = String(body.dropLast(3))
            }
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
