import UIKit
import PencilKit

/// Renders handwriting for the vision API: light traits, white background, darkened ink.
/// Without this, dark mode yields white/transparent ink that the model sees as a blank page.
enum DrawingExporter {
    static let margin: CGFloat = 24
    static let maxRenderScale: CGFloat = 2

    static func gradingImage(from drawing: PKDrawing,
                             excludeHighlighter: Bool,
                             maxLongSide: CGFloat = ImageEncoder.maxLongSide) -> UIImage? {
        var strokes: [PKStroke] = []
        for stroke in drawing.strokes {
            let isMarker = stroke.ink.inkType == .marker
            if isMarker && excludeHighlighter { continue }
            let color = isMarker ? stroke.ink.color : darkened(stroke.ink.color)
            let ink = PKInk(stroke.ink.inkType, color: color)
            strokes.append(PKStroke(ink: ink, path: stroke.path, transform: stroke.transform, mask: stroke.mask))
        }
        guard !strokes.isEmpty else { return nil }

        let prepared = PKDrawing(strokes: strokes)
        let bounds = prepared.bounds.insetBy(dx: -margin, dy: -margin)
        let longSide = max(bounds.width, bounds.height)
        guard longSide > 0 else { return nil }
        let scale = min(maxRenderScale, maxLongSide / longSide)

        var rendered: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            rendered = prepared.image(from: bounds, scale: scale)
        }
        guard let ink = rendered else { return nil }

        let pixelSize = CGSize(width: (ink.size.width * ink.scale).rounded(),
                               height: (ink.size.height * ink.scale).rounded())
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: pixelSize))
            ink.draw(in: CGRect(origin: .zero, size: pixelSize))
        }
    }

    static func gradingJPEG(from drawing: PKDrawing, excludeHighlighter: Bool) -> Data? {
        guard let image = gradingImage(from: drawing, excludeHighlighter: excludeHighlighter) else { return nil }
        return ImageEncoder.jpegData(image)
    }

    /// Near-gray ink becomes black; colored ink keeps its hue but is pushed dark and saturated.
    static func darkened(_ color: UIColor) -> UIColor {
        let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard resolved.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return .black
        }
        if saturation < 0.25 {
            return .black
        }
        return UIColor(hue: hue, saturation: max(saturation, 0.7), brightness: min(brightness, 0.5), alpha: 1)
    }
}
