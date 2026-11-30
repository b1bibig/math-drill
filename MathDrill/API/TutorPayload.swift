import Foundation
import UIKit
import PencilKit

/// Builds the problem + handwriting parts shared by hints and grading.
enum TutorPayload {
    enum PayloadError: LocalizedError {
        case missingProblemImage

        var errorDescription: String? {
            switch self {
            case .missingProblemImage: return "문제 이미지를 불러오지 못했습니다."
            }
        }
    }

    /// The problem image is the default; OCR text replaces it only when the user opted in,
    /// the text exists, and the problem has no diagram that text would lose.
    static func usesOCRText(for problem: ProblemItem) -> Bool {
        guard AppPreferences.sendOCRTextOnly, !problem.hasDiagram else { return false }
        let text = (problem.latexMarkdown ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty
    }

    static func problemParts(for problem: ProblemItem) throws -> [ChatContentPart] {
        if usesOCRText(for: problem), let text = problem.latexMarkdown {
            return [.text("[문제 (OCR 텍스트)]\n" + text.trimmingCharacters(in: .whitespacesAndNewlines))]
        }
        guard let data = FileStore.read(problem.imageRelativePath),
              let image = UIImage(data: data),
              let jpeg = ImageEncoder.jpegData(image) else {
            throw PayloadError.missingProblemImage
        }
        return [.text("[문제 이미지]"), .jpeg(jpeg)]
    }

    /// Empty when there is no ink to send.
    static func handwritingParts(from drawing: PKDrawing) -> [ChatContentPart] {
        guard !drawing.strokes.isEmpty,
              let jpeg = DrawingExporter.gradingJPEG(from: drawing,
                                                     excludeHighlighter: AppPreferences.excludeHighlighterInGrading) else {
            return []
        }
        return [.text("[학생 필기 이미지]"), .jpeg(jpeg)]
    }
}
