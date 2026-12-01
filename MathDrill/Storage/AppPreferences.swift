import Foundation

/// UserDefaults keys shared by `@AppStorage` in views and non-view code. No secrets here.
enum PrefKey {
    static let baseURL = "api.baseURL"
    static let ocrModel = "api.ocrModel"
    static let tutorModel = "api.tutorModel"
    /// Optional high-end model (e.g. Opus) used only from explicit "정밀" buttons; empty = unused.
    static let deepModel = "api.deepModel"

    static let overtimeDefaultMinutes = "study.overtimeDefaultMinutes"
    static let overtimeMultiStepMinutes = "study.overtimeMultiStepMinutes"
    static let excludeHighlighterInGrading = "grading.excludeHighlighter"
    /// v0.x setting, read once by `migrateIfNeeded()`.
    static let allowFingerDrawing = "solve.allowFingerDrawing"
    static let showTimer = "solve.showTimer"

    static let breakEnabled = "break.enabled"
    static let breakInterval = "break.interval"
    static let breakMinutes = "break.minutes"
    static let breakForceLock = "break.forceLock"
    static let breakReportCount = "break.reportCount"
    /// Break end time (seconds since 1970) so the countdown survives backgrounding and relaunch.
    static let breakEndsAt = "break.endsAt"
    /// v0.x per-problem break report; only cleared now.
    static let breakReportAttemptIDs = "break.reportAttemptIDs"

    // v1.0 PDF workbook
    /// `CanvasInputMode` raw value.
    static let canvasInputMode = "canvas.inputMode"
    /// Shows the on-canvas input diagnostics HUD (touch type, drawing policy, zoom, stroke count).
    static let canvasShowDiagnostics = "canvas.showDiagnostics"
    /// Drops red ink from grading images (for students who mark their own work in red).
    static let excludeRedInkInGrading = "grading.excludeRedInk"
    /// O/△/X badges drawn on the PDF page after grading.
    static let workbookShowBadges = "workbook.showBadges"
    /// `PageWork.id`s of the pages finished just before the current break.
    static let breakReportPageIDs = "break.reportPageIDs"

    // v1.1 curriculum harness
    /// Blind second solve of every generated variant before it is shown (on by default).
    static let variantVerifyAnswers = "variant.verifyAnswers"
    /// `"<planID>|yyyy-MM-dd"` of the last automatic re-plan attempt, so a failing call is not retried
    /// every time the tab appears.
    static let curriculumLastAutoAttempt = "curriculum.lastAutoAttempt"

    // One-time migrations
    static let migratedInputModeV1 = "migration.v1.inputMode"
    static let storeBackedUpPreV1 = "migration.v1.storeBackup"
    static let storeBackedUpPreV11 = "migration.v1_1.storeBackup"
    /// ExamPlan gained `scheduleNotes` / `dailyScheduleJSON` (coach chat).
    static let storeBackedUpPreV11b = "migration.v1_1b.storeBackup"
}

/// How the workbook canvas treats finger vs. Apple Pencil input.
enum CanvasInputMode: String, CaseIterable {
    /// Any input draws until an Apple Pencil touch is seen on this screen; then pencil only (fingers scroll).
    /// Resets every time the workbook opens, so a third-party stylus (reported as a finger) is never locked out.
    case auto
    case pencilOnly
    case anyInput

    var label: String {
        switch self {
        case .auto: return "자동"
        case .pencilOnly: return "펜슬 전용"
        case .anyInput: return "손가락 허용"
        }
    }
}

enum AppPreferences {
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            PrefKey.baseURL: "",
            PrefKey.ocrModel: "",
            PrefKey.tutorModel: "",
            PrefKey.deepModel: "",
            PrefKey.overtimeDefaultMinutes: 3,
            PrefKey.overtimeMultiStepMinutes: 8,
            PrefKey.excludeHighlighterInGrading: true,
            PrefKey.allowFingerDrawing: false,
            PrefKey.showTimer: true,
            PrefKey.breakEnabled: false,
            PrefKey.breakInterval: 5,
            PrefKey.breakMinutes: 5,
            PrefKey.breakForceLock: false,
            PrefKey.breakReportCount: 5,
            PrefKey.canvasInputMode: CanvasInputMode.auto.rawValue,
            PrefKey.canvasShowDiagnostics: false,
            PrefKey.excludeRedInkInGrading: false,
            PrefKey.workbookShowBadges: true,
            PrefKey.variantVerifyAnswers: true
        ])
    }

    /// One-time preference moves for v1.0. Call after `registerDefaults()`.
    static func migrateIfNeeded() {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: PrefKey.migratedInputModeV1) {
            // Registered default is false, so only an explicit "finger drawing on" carries over.
            if defaults.bool(forKey: PrefKey.allowFingerDrawing) {
                defaults.set(CanvasInputMode.anyInput.rawValue, forKey: PrefKey.canvasInputMode)
            }
            defaults.set(true, forKey: PrefKey.migratedInputModeV1)
        }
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

    static var excludeHighlighterInGrading: Bool { defaults.bool(forKey: PrefKey.excludeHighlighterInGrading) }

    static var breakEnabled: Bool { defaults.bool(forKey: PrefKey.breakEnabled) }
    static var breakInterval: Int { max(1, defaults.integer(forKey: PrefKey.breakInterval)) }
    static var breakMinutes: Int { max(1, defaults.integer(forKey: PrefKey.breakMinutes)) }
    static var breakHardLock: Bool { defaults.bool(forKey: PrefKey.breakForceLock) }
    static var breakReportCount: Int { max(1, defaults.integer(forKey: PrefKey.breakReportCount)) }

    static var canvasInputMode: CanvasInputMode {
        CanvasInputMode(rawValue: defaults.string(forKey: PrefKey.canvasInputMode) ?? "") ?? .auto
    }
    static var excludeRedInkInGrading: Bool { defaults.bool(forKey: PrefKey.excludeRedInkInGrading) }

    static func overtimeLimitSeconds(isMultiStep: Bool) -> Double {
        let key = isMultiStep ? PrefKey.overtimeMultiStepMinutes : PrefKey.overtimeDefaultMinutes
        let minutes = max(1, defaults.integer(forKey: key))
        return Double(minutes) * 60
    }

    /// v1.1: a book's own target (`StudyBook.targetSecondsPerProblem`) replaces the global limit for
    /// choice / short problems; essays get max(global essay limit, target x 2).
    static func overtimeLimitSeconds(isMultiStep: Bool, bookTarget: Double?) -> Double {
        guard let bookTarget, bookTarget > 0 else { return overtimeLimitSeconds(isMultiStep: isMultiStep) }
        if isMultiStep {
            return max(overtimeLimitSeconds(isMultiStep: true), bookTarget * 2)
        }
        return bookTarget
    }

    static var variantVerifyAnswers: Bool { defaults.bool(forKey: PrefKey.variantVerifyAnswers) }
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
