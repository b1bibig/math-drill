import SwiftUI
import SwiftData
import VisionKit

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SmokeRecord.createdAt, order: .reverse) private var records: [SmokeRecord]

    @State private var katexHeight: CGFloat = 80
    @State private var strokeCount = 0
    @State private var isScannerPresented = false
    @State private var scanStatus = "아직 스캔하지 않음"
    @State private var pdfStatus = SmokeChecks.pdfKit()
    @State private var coreImageStatus = SmokeChecks.coreImage()

    private let sampleMath = #"근의 공식: $$x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}$$ 인라인 \(\int_0^1 x^2\,dx = \tfrac{1}{3}\)"#

    var body: some View {
        NavigationStack {
            Form {
                Section("KaTeX (오프라인 번들)") {
                    KaTeXView(text: sampleMath, height: $katexHeight)
                        .frame(height: katexHeight)
                }

                Section("PencilKit") {
                    Text("획 수: \(strokeCount)")
                    SmokeCanvas(strokeCount: $strokeCount)
                        .frame(height: 240)
                }

                Section("PDFKit · CoreImage") {
                    Text(pdfStatus)
                    Text(coreImageStatus)
                }

                Section("VisionKit") {
                    Text(VNDocumentCameraViewController.isSupported ? "문서 스캐너 지원됨" : "문서 스캐너 미지원")
                    Button("문서 스캔 열기") { isScannerPresented = true }
                        .disabled(!VNDocumentCameraViewController.isSupported)
                    Text(scanStatus)
                }

                Section("SwiftData") {
                    Text("저장된 레코드: \(records.count)개")
                    Button("레코드 추가") {
                        modelContext.insert(SmokeRecord(note: "smoke"))
                    }
                }
            }
            .navigationTitle("MathDrill M0")
        }
        .fullScreenCover(isPresented: $isScannerPresented) {
            DocumentScanner { result in
                switch result {
                case .finished(let pageCount):
                    scanStatus = "스캔 완료: \(pageCount)쪽"
                case .cancelled:
                    scanStatus = "스캔 취소됨"
                case .failed(let message):
                    scanStatus = "스캔 실패: \(message)"
                }
                isScannerPresented = false
            }
            .ignoresSafeArea()
        }
    }
}
