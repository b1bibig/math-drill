import UIKit
import PDFKit
import CoreImage
import CoreImage.CIFilterBuiltins

enum SmokeChecks {
    static func pdfKit() -> String {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 200))
        let data = renderer.pdfData { context in
            context.beginPage()
            ("MathDrill" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
        }
        guard let document = PDFDocument(data: data) else { return "PDFKit: 실패" }
        return "PDFKit: OK (\(document.pageCount)쪽)"
    }

    static func coreImage() -> String {
        let extent = CGRect(x: 0, y: 0, width: 8, height: 8)
        let input = CIImage(color: CIColor(red: 0.8, green: 0.8, blue: 0.8)).cropped(to: extent)
        let filter = CIFilter.colorControls()
        filter.inputImage = input
        filter.contrast = 1.5
        guard let output = filter.outputImage,
              CIContext().createCGImage(output, from: extent) != nil else {
            return "CoreImage: 실패"
        }
        return "CoreImage: OK"
    }
}
