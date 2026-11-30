import UIKit

/// Refines an approximate bbox using row/column ink projections so crop edges land on whitespace
/// instead of slicing through text. Pure local computation (0 tokens).
struct InkProjectionSnapper {
    private let width: Int
    private let height: Int
    private let ink: [UInt8]

    private static let workingLongSide: CGFloat = 900
    private static let inkThreshold: UInt8 = 150

    init?(image: UIImage) {
        guard let source = image.cgImage else { return nil }
        let sourceWidth = CGFloat(source.width)
        let sourceHeight = CGFloat(source.height)
        let longSide = max(sourceWidth, sourceHeight)
        guard longSide > 0 else { return nil }
        let ratio = min(1, InkProjectionSnapper.workingLongSide / longSide)
        let w = max(1, Int((sourceWidth * ratio).rounded()))
        let h = max(1, Int((sourceHeight * ratio).rounded()))

        var gray = [UInt8](repeating: 255, count: w * h)
        let drew: Bool = gray.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.interpolationQuality = .medium
            context.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return nil }

        // Bitmap row 0 is the top of the image, matching the normalized top-left origin.
        width = w
        height = h
        ink = gray.map { $0 < InkProjectionSnapper.inkThreshold ? 1 : 0 }
    }

    func snap(_ rect: NormalizedRect, maxExpandFraction: Double = 0.03, margin: Int = 4) -> NormalizedRect {
        let size = CGSize(width: width, height: height)
        let pixel = rect.pixelRect(in: size)
        var top = clamp(Int(pixel.minY.rounded(.down)), 0, height - 1)
        var bottom = clamp(Int(pixel.maxY.rounded(.up)) - 1, 0, height - 1)
        var left = clamp(Int(pixel.minX.rounded(.down)), 0, width - 1)
        var right = clamp(Int(pixel.maxX.rounded(.up)) - 1, 0, width - 1)
        guard top < bottom, left < right else { return rect }

        let maxExpandY = max(1, Int(Double(height) * maxExpandFraction))
        let maxExpandX = max(1, Int(Double(width) * maxExpandFraction))
        let rowNoise = max(1, (right - left) / 250)
        let columnNoise = max(1, (bottom - top) / 250)

        // 1) Push edges outward while they cut through ink.
        var steps = 0
        while top > 0, steps < maxExpandY, rowInk(top, left, right) > rowNoise { top -= 1; steps += 1 }
        steps = 0
        while bottom < height - 1, steps < maxExpandY, rowInk(bottom, left, right) > rowNoise { bottom += 1; steps += 1 }
        steps = 0
        while left > 0, steps < maxExpandX, columnInk(left, top, bottom) > columnNoise { left -= 1; steps += 1 }
        steps = 0
        while right < width - 1, steps < maxExpandX, columnInk(right, top, bottom) > columnNoise { right += 1; steps += 1 }

        // 2) Trim blank borders, but never collapse a region that has no ink at all.
        var trimmedTop = top
        var trimmedBottom = bottom
        while trimmedTop < trimmedBottom, rowInk(trimmedTop, left, right) <= rowNoise { trimmedTop += 1 }
        while trimmedBottom > trimmedTop, rowInk(trimmedBottom, left, right) <= rowNoise { trimmedBottom -= 1 }
        guard trimmedBottom - trimmedTop > 2 else { return rect }

        var trimmedLeft = left
        var trimmedRight = right
        while trimmedLeft < trimmedRight, columnInk(trimmedLeft, trimmedTop, trimmedBottom) <= columnNoise { trimmedLeft += 1 }
        while trimmedRight > trimmedLeft, columnInk(trimmedRight, trimmedTop, trimmedBottom) <= columnNoise { trimmedRight -= 1 }
        guard trimmedRight - trimmedLeft > 2 else { return rect }

        let finalRect = CGRect(
            x: max(0, trimmedLeft - margin),
            y: max(0, trimmedTop - margin),
            width: min(width - 1, trimmedRight + margin) - max(0, trimmedLeft - margin) + 1,
            height: min(height - 1, trimmedBottom + margin) - max(0, trimmedTop - margin) + 1
        )
        return NormalizedRect.fromPixelRect(finalRect, in: size)
    }

    private func rowInk(_ y: Int, _ x0: Int, _ x1: Int) -> Int {
        var count = 0
        let base = y * width
        for x in x0...x1 { count += Int(ink[base + x]) }
        return count
    }

    private func columnInk(_ x: Int, _ y0: Int, _ y1: Int) -> Int {
        var count = 0
        for y in y0...y1 { count += Int(ink[y * width + x]) }
        return count
    }

    private func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int {
        min(max(value, low), high)
    }
}
