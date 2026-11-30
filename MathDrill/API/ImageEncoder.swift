import UIKit

enum ImageEncoder {
    static let maxLongSide: CGFloat = 1500
    static let jpegQuality: CGFloat = 0.7

    /// Downscales (never upscales) and flattens onto white so transparent pixels never reach the API as black.
    static func flattened(_ image: UIImage, maxLongSide: CGFloat = ImageEncoder.maxLongSide) -> UIImage {
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let longSide = max(pixelSize.width, pixelSize.height)
        guard longSide > 0 else { return image }
        let ratio = min(1, maxLongSide / longSide)
        let target = CGSize(width: max(1, (pixelSize.width * ratio).rounded()),
                            height: max(1, (pixelSize.height * ratio).rounded()))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    static func jpegData(_ image: UIImage,
                         maxLongSide: CGFloat = ImageEncoder.maxLongSide,
                         quality: CGFloat = ImageEncoder.jpegQuality) -> Data? {
        flattened(image, maxLongSide: maxLongSide).jpegData(compressionQuality: quality)
    }

    static func dataURL(forJPEG data: Data) -> String {
        "data:image/jpeg;base64," + data.base64EncodedString()
    }
}
