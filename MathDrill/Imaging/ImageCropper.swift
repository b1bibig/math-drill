import UIKit

enum ImageCropper {
    /// Crops using pixel coordinates of the backing CGImage (page renders are created at scale 1, `.up` orientation).
    static func crop(_ image: UIImage, to rect: NormalizedRect) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        let pixel = rect.pixelRect(in: size).integral.intersection(CGRect(origin: .zero, size: size))
        guard pixel.width >= 4, pixel.height >= 4, let cropped = cgImage.cropping(to: pixel) else { return nil }
        return UIImage(cgImage: cropped, scale: 1, orientation: .up)
    }
}
