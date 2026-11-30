import UIKit
import PencilKit

/// Which strokes go into a grading or hint image.
struct InkFilter {
    var excludeHighlighter: Bool
    var excludeRed: Bool
    /// Strokes created after this instant belong to the next grading.
    var cutoff: Date?

    static func fromSettings(cutoff: Date? = nil) -> InkFilter {
        InkFilter(excludeHighlighter: AppPreferences.excludeHighlighterInGrading,
                  excludeRed: AppPreferences.excludeRedInkInGrading,
                  cutoff: cutoff)
    }
}

/// The page as the student sees it (whitened or not) with their ink recolored for the model.
struct PageComposite {
    /// Page render, 1 point == 1 pixel.
    let page: UIImage
    /// Recolored, filtered strokes in canonical canvas coordinates.
    let ink: PKDrawing
    /// Canonical canvas size (1000pt wide).
    let pageSize: CGSize

    /// Whole page, long side `longSide`, optional green target box.
    func pageImage(longSide: CGFloat = PageCompositeRenderer.pageLongSide, highlight: NormalizedRect? = nil) -> UIImage {
        PageCompositeRenderer.render(page: page,
                                     ink: ink,
                                     pageSize: pageSize,
                                     region: CGRect(origin: .zero, size: pageSize),
                                     longSide: longSide,
                                     highlight: highlight?.canonicalRect(in: pageSize))
    }

    func pageJPEG(longSide: CGFloat = PageCompositeRenderer.pageLongSide, highlight: NormalizedRect? = nil) -> Data? {
        pageImage(longSide: longSide, highlight: highlight).jpegData(compressionQuality: PageCompositeRenderer.jpegQuality)
    }

    /// Close-up of `box` padded by 8% of its size. Ink is re-rendered at the crop's scale so it stays sharp.
    func cropJPEG(_ box: NormalizedRect, longSide: CGFloat = PageCompositeRenderer.cropLongSide) -> Data? {
        let region = box.expanded(byFraction: PageCompositeRenderer.cropPadding).canonicalRect(in: pageSize)
        guard region.width >= 1, region.height >= 1 else { return nil }
        let pixelsPerPoint = CGFloat(page.cgImage?.width ?? 1000) / max(1, pageSize.width)
        // Upscaling past ~3x only adds blur to the printed text.
        let sourceLongSide = max(region.width, region.height) * pixelsPerPoint
        let target = min(longSide, max(400, sourceLongSide * 3))
        let image = PageCompositeRenderer.render(page: page, ink: ink, pageSize: pageSize,
                                                 region: region, longSide: target, highlight: nil)
        return image.jpegData(compressionQuality: PageCompositeRenderer.jpegQuality)
    }
}

enum PageCompositeRenderer {
    /// D7: every black/blue stroke becomes this blue so the model can tell ink from print.
    static let studentInk = UIColor(red: 0x12 / 255.0, green: 0x38 / 255.0, blue: 0xD8 / 255.0, alpha: 1)
    static let pageLongSide: CGFloat = 2000
    static let hintLongSide: CGFloat = 1600
    static let cropLongSide: CGFloat = 1200
    static let cropPadding: Double = 0.08
    static let jpegQuality: CGFloat = 0.75

    static func pageRender(book: StudyBook, pageIndex: Int) async -> UIImage? {
        await PageImageStore.shared.image(pdfRelativePath: book.pdfRelativePath,
                                          cacheKey: book.id.uuidString,
                                          pageIndex: pageIndex,
                                          longSide: pageLongSide,
                                          whitened: book.whitenByDefault)
    }

    static func make(page: UIImage, drawing: PKDrawing, filter: InkFilter) -> PageComposite {
        let width = CGFloat(page.cgImage?.width ?? Int(page.size.width))
        let height = CGFloat(page.cgImage?.height ?? Int(page.size.height))
        let pageSize = WorkbookGeometry.canonicalSize(aspect: height / max(1, width))
        return PageComposite(page: page, ink: prepareInk(drawing, filter: filter), pageSize: pageSize)
    }

    /// Black/blue → `studentInk`, red stays red (or is dropped), highlighter kept or dropped.
    static func prepareInk(_ drawing: PKDrawing, filter: InkFilter) -> PKDrawing {
        var strokes: [PKStroke] = []
        for stroke in drawing.strokes {
            if let cutoff = filter.cutoff, stroke.path.creationDate > cutoff { continue }
            let isMarker = stroke.ink.inkType == .marker
            if isMarker {
                if filter.excludeHighlighter { continue }
                strokes.append(stroke)
                continue
            }
            let color: UIColor
            if isRed(stroke.ink.color) {
                if filter.excludeRed { continue }
                color = UIColor(red: 0.85, green: 0.08, blue: 0.08, alpha: 1)
            } else {
                color = studentInk
            }
            let ink = PKInk(stroke.ink.inkType, color: color)
            strokes.append(PKStroke(ink: ink, path: stroke.path, transform: stroke.transform, mask: stroke.mask))
        }
        return PKDrawing(strokes: strokes)
    }

    static func isRed(_ color: UIColor) -> Bool {
        let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard resolved.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return false }
        return saturation >= 0.35 && brightness >= 0.25 && (hue <= 0.06 || hue >= 0.92)
    }

    /// Draws `region` (canonical points) of page + ink into an opaque image whose long side is `longSide` pixels.
    static func render(page: UIImage,
                       ink: PKDrawing,
                       pageSize: CGSize,
                       region: CGRect,
                       longSide: CGFloat,
                       highlight: CGRect?) -> UIImage {
        let scale = longSide / max(1, max(region.width, region.height))
        let outputSize = CGSize(width: max(1, (region.width * scale).rounded()),
                                height: max(1, (region.height * scale).rounded()))

        var pagePart: UIImage?
        if let cgPage = page.cgImage {
            let pixelsPerPoint = CGFloat(cgPage.width) / max(1, pageSize.width)
            let source = CGRect(x: region.minX * pixelsPerPoint,
                                y: region.minY * pixelsPerPoint,
                                width: region.width * pixelsPerPoint,
                                height: region.height * pixelsPerPoint)
                .integral
                .intersection(CGRect(x: 0, y: 0, width: cgPage.width, height: cgPage.height))
            if !source.isNull, source.width >= 1, source.height >= 1, let cropped = cgPage.cropping(to: source) {
                pagePart = UIImage(cgImage: cropped)
            }
        }

        var inkPart: UIImage?
        if !ink.strokes.isEmpty {
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                inkPart = ink.image(from: region, scale: scale)
            }
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)
        return renderer.image { context in
            let bounds = CGRect(origin: .zero, size: outputSize)
            UIColor.white.setFill()
            context.fill(bounds)
            pagePart?.draw(in: bounds)
            inkPart?.draw(in: bounds)
            if let highlight {
                let box = CGRect(x: (highlight.minX - region.minX) * scale,
                                 y: (highlight.minY - region.minY) * scale,
                                 width: highlight.width * scale,
                                 height: highlight.height * scale)
                let path = UIBezierPath(rect: box)
                path.lineWidth = max(3, outputSize.width / 300)
                UIColor(red: 0.05, green: 0.7, blue: 0.2, alpha: 1).setStroke()
                path.stroke()
            }
        }
    }
}
