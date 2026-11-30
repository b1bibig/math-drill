import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// Removes uneven lighting from phone/vFlat scans: divide by a heavily blurred copy (flat-field), then boost contrast.
enum FlatFieldWhitener {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func whiten(_ image: UIImage) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let input = CIImage(cgImage: cgImage)
        let extent = input.extent
        let longSide = max(extent.width, extent.height)
        guard longSide > 0 else { return nil }

        let blurred = input
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(longSide) * 0.03)
            .cropped(to: extent)

        // Divide blend computes background / input, so the original is the background and the blur is the input.
        let divide = CIFilter.divideBlendMode()
        divide.inputImage = blurred
        divide.backgroundImage = input
        guard let flattened = divide.outputImage?.cropped(to: extent) else { return nil }

        let controls = CIFilter.colorControls()
        controls.inputImage = flattened
        controls.saturation = 0
        controls.contrast = 1.35
        controls.brightness = 0.02
        guard let output = controls.outputImage?.cropped(to: extent),
              let rendered = context.createCGImage(output, from: extent) else { return nil }
        return UIImage(cgImage: rendered, scale: image.scale, orientation: image.imageOrientation)
    }

    /// Disk-cached variant keyed by a caller-provided stable key.
    static func whitenedCached(_ image: UIImage, cacheKey: String) -> UIImage? {
        let url = FileStore.cacheURL(subfolder: "Whitened", fileName: cacheKey + ".jpg")
        if let data = try? Data(contentsOf: url), let cached = UIImage(data: data) {
            return cached
        }
        guard let whitened = whiten(image) else { return nil }
        if let data = whitened.jpegData(compressionQuality: 0.85) {
            try? data.write(to: url, options: .atomic)
        }
        return whitened
    }
}
