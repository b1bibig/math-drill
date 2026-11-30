import Foundation

/// UserDefaults keys shared by `@AppStorage` in views and non-view code. No secrets here.
enum PrefKey {
    static let baseURL = "api.baseURL"
    static let ocrModel = "api.ocrModel"
    static let tutorModel = "api.tutorModel"
    /// Optional high-end model (e.g. Opus) used only from explicit "정밀" buttons; empty = unused.
    static let deepModel = "api.deepModel"
    static let fastGradeWithOCRModel = "grading.fastWithOCRModel"

    static let overtimeDefaultMinutes = "study.overtimeDefaultMinutes"
    static let overtimeMultiStepMinutes = "study.overtimeMultiStepMinutes"
    static let sendOCRTextOnly = "tutor.sendOCRTextOnly"
    static let excludeHighlighterInGrading = "grading.excludeHighlighter"
    static let allowFingerDrawing = "solve.allowFingerDrawing"
    static let showTimer = "solve.showTimer"
    static let problemPaneHeight = "solve.problemPaneHeight"

    static let breakEnabled = "break.enabled"
    static let breakUnit = "break.unit"
    static let breakInterval = "break.interval"
    static let breakMinutes = "break.minutes"
    static let breakForceLock = "break.forceLock"
    static let breakReportCount = "break.reportCount"
    /// Break end time (seconds since 1970) so the countdown survives backgrounding and relaunch.
    static let breakEndsAt = "break.endsAt"
    static let breakReportAttemptIDs = "break.reportAttemptIDs"
}

enum AppPreferences {
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            PrefKey.baseURL: "",
            PrefKey.ocrModel: "",
            PrefKey.tutorModel: "",
            PrefKey.deepModel: "",
            PrefKey.fastGradeWithOCRModel: true,
            PrefKey.overtimeDefaultMinutes: 3,
            PrefKey.overtimeMultiStepMinutes: 8,
            PrefKey.sendOCRTextOnly: false,
            PrefKey.excludeHighlighterInGrading: true,
            PrefKey.allowFingerDrawing: false,
            PrefKey.showTimer: true,
            PrefKey.problemPaneHeight: 320.0,
            PrefKey.breakEnabled: false,
            PrefKey.breakUnit: BreakUnit.problems.rawValue,
            PrefKey.breakInterval: 5,
            PrefKey.breakMinutes: 5,
            PrefKey.breakForceLock: false,
            PrefKey.breakReportCount: 5
        ])
    }

    private static var defaults: UserDefaults { .standard }

    static var ocrModel: String {
        (defaults.string(forKey: PrefKey.ocrModel) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var tutorModel: String {
        (defaults.string(forKey: PrefKey.tutorModel) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var deepModel: String {
        (defaults.string(forKey: PrefKey.deepModel) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var fastGradeWithOCRModel: Bool { defaults.bool(forKey: PrefKey.fastGradeWithOCRModel) }

    static var sendOCRTextOnly: Bool { defaults.bool(forKey: PrefKey.sendOCRTextOnly) }
    static var excludeHighlighterInGrading: Bool { defaults.bool(forKey: PrefKey.excludeHighlighterInGrading) }

    static var breakEnabled: Bool { defaults.bool(forKey: PrefKey.breakEnabled) }
    static var breakUnit: BreakUnit {
        BreakUnit(rawValue: defaults.string(forKey: PrefKey.breakUnit) ?? "") ?? .problems
    }
    static var breakInterval: Int { max(1, defaults.integer(forKey: PrefKey.breakInterval)) }
    static var breakMinutes: Int { max(1, defaults.integer(forKey: PrefKey.breakMinutes)) }
    static var breakHardLock: Bool { defaults.bool(forKey: PrefKey.breakForceLock) }
    static var breakReportCount: Int { max(1, defaults.integer(forKey: PrefKey.breakReportCount)) }

    static func overtimeLimitSeconds(isMultiStep: Bool) -> Double {
        let key = isMultiStep ? PrefKey.overtimeMultiStepMinutes : PrefKey.overtimeDefaultMinutes
        let minutes = max(1, defaults.integer(forKey: key))
        return Double(minutes) * 60
    }
}

/// Normalizes user-entered base URLs so both "https://host" and "https://host/v1/chat/completions" work.
enum BaseURLNormalizer {
    struct Result {
        let baseURL: URL
        let isPlainHTTP: Bool

        var chatCompletionsURL: URL {
            baseURL.appendingPathComponent("chat").appendingPathComponent("completions")
        }
    }

    static func normalize(_ raw: String) -> Result? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        for suffix in ["/chat/completions", "/completions"] where text.lowercased().hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
        }
        while text.hasSuffix("/") { text.removeLast() }

        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        // Bare host → append the conventional /v1; any explicit path (e.g. /v1, /api/v1, /v1beta/openai) is kept.
        if components.path.isEmpty || components.path == "/" {
            components.path = "/v1"
        }
        guard let url = components.url else { return nil }
        return Result(baseURL: url, isPlainHTTP: scheme == "http")
    }
}

struct APIConfiguration {
    let endpoint: BaseURLNormalizer.Result
    let apiKey: String

    enum ConfigurationError: LocalizedError {
        case missingBaseURL
        case missingAPIKey
        case missingModel(String)

        var errorDescription: String? {
            switch self {
            case .missingBaseURL: return "설정에서 API 주소(baseURL)를 입력하세요."
            case .missingAPIKey: return "설정에서 API 키를 저장하세요."
            case .missingModel(let role): return "설정에서 \(role) 모델 이름을 입력하세요."
            }
        }
    }

    static func current() throws -> APIConfiguration {
        let raw = UserDefaults.standard.string(forKey: PrefKey.baseURL) ?? ""
        guard let endpoint = BaseURLNormalizer.normalize(raw) else { throw ConfigurationError.missingBaseURL }
        guard let key = KeychainStore.loadAPIKey() else { throw ConfigurationError.missingAPIKey }
        return APIConfiguration(endpoint: endpoint, apiKey: key)
    }

    static func requireOCRModel() throws -> String {
        let model = AppPreferences.ocrModel
        guard !model.isEmpty else { throw ConfigurationError.missingModel("OCR") }
        return model
    }

    static func requireTutorModel() throws -> String {
        let model = AppPreferences.tutorModel
        guard !model.isEmpty else { throw ConfigurationError.missingModel("튜터") }
        return model
    }

    /// The optional deep model; nil means the "정밀" buttons stay hidden.
    static func deepModelIfSet() -> String? {
        let model = AppPreferences.deepModel
        return model.isEmpty ? nil : model
    }
}
