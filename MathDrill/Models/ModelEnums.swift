import Foundation
import CoreGraphics

// SwiftData stores these as raw String/Int columns; never persist the enum type itself.

enum BookSourceKind: String, CaseIterable {
    case importedPDF
    case scannedPDF
    /// v1.1 A4 PDF typeset from photos by the OCR model (photo recon). Clean vector pages: never whitened.
    case reconstructedPDF
}

enum ProblemSource: String, CaseIterable {
    case manualCrop
    case aiSegmented
}

enum Verdict: String, CaseIterable {
    case correct
    case partial
    case wrong
}

enum ReviewReason: String, CaseIterable {
    case wrong
    case partial
    case uneasy
    case overtime
    /// v1.0: work stopped before a final answer.
    case unfinished
    /// v1.0: correct, but only after the level-3 hint.
    case hinted
}

enum APICallPurpose: String, CaseIterable {
    case connectionTest
    case segmentation
    case ocr
    case hint
    case grading
    case answerKey
    case fastGrading
    case deepGrading
    case deepHint
    // v1.0 page workflow
    case pageExtract
    case pageGrading
    case pageDeepGrading
    case pageHint
    case pageDeepHint
    // v1.1 curriculum harness (raw values are stored in TokenUsageLog: never rename or delete)
    case tocExtract
    case curriculumPlan
    case variantGenerate
    case variantVerify
    case variantExtract
    case variantGrading
    case examAnalysis
    case examSummary
    case problemRecon
    case problemReconDeep
    case curriculumChat

    var label: String {
        switch self {
        case .connectionTest: return "연결 테스트"
        case .segmentation: return "문제 분할"
        case .ocr: return "OCR"
        case .hint: return "힌트"
        case .grading: return "채점"
        case .answerKey: return "정답표 추출"
        case .fastGrading: return "빠른 채점"
        case .deepGrading: return "정밀 채점"
        case .deepHint: return "정밀 힌트"
        case .pageExtract: return "페이지 답 추출"
        case .pageGrading: return "페이지 채점"
        case .pageDeepGrading: return "페이지 정밀 채점"
        case .pageHint: return "페이지 힌트"
        case .pageDeepHint: return "페이지 정밀 힌트"
        case .tocExtract: return "목차 추출"
        case .curriculumPlan: return "커리 생성"
        case .variantGenerate: return "변형 문제 생성"
        case .variantVerify: return "변형 정답 검산"
        case .variantExtract: return "변형 답 추출"
        case .variantGrading: return "변형 채점"
        case .examAnalysis: return "기출 분석"
        case .examSummary: return "기출 경향 요약"
        case .problemRecon: return "문제 재구성"
        case .problemReconDeep: return "정밀 재구성"
        case .curriculumChat: return "커리 코치"
        }
    }
}

/// What a book is for in the exam curriculum (v1.1). Stored as `StudyBook.roleRaw`.
enum BookRole: String, CaseIterable {
    /// The exam pool: problems the school says it draws from (e.g. 10 printed problems, 6 on the exam).
    case honeypot
    /// Type drill books (유형서, 쎈 B).
    case drill
    /// The school's past exams.
    case pastExam
    /// Concept books and other references.
    case reference

    var label: String {
        switch self {
        case .honeypot: return "허니팟"
        case .drill: return "유형서"
        case .pastExam: return "학교 기출"
        case .reference: return "개념·보조"
        }
    }

    var detail: String {
        switch self {
        case .honeypot: return "필수 출제풀 (시험에 그대로·변형 출제)"
        case .drill: return "유형서 · 쎈 B 등 반복 훈련"
        case .pastExam: return "학교 기출 (출제 경향 분석용)"
        case .reference: return "개념서 · 보조 자료"
        }
    }

    /// Short tag the curriculum prompt uses.
    var promptTag: String { rawValue }
}

/// Which grading path produced an attempt's result.
enum GradingTier: String, CaseIterable {
    /// OCR model read the final answer and it matched the official answer locally; the work itself was not reviewed.
    case fast
    case tutor
    case deep

    var label: String {
        switch self {
        case .fast: return "빠른 채점"
        case .tutor: return "튜터 채점"
        case .deep: return "정밀 채점"
        }
    }
}

enum BreakUnit: String, CaseIterable {
    case problems
    case pages

    var label: String {
        switch self {
        case .problems: return "문제"
        case .pages: return "페이지"
        }
    }
}

/// Bounding box in page-normalized units (0...1000, top-left origin).
struct NormalizedRect: Codable, Equatable {
    var x0: Double
    var y0: Double
    var x1: Double
    var y1: Double

    static let scale: Double = 1000

    var width: Double { x1 - x0 }
    var height: Double { y1 - y0 }

    func clamped() -> NormalizedRect {
        let a = min(max(min(x0, x1), 0), NormalizedRect.scale)
        let b = min(max(min(y0, y1), 0), NormalizedRect.scale)
        let c = min(max(max(x0, x1), 0), NormalizedRect.scale)
        let d = min(max(max(y0, y1), 0), NormalizedRect.scale)
        return NormalizedRect(x0: a, y0: b, x1: c, y1: d)
    }

    func padded(by fraction: Double) -> NormalizedRect {
        let pad = NormalizedRect.scale * fraction
        return NormalizedRect(x0: x0 - pad, y0: y0 - pad, x1: x1 + pad, y1: y1 + pad).clamped()
    }

    func pixelRect(in size: CGSize) -> CGRect {
        let s = NormalizedRect.scale
        return CGRect(
            x: x0 / s * size.width,
            y: y0 / s * size.height,
            width: width / s * size.width,
            height: height / s * size.height
        )
    }

    static func fromPixelRect(_ rect: CGRect, in size: CGSize) -> NormalizedRect {
        guard size.width > 0, size.height > 0 else { return NormalizedRect(x0: 0, y0: 0, x1: 0, y1: 0) }
        let s = NormalizedRect.scale
        return NormalizedRect(
            x0: Double(rect.minX / size.width) * s,
            y0: Double(rect.minY / size.height) * s,
            x1: Double(rect.maxX / size.width) * s,
            y1: Double(rect.maxY / size.height) * s
        ).clamped()
    }

    var jsonString: String {
        guard let data = try? JSONEncoder().encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ json: String) -> NormalizedRect? {
        try? JSONDecoder().decode(NormalizedRect.self, from: Data(json.utf8))
    }
}

enum JSONStringCoding {
    static func encode(_ strings: [String]) -> String {
        guard let data = try? JSONEncoder().encode(strings) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decodeStrings(_ json: String?) -> [String] {
        guard let json, let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }
}
