import Foundation
import SwiftData
import UIKit

/// One rectangle in the page editor; `problemID` is set when it mirrors an already-saved problem.
struct EditableRegion: Identifiable, Equatable {
    let id: UUID
    var problemID: UUID?
    var rect: NormalizedRect
    var number: String
    var latexMarkdown: String?
    var isMultiStep: Bool
    var hasDiagram: Bool
    var source: ProblemSource
    var rectChanged: Bool

    init(problem: ProblemItem) {
        id = UUID()
        problemID = problem.id
        rect = problem.bbox
        number = problem.number
        latexMarkdown = problem.latexMarkdown
        isMultiStep = problem.isMultiStep
        hasDiagram = problem.hasDiagram
        source = problem.source
        rectChanged = false
    }

    init(candidate: SegmentCandidate) {
        id = candidate.id
        problemID = nil
        rect = candidate.rect
        number = candidate.number
        latexMarkdown = candidate.latexMarkdown
        isMultiStep = candidate.isMultiStep
        hasDiagram = candidate.hasDiagram
        source = .aiSegmented
        rectChanged = true
    }

    init(manualRect: NormalizedRect, number: String) {
        id = UUID()
        problemID = nil
        rect = manualRect
        self.number = number
        latexMarkdown = nil
        isMultiStep = false
        hasDiagram = false
        source = .manualCrop
        rectChanged = true
    }
}

enum ProblemCropService {
    static let cropJPEGQuality: CGFloat = 0.85

    static func pageImage(for book: StudyBook, pageIndex: Int, whitened: Bool = false) async -> UIImage? {
        await PageImageStore.shared.image(pdfRelativePath: book.pdfRelativePath,
                                          cacheKey: book.id.uuidString,
                                          pageIndex: pageIndex,
                                          longSide: PageImageStore.pageLongSide,
                                          whitened: whitened)
    }

    /// Pads the model's approximate boxes and snaps their edges to whitespace.
    static func refine(_ candidates: [SegmentCandidate], pageImage: UIImage) -> [SegmentCandidate] {
        let snapper = InkProjectionSnapper(image: pageImage)
        return candidates.map { candidate in
            var refined = candidate
            let padded = candidate.rect.padded(by: PageSegmenter.paddingFraction)
            refined.rect = snapper?.snap(padded) ?? padded
            return refined
        }
    }

    static func saveCrop(from pageImage: UIImage, rect: NormalizedRect) throws -> String {
        guard let cropped = ImageCropper.crop(pageImage, to: rect),
              let data = cropped.jpegData(compressionQuality: cropJPEGQuality) else {
            throw CropError.cropFailed
        }
        let relativePath = FileStore.newRelativePath(in: .problems, fileExtension: "jpg")
        try FileStore.write(data, to: relativePath)
        return relativePath
    }

    enum CropError: LocalizedError {
        case cropFailed

        var errorDescription: String? { "선택한 영역을 잘라낼 수 없습니다. 영역을 조금 더 크게 잡아 보세요." }
    }

    /// Writes editor state back: updates moved/edited problems, creates new ones, deletes removed ones.
    static func apply(regions: [EditableRegion],
                      book: StudyBook,
                      pageIndex: Int,
                      pageImage: UIImage,
                      context: ModelContext) throws {
        let existing = book.problems(onPage: pageIndex)
        let keptIDs = Set(regions.compactMap { $0.problemID })

        for problem in existing where !keptIDs.contains(problem.id) {
            BookFileCleaner.deleteFiles(of: problem)
            context.delete(problem)
        }

        for region in regions {
            if let problemID = region.problemID,
               let problem = existing.first(where: { $0.id == problemID }) {
                try update(problem, from: region, pageImage: pageImage)
            } else {
                let problem = try makeProblem(from: region, pageIndex: pageIndex, pageImage: pageImage, isReviewed: true)
                context.insert(problem)
                problem.book = book
            }
        }
        // Numbers may have changed or problems appeared: rebind the whole book from its answer key.
        AnswerKeyBinder.rebindAll(book: book)
        try context.save()
    }

    static func makeProblem(from region: EditableRegion,
                            pageIndex: Int,
                            pageImage: UIImage,
                            isReviewed: Bool) throws -> ProblemItem {
        let path = try saveCrop(from: pageImage, rect: region.rect)
        return ProblemItem(pageIndex: pageIndex,
                           number: region.number,
                           bbox: region.rect,
                           imageRelativePath: path,
                           source: region.source,
                           latexMarkdown: region.latexMarkdown,
                           isMultiStep: region.isMultiStep,
                           hasDiagram: region.hasDiagram,
                           isReviewed: isReviewed)
    }

    private static func update(_ problem: ProblemItem, from region: EditableRegion, pageImage: UIImage) throws {
        if region.rectChanged {
            // New file name per crop so stale decoded images never get reused.
            let newPath = try saveCrop(from: pageImage, rect: region.rect)
            FileStore.delete(problem.imageRelativePath)
            problem.imageRelativePath = newPath
            problem.bbox = region.rect
        }
        problem.number = region.number
        problem.isMultiStep = region.isMultiStep
        problem.hasDiagram = region.hasDiagram
        if problem.latexMarkdown == nil {
            problem.latexMarkdown = region.latexMarkdown
        }
        problem.isReviewed = true
    }

    /// Batch path: candidates are saved immediately but flagged for later review.
    @discardableResult
    static func saveUnreviewed(_ candidates: [SegmentCandidate],
                               book: StudyBook,
                               pageIndex: Int,
                               pageImage: UIImage,
                               context: ModelContext) throws -> Int {
        var saved = 0
        for candidate in candidates {
            let region = EditableRegion(candidate: candidate)
            let problem = try makeProblem(from: region, pageIndex: pageIndex, pageImage: pageImage, isReviewed: false)
            context.insert(problem)
            problem.book = book
            saved += 1
        }
        AnswerKeyBinder.rebindAll(book: book)
        try context.save()
        return saved
    }
}
