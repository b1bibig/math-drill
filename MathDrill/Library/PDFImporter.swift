import Foundation
import PDFKit
import UIKit

enum PDFImporter {
    struct Imported {
        let title: String
        let relativePath: String
        let pageCount: Int
    }

    enum ImportError: LocalizedError {
        case unreadable(String)
        case empty

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): return "\(name) 파일을 PDF로 열 수 없습니다."
            case .empty: return "페이지가 없는 PDF입니다."
            }
        }
    }

    /// Copies a Files-app selection into the app container (0 tokens) and validates it.
    static func importPDF(from sourceURL: URL) throws -> Imported {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }

        FileStore.ensureDirectories()
        let relativePath = FileStore.newRelativePath(in: .pdfs, fileExtension: "pdf")
        let destination = FileStore.url(for: relativePath)
        try FileManager.default.copyItem(at: sourceURL, to: destination)

        guard let document = PDFDocument(url: destination) else {
            FileStore.delete(relativePath)
            throw ImportError.unreadable(sourceURL.lastPathComponent)
        }
        guard document.pageCount > 0 else {
            FileStore.delete(relativePath)
            throw ImportError.empty
        }

        let title = sourceURL.deletingPathExtension().lastPathComponent
        return Imported(title: title, relativePath: relativePath, pageCount: document.pageCount)
    }

    /// Writes scanned pages as a JPEG-compressed PDF (each page ~A4 width, aspect preserved).
    static func makePDF(from images: [UIImage], longSide: CGFloat = 2000, quality: CGFloat = 0.6) throws -> Imported {
        guard !images.isEmpty else { throw ImportError.empty }

        let pageWidth: CGFloat = 595
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, .zero, nil)
        for image in images {
            guard let jpeg = ImageEncoder.jpegData(image, maxLongSide: longSide, quality: quality),
                  let compressed = UIImage(data: jpeg) else { continue }
            let aspect = compressed.size.height / max(compressed.size.width, 1)
            let pageRect = CGRect(x: 0, y: 0, width: pageWidth, height: pageWidth * aspect)
            UIGraphicsBeginPDFPageWithInfo(pageRect, nil)
            compressed.draw(in: pageRect)
        }
        UIGraphicsEndPDFContext()

        FileStore.ensureDirectories()
        let relativePath = FileStore.newRelativePath(in: .pdfs, fileExtension: "pdf")
        try FileStore.write(data as Data, to: relativePath)

        guard let document = PDFDocument(url: FileStore.url(for: relativePath)), document.pageCount > 0 else {
            FileStore.delete(relativePath)
            throw ImportError.empty
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return Imported(title: "스캔 " + formatter.string(from: Date()),
                        relativePath: relativePath,
                        pageCount: document.pageCount)
    }
}
