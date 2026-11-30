import SwiftUI
import PencilKit

struct SmokeCanvas: UIViewRepresentable {
    @Binding var strokeCount: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(strokeCount: $strokeCount)
    }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawingPolicy = .anyInput
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
        canvas.backgroundColor = .white
        canvas.isOpaque = true
        // Without this PencilKit inverts ink colors in dark mode.
        canvas.overrideUserInterfaceStyle = .light
        canvas.delegate = context.coordinator
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {}

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        private let strokeCount: Binding<Int>

        init(strokeCount: Binding<Int>) {
            self.strokeCount = strokeCount
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            strokeCount.wrappedValue = canvasView.drawing.strokes.count
        }
    }
}
