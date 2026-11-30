import UIKit
import PDFKit

/// Renders PDF pages off the main thread with memory + disk caches.
/// Each book's PDFDocument is opened once inside the actor and never shared with the UI.
actor PageImageStore {
    static let shared = PageImageStore()

    static let thumbnailLongSide: CGFloat = 320
    static let pageLongSide: CGFloat = 2000
    /// Background of the PDF workbook canvas (~2400x3400 RGBA ≈ 32MB decoded).
    static let workbookLongSide: CGFloat = 2400

    private var documents: [String: PDFDocument] = [:]
    private let memory = NSCache<NSString, UIImage>()

    init() {
        memory.countLimit = 60
        // Cost = decoded bytes, so a few full-size workbook pages cannot crowd out memory.
        memory.totalCostLimit = 160 * 1024 * 1024
    }

    func pageCount(pdfRelativePath: String) -> Int {
        document(for: pdfRelativePath)?.pageCount ?? 0
    }

    func image(pdfRelativePath: String,
               cacheKey: String,
               pageIndex: Int,
               longSide: CGFloat,
               whitened: Bool) -> UIImage? {
        let key = PageImageStore.key(cacheKey: cacheKey, pageIndex: pageIndex, longSide: longSide, whitened: whitened)
        if let cached = memory.object(forKey: key as NSString) {
            return cached
        }

        let diskURL = FileStore.cacheURL(subfolder: "Pages", fileName: key + ".jpg")
        if let data = try? Data(contentsOf: diskURL), let image = UIImage(data: data) {
            remember(image, forKey: key)
            return image
        }

        guard let rendered = renderToDisk(pdfRelativePath: pdfRelativePath, pageIndex: pageIndex,
                                          longSide: longSide, whitened: whitened, diskURL: diskURL) else { return nil }
        remember(rendered, forKey: key)
        return rendered
    }

    /// Renders into the disk cache only (no memory), so flipping to a neighbor page is a JPEG decode.
    func prefetch(pdfRelativePath: String,
                  cacheKey: String,
                  pageIndex: Int,
                  longSide: CGFloat,
                  whitened: Bool) {
        let key = PageImageStore.key(cacheKey: cacheKey, pageIndex: pageIndex, longSide: longSide, whitened: whitened)
        guard memory.object(forKey: key as NSString) == nil else { return }
        let diskURL = FileStore.cacheURL(subfolder: "Pages", fileName: key + ".jpg")
        guard !FileManager.default.fileExists(atPath: diskURL.path) else { return }
        _ = renderToDisk(pdfRelativePath: pdfRelativePath, pageIndex: pageIndex,
                         longSide: longSide, whitened: whitened, diskURL: diskURL)
    }

    private static func key(cacheKey: String, pageIndex: Int, longSide: CGFloat, whitened: Bool) -> String {
        "\(cacheKey)-p\(pageIndex)-\(Int(longSide))\(whitened ? "-w" : "")"
    }

    private func remember(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        memory.setObject(image, forKey: key as NSString, cost: cost)
    }

    private func renderToDisk(pdfRelativePath: String,
                              pageIndex: Int,
                              longSide: CGFloat,
                              whitened: Bool,
                              diskURL: URL) -> UIImage? {
        guard let document = document(for: pdfRelativePath),
              let page = document.page(at: pageIndex) else { return nil }
        var rendered = PageImageStore.render(page: page, longSide: longSide)
        if whitened, let flattened = FlatFieldWhitener.whiten(rendered) {
            rendered = flattened
        }
        if let data = rendered.jpegData(compressionQuality: 0.85) {
            try? data.write(to: diskURL, options: .atomic)
        }
        return rendered
    }

    func forget(pdfRelativePath: String) {
        documents[pdfRelativePath] = nil
        memory.removeAllObjects()
    }

    private func document(for relativePath: String) -> PDFDocument? {
        if let existing = documents[relativePath] {
            return existing
        }
        guard let document = PDFDocument(url: FileStore.url(for: relativePath)) else { return nil }
        documents[relativePath] = document
        return document
    }

    /// Renders upright (rotation-aware) on an opaque white canvas at scale 1, so 1 point == 1 pixel.
    static func render(page: PDFPage, longSide: CGFloat) -> UIImage {
        let bounds = page.bounds(for: .cropBox)
        let quarterTurns = ((page.rotation % 360) + 360) % 360 / 90
        let uprightSize = quarterTurns % 2 == 1
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size
        let pageLongSide = max(uprightSize.width, uprightSize.height, 1)
        let ratio = longSide / pageLongSide
        let target = CGSize(width: max(1, (uprightSize.width * ratio).rounded()),
                            height: max(1, (uprightSize.height * ratio).rounded()))

        let thumbnail = page.thumbnail(of: target, for: .cropBox)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            let size = thumbnail.size
            let origin = CGPoint(x: (target.width - size.width) / 2, y: (target.height - size.height) / 2)
            thumbnail.draw(in: CGRect(origin: origin, size: size))
        }
    }
}
