import Foundation
import PDFKit
import SwiftData

/// Puts a rendered recon PDF on the shelf: as a new `.reconstructedPDF` book, or appended to the end of an existing one.
@MainActor
enum ReconLibrary {
    enum LibraryError: LocalizedError {
        case unreadablePDF
        case notAppendable
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .unreadablePDF: return "만든 PDF를 열 수 없습니다."
            case .notAppendable: return "AI 조판으로 만든 책에만 이어붙일 수 있습니다."
            case .writeFailed: return "이어붙인 PDF를 저장하지 못했습니다. 원래 책은 그대로입니다."
            }
        }
    }

    @discardableResult
    static func registerNewBook(pdf: Data, title: String, context: ModelContext) throws -> StudyBook {
        guard let document = PDFDocument(data: pdf), document.pageCount > 0 else { throw LibraryError.unreadablePDF }
        FileStore.ensureDirectories()
        let relativePath = FileStore.newRelativePath(in: .pdfs, fileExtension: "pdf")
        try FileStore.write(pdf, to: relativePath)
        guard let written = PDFDocument(url: FileStore.url(for: relativePath)), written.pageCount == document.pageCount else {
            FileStore.delete(relativePath)
            throw LibraryError.unreadablePDF
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let book = StudyBook(title: trimmed.isEmpty ? ReconPlanning.defaultTitle(for: Date()) : trimmed,
                             sourceKind: .reconstructedPDF,
                             pdfRelativePath: relativePath,
                             pageCount: written.pageCount)
        context.insert(book)
        try context.save()
        return book
    }

    /// Writes old pages + new pages to a fresh file, swaps the book over, then deletes the old file. Existing page
    /// indexes do not move, so ink, gradings, hints, TOC and the page image cache (keyed by book id + page) stay valid.
    @discardableResult
    static func append(pdf: Data, to book: StudyBook, context: ModelContext) async throws -> Range<Int> {
        guard ReconPlanning.canAppend(to: book.sourceKind) else { throw LibraryError.notAppendable }
        guard let addition = PDFDocument(data: pdf), addition.pageCount > 0,
              let merged = PDFDocument(url: FileStore.url(for: book.pdfRelativePath)) else {
            throw LibraryError.unreadablePDF
        }
        let range = ReconPlanning.appendedPageRange(existingPageCount: merged.pageCount, addedPageCount: addition.pageCount)
        for index in 0..<addition.pageCount {
            guard let page = addition.page(at: index)?.copy() as? PDFPage else { throw LibraryError.unreadablePDF }
            merged.insert(page, at: merged.pageCount)
        }

        let oldPath = book.pdfRelativePath
        let newPath = FileStore.newRelativePath(in: .pdfs, fileExtension: "pdf")
        let newURL = FileStore.url(for: newPath)
        guard merged.write(to: newURL),
              let check = PDFDocument(url: newURL), check.pageCount == range.upperBound else {
            FileStore.delete(newPath)
            throw LibraryError.writeFailed
        }

        book.pdfRelativePath = newPath
        book.pageCount = check.pageCount
        do {
            try context.save()
        } catch {
            book.pdfRelativePath = oldPath
            book.pageCount = range.lowerBound
            FileStore.delete(newPath)
            throw error
        }
        FileStore.delete(oldPath)
        await PageImageStore.shared.forget(pdfRelativePath: oldPath)
        return range
    }
}
