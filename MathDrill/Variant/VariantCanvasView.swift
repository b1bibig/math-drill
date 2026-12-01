import SwiftUI
import Observation
import PencilKit

/// Blank-paper canvas for variant tests (v1.1 요구 3). Deliberately NOT `WorkbookCanvasController`: no PDF page,
/// underlay, badges or `DrawingStore`, and it never touches `PencilTapHandler.shared` (that singleton keeps pointing
/// at the workbook's controller underneath, so Pencil double-tap there still works after coming back).
/// Input policy follows the app setting: auto = anything draws until an Apple Pencil touch is seen, then pencil only.
@Observable
final class VariantCanvasController {
    private(set) var tool: CanvasTool = .pen(.black)
    private(set) var isPencilDetected = false
    private(set) var strokeCount = 0
    private(set) var isEditable = true

    @ObservationIgnored private weak var canvas: VariantCanvas?
    @ObservationIgnored private var pendingDrawing = PKDrawing()
    @ObservationIgnored private let inputMode = AppPreferences.canvasInputMode
    @ObservationIgnored private var lastPen: CanvasTool = .pen(.black)
    /// Called after every stroke change.
    @ObservationIgnored var onDrawingChanged: ((PKDrawing) -> Void)?
    /// Owned here (not the shared workbook handler) so the two canvases never fight over Pencil double-tap.
    @ObservationIgnored private var tapDelegate: VariantPencilTapDelegate?

    var drawing: PKDrawing { canvas?.drawing ?? pendingDrawing }

    func attach(_ canvas: VariantCanvas) {
        self.canvas = canvas
        canvas.drawing = pendingDrawing
        canvas.tool = tool.pkTool
        canvas.drawingPolicy = policy
        canvas.drawingGestureRecognizer.isEnabled = isEditable
        canvas.pencilSensor.onTouchBegan = { [weak self] type in
            self?.touchBegan(type)
        }
        canvas.onDrawingChanged = { [weak self] drawing in
            self?.strokeCount = drawing.strokes.count
            self?.onDrawingChanged?(drawing)
        }
        let delegate = VariantPencilTapDelegate(controller: self)
        tapDelegate = delegate
        let interaction = UIPencilInteraction()
        interaction.delegate = delegate
        canvas.addInteraction(interaction)
        strokeCount = pendingDrawing.strokes.count
    }

    func load(_ drawing: PKDrawing) {
        pendingDrawing = drawing
        canvas?.drawing = drawing
        strokeCount = drawing.strokes.count
    }

    func select(_ newTool: CanvasTool) {
        if case .pen = newTool { lastPen = newTool }
        tool = newTool
        canvas?.tool = newTool.pkTool
    }

    func toggleEraser() {
        select(tool == .eraser ? lastPen : .eraser)
    }

    func setEditable(_ editable: Bool) {
        isEditable = editable
        canvas?.isUserInteractionEnabled = true
        canvas?.drawingGestureRecognizer.isEnabled = editable
    }

    func undo() {
        canvas?.becomeFirstResponder()
        canvas?.undoManager?.undo()
    }

    func clear() {
        load(PKDrawing())
        onDrawingChanged?(PKDrawing())
    }

    private var policy: PKCanvasViewDrawingPolicy {
        switch inputMode {
        case .pencilOnly: return .pencilOnly
        case .anyInput: return .anyInput
        case .auto: return isPencilDetected ? .pencilOnly : .anyInput
        }
    }

    private func touchBegan(_ type: UITouch.TouchType) {
        guard type == .pencil, !isPencilDetected else { return }
        isPencilDetected = true
        canvas?.drawingPolicy = policy
    }
}

final class VariantPencilTapDelegate: NSObject, UIPencilInteractionDelegate {
    private weak var controller: VariantCanvasController?

    init(controller: VariantCanvasController) {
        self.controller = controller
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        switch UIPencilInteraction.preferredTapAction {
        case .switchEraser, .switchPrevious:
            controller?.toggleEraser()
        default:
            break
        }
    }
}

/// A plain PKCanvasView: white paper, vertical scrolling over a tall page, no zoom.
final class VariantCanvas: PKCanvasView, PKCanvasViewDelegate {
    let pencilSensor = PencilSensingRecognizer()
    var onDrawingChanged: ((PKDrawing) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .light
        backgroundColor = .white
        isOpaque = true
        alwaysBounceVertical = true
        minimumZoomScale = 1
        maximumZoomScale = 1
        delegate = self
        addGestureRecognizer(pencilSensor)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A tall sheet: three screens of paper, growing as the ink gets near the bottom.
        let inkBottom = drawing.bounds.isNull ? 0 : drawing.bounds.maxY
        let height = max(bounds.height * 3, inkBottom + bounds.height)
        if abs(contentSize.width - bounds.width) > 0.5 || contentSize.height < height {
            contentSize = CGSize(width: bounds.width, height: height)
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        onDrawingChanged?(canvasView.drawing)
        setNeedsLayout()
    }
}

struct VariantCanvasView: UIViewRepresentable {
    let controller: VariantCanvasController

    func makeUIView(context: Context) -> VariantCanvas {
        let canvas = VariantCanvas(frame: .zero)
        controller.attach(canvas)
        return canvas
    }

    func updateUIView(_ uiView: VariantCanvas, context: Context) {
        // SwiftUI never pushes drawing or tool here; the controller owns them (keeps undo + 120Hz intact).
    }
}
