import Foundation
import CoreGraphics

/// Crop geometry for photos of an open book. A spread photo is cut at a draggable split line and each half keeps
/// a small overlap past the line, so text curving into the gutter is not lost; the prompt tells the model to
/// ignore the bleed from the facing page.
enum ReconSplit {
    static let defaultOverlap: Double = 0.07
    static let minSplit: Double = 0.3
    static let maxSplit: Double = 0.7

    static func clampSplit(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return 0.5 }
        return min(max(fraction, minSplit), maxSplit)
    }

    /// Pixel rect (integral, inside the image) that a page side covers.
    static func cropRect(side: ReconSide,
                         imageSize: CGSize,
                         splitFraction: Double,
                         overlap: Double = defaultOverlap) -> CGRect {
        let width = Double(imageSize.width)
        let height = Double(imageSize.height)
        guard width > 0, height > 0 else { return .zero }
        let split = clampSplit(splitFraction) * width
        let bleed = max(0, overlap) * width
        let x0: Double
        let x1: Double
        switch side {
        case .full:
            x0 = 0
            x1 = width
        case .left:
            x0 = 0
            x1 = min(width, split + bleed)
        case .right:
            x0 = max(0, split - bleed)
            x1 = width
        }
        let left = x0.rounded(.down)
        let right = x1.rounded(.up)
        return CGRect(x: left, y: 0, width: right - left, height: height.rounded(.down))
    }

    /// Size after downscaling (never upscaling) so the long side is at most `maxLongSide`.
    static func fittedSize(_ size: CGSize, maxLongSide: CGFloat) -> CGSize {
        let longSide = max(size.width, size.height)
        guard longSide > 0, maxLongSide > 0 else { return size }
        let ratio = min(1, maxLongSide / longSide)
        return CGSize(width: max(1, (size.width * ratio).rounded()),
                      height: max(1, (size.height * ratio).rounded()))
    }

    /// Maps a rect drawn on a page crop (normalized to that crop) back to source-photo pixels.
    static func sourceRect(for rect: NormalizedRect, inCrop crop: CGRect) -> CGRect {
        let local = rect.clamped().pixelRect(in: crop.size)
        return CGRect(x: crop.minX + local.minX,
                      y: crop.minY + local.minY,
                      width: local.width,
                      height: local.height).integral
    }

    static func sides(for layout: ReconLayout) -> [ReconSide] {
        switch layout {
        case .single: return [.full]
        case .spread: return [.left, .right]
        }
    }
}
