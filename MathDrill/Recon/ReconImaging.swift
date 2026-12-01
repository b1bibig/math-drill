import UIKit

/// Photo handling for recon jobs. Everything here is synchronous image work: call it off the main actor.
enum ReconImaging {
    /// Stored photos are downscaled to this long side (enough to crop figures from later).
    static let storedLongSide: CGFloat = 3000
    static let storedQuality: CGFloat = 0.85
    /// What the OCR model sees per page (Claude vision's native long side).
    static let apiLongSide: CGFloat = 1568
    static let apiQuality: CGFloat = 0.8
    /// Hand-cropped figures pasted into the sheet as data URIs.
    static let figureLongSide: CGFloat = 1200
    static let figureQuality: CGFloat = 0.75

    enum ImagingError: LocalizedError {
        case unreadable
        case missingSource

        var errorDescription: String? {
            switch self {
            case .unreadable: return "사진을 읽지 못했습니다."
            case .missingSource: return "작업 폴더에서 원본 사진을 찾지 못했습니다. 캐시가 정리되었을 수 있습니다."
            }
        }
    }

    /// Decodes a picked photo, bakes in the EXIF orientation, downscales and stores it in the job folder.
    static func storeSource(_ image: UIImage, jobID: UUID) throws -> ReconSource {
        let upright = ImageEncoder.flattened(image, maxLongSide: storedLongSide)
        guard let data = upright.jpegData(compressionQuality: storedQuality) else { throw ImagingError.unreadable }
        let id = UUID()
        let fileName = "src-\(id.uuidString).jpg"
        let folder = ReconJobStore.folder(for: jobID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(fileName), options: .atomic)
        let pixels = CGSize(width: upright.size.width * upright.scale, height: upright.size.height * upright.scale)
        return ReconSource(id: id, fileName: fileName, pixelWidth: Double(pixels.width), pixelHeight: Double(pixels.height))
    }

    static func storeSource(data: Data, jobID: UUID) throws -> ReconSource {
        guard let image = UIImage(data: data) else { throw ImagingError.unreadable }
        return try storeSource(image, jobID: jobID)
    }

    static func sourceImage(jobID: UUID, source: ReconSource) -> UIImage? {
        UIImage(contentsOfFile: ReconJobStore.fileURL(jobID: jobID, fileName: source.fileName).path)
    }

    static func thumbnail(jobID: UUID, source: ReconSource, longSide: CGFloat = 900) -> UIImage? {
        guard let image = sourceImage(jobID: jobID, source: source) else { return nil }
        let size = ReconSplit.fittedSize(image.size, maxLongSide: longSide)
        return image.preparingThumbnail(of: size) ?? image
    }

    /// The part of the photo one page covers (half plus overlap for spreads), at stored resolution.
    static func pageImage(jobID: UUID, source: ReconSource, side: ReconSide) throws -> UIImage {
        guard let image = sourceImage(jobID: jobID, source: source), let cgImage = image.cgImage else {
            throw ImagingError.missingSource
        }
        let rect = ReconSplit.cropRect(side: side,
                                       imageSize: CGSize(width: cgImage.width, height: cgImage.height),
                                       splitFraction: source.splitFraction)
        guard side != .full, let cropped = cgImage.cropping(to: rect) else { return image }
        return UIImage(cgImage: cropped, scale: 1, orientation: .up)
    }

    private static func apiImageFileName(pageID: UUID) -> String { "page-\(pageID.uuidString).jpg" }

    /// JPEG sent to the model. Cached per page so retries and the review screen reuse the same bytes.
    static func apiJPEG(jobID: UUID, page: ReconPage, source: ReconSource) throws -> Data {
        let url = ReconJobStore.fileURL(jobID: jobID, fileName: apiImageFileName(pageID: page.id))
        if let cached = try? Data(contentsOf: url) { return cached }
        let image = try pageImage(jobID: jobID, source: source, side: page.side)
        guard let data = ImageEncoder.jpegData(image, maxLongSide: apiLongSide, quality: apiQuality) else {
            throw ImagingError.unreadable
        }
        try? data.write(to: url, options: .atomic)
        return data
    }

    static func reviewImage(jobID: UUID, page: ReconPage, source: ReconSource) -> UIImage? {
        guard let data = try? apiJPEG(jobID: jobID, page: page, source: source) else { return nil }
        return UIImage(data: data)
    }

    /// Drops cached page JPEGs (after the split line moved, the halves are different images).
    static func forgetPageImages(jobID: UUID, pageIDs: [UUID]) {
        for id in pageIDs {
            try? FileManager.default.removeItem(at: ReconJobStore.fileURL(jobID: jobID, fileName: apiImageFileName(pageID: id)))
        }
    }

    /// Crops `rect` (normalized to the page image) from the full-resolution page and returns a JPEG data URI.
    static func figureDataURI(jobID: UUID, page: ReconPage, source: ReconSource, rect: NormalizedRect) throws -> String {
        let pageImage = try pageImage(jobID: jobID, source: source, side: page.side)
        guard let cropped = ImageCropper.crop(pageImage, to: rect),
              let jpeg = ImageEncoder.jpegData(cropped, maxLongSide: figureLongSide, quality: figureQuality) else {
            throw ImagingError.unreadable
        }
        return ImageEncoder.dataURL(forJPEG: jpeg)
    }
}
