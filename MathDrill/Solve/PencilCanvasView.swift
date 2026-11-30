import SwiftUI
import PencilKit

enum PenColor: String, CaseIterable, Equatable {
    case black
    case blue
    case red

    var uiColor: UIColor {
        switch self {
        case .black: return UIColor(white: 0.05, alpha: 1)
        case .blue: return UIColor(red: 0.05, green: 0.25, blue: 0.85, alpha: 1)
        case .red: return UIColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1)
        }
    }

    var color: Color { Color(uiColor: uiColor) }
}

enum CanvasTool: Equatable {
    case pen(PenColor)
    case highlighter
    case eraser

    var pkTool: PKTool {
        switch self {
        case .pen(let color):
            return PKInkingTool(.pen, color: color.uiColor, width: 2.5)
        case .highlighter:
            return PKInkingTool(.marker, color: UIColor.systemYellow, width: 18)
        case .eraser:
            return PKEraserTool(.bitmap)
        }
    }
}

/// Owns the live PKCanvasView so SwiftUI never reassigns `drawing` during updates
/// (reassigning resets undo history and drops 120Hz frames).
final class CanvasController {
    private(set) weak var canvasView: PKCanvasView?
    var onDrawingChanged: ((PKDrawing) -> Void)?
    private(set) var isLoading = false
    private var pendingDrawing: PKDrawing?
    private var currentTool: CanvasTool = .pen(.black)

    var drawing: PKDrawing {
        canvasView?.drawing ?? pendingDrawing ?? PKDrawing()
    }

    func attach(_ canvas: PKCanvasView) {
        canvasView = canvas
        canvas.tool = currentTool.pkTool
        if let pendingDrawing {
            self.pendingDrawing = nil
            replaceDrawing(on: canvas, with: pendingDrawing)
        }
    }

    func load(_ drawing: PKDrawing) {
        guard let canvas = canvasView else {
            pendingDrawing = drawing
            return
        }
        replaceDrawing(on: canvas, with: drawing)
    }

    func setTool(_ tool: CanvasTool) {
        currentTool = tool
        canvasView?.tool = tool.pkTool
    }

    func undo() {
        canvasView?.undoManager?.undo()
    }

    func redo() {
        canvasView?.undoManager?.redo()
    }

    func clear() {
        canvasView?.drawing = PKDrawing()
    }

    private func replaceDrawing(on canvas: PKCanvasView, with drawing: PKDrawing) {
        isLoading = true
        canvas.drawing = drawing
        isLoading = false
        canvas.undoManager?.removeAllActions()
        canvas.setContentOffset(.zero, animated: false)
    }
}

struct PencilCanvasView: UIViewRepresentable {
    let controller: CanvasController
    let allowsFingerDrawing: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> SolveCanvasView {
        let canvas = SolveCanvasView()
        // Light trait keeps ink colors stable; in dark mode PencilKit would otherwise invert them.
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.isOpaque = true
        canvas.drawingPolicy = allowsFingerDrawing ? .anyInput : .pencilOnly
        canvas.alwaysBounceVertical = true
        canvas.showsHorizontalScrollIndicator = false
        canvas.delegate = context.coordinator
        controller.attach(canvas)
        DispatchQueue.main.async {
            canvas.becomeFirstResponder()
        }
        return canvas
    }

    func updateUIView(_ canvas: SolveCanvasView, context: Context) {
        let policy: PKCanvasViewDrawingPolicy = allowsFingerDrawing ? .anyInput : .pencilOnly
        if canvas.drawingPolicy != policy {
            canvas.drawingPolicy = policy
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        private let controller: CanvasController

        init(controller: CanvasController) {
            self.controller = controller
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !controller.isLoading else { return }
            controller.onDrawingChanged?(canvasView.drawing)
        }
    }
}

/// Grows its scrollable height with the drawing so long written solutions have room below.
final class SolveCanvasView: PKCanvasView {
    override var canBecomeFirstResponder: Bool { true }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0 else { return }
        let inkBounds = drawing.bounds
        let inkBottom = (inkBounds.isNull || inkBounds.isInfinite) ? 0 : inkBounds.maxY
        let height = max(bounds.height * 2, inkBottom + bounds.height)
        let target = CGSize(width: width, height: height)
        if abs(contentSize.width - target.width) > 0.5 || abs(contentSize.height - target.height) > 0.5 {
            contentSize = target
        }
    }
}
