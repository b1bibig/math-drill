import SwiftUI
import Observation
import PencilKit

/// What the canvas needs to show one PDF page.
struct WorkbookPage: Equatable {
    let pdfRelativePath: String
    let cacheKey: String
    let pageIndex: Int
    let drawingRelativePath: String
    var whitened: Bool
    /// Review mode: the page's original ink, shown faintly under the review layer when toggled on.
    var ghostDrawingRelativePath: String? = nil
}

/// Live values for the on-canvas diagnostics HUD. Kept apart from the controller so their frequent
/// changes only re-render the HUD.
@Observable
final class CanvasDiagnostics {
    var lastTouchType: UITouch.TouchType?
    var lastTouchAt: Date?
    var drawingPolicy: PKCanvasViewDrawingPolicy = .anyInput
    var zoomScale: CGFloat = 1
    var fitScale: CGFloat = 1
    var canonicalSize: CGSize = .zero
    var strokeCount = 0
    var lastStrokeAt: Date?
    var isInWindow = false

    var touchLabel: String {
        guard let lastTouchType else { return "없음" }
        switch lastTouchType {
        case .pencil: return "pencil"
        case .direct: return "direct(손가락·서드파티 펜)"
        case .indirect: return "indirect"
        case .indirectPointer: return "pointer"
        @unknown default: return "unknown"
        }
    }

    var policyLabel: String {
        switch drawingPolicy {
        case .pencilOnly: return ".pencilOnly"
        case .anyInput: return ".anyInput"
        case .default: return ".default"
        @unknown default: return "unknown"
        }
    }
}

/// Owns the live `WorkbookCanvasView`: page switching, debounced saving, tools and the input policy.
/// SwiftUI never assigns `drawing` or `tool`, so undo history and 120Hz input stay intact.
@Observable
final class WorkbookCanvasController {
    static let saveDebounceSeconds: TimeInterval = 1

    private(set) var tool: CanvasTool = .pen(.black)
    private(set) var inputMode: CanvasInputMode = .auto
    private(set) var isPencilDetected = false
    private(set) var effectivePolicy: PKCanvasViewDrawingPolicy = .anyInput
    private(set) var isPageImageLoading = false
    private(set) var toast: String?
    /// Review mode: whether the original ink is shown faintly under the review layer.
    private(set) var isGhostVisible = false

    @ObservationIgnored let diagnostics = CanvasDiagnostics()
    /// Called after each stroke (not while a page is being loaded).
    @ObservationIgnored var onDrawingChanged: ((PKDrawing) -> Void)?
    /// Called whenever ink was handed to `DrawingStore` (debounce fired or flush).
    @ObservationIgnored var onSaved: ((PKDrawing) -> Void)?
    /// Called with `PageBadge.id` when a finger taps a badge on the page.
    @ObservationIgnored var onBadgeTapped: ((UUID) -> Void)?

    @ObservationIgnored private weak var canvas: WorkbookCanvasView?
    @ObservationIgnored private var page: WorkbookPage?
    @ObservationIgnored private var pendingDrawing: PKDrawing?
    @ObservationIgnored private var latestDrawing = PKDrawing()
    @ObservationIgnored private var isLoadingDrawing = false
    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private var saveWork: DispatchWorkItem?
    @ObservationIgnored private var toastWork: DispatchWorkItem?
    @ObservationIgnored private var pageToken = 0
    @ObservationIgnored private var aspects: [Int: CGFloat] = [:]
    @ObservationIgnored private var lastAspect = WorkbookGeometry.defaultAspect
    @ObservationIgnored private var lastPenTool: CanvasTool = .pen(.black)
    @ObservationIgnored private var badges: [PageBadge] = []
    @ObservationIgnored private var showsBadges = true
    @ObservationIgnored private var ghostDrawing: PKDrawing?
    @ObservationIgnored private var ghostImage: UIImage?
    @ObservationIgnored private var ghostImageSize: CGSize = .zero
    /// Applied once the page image (and so the real page size) has arrived.
    @ObservationIgnored private var pendingFocus: NormalizedRect?

    var drawing: PKDrawing {
        canvas?.drawing ?? latestDrawing
    }

    var canvasZoomScale: CGFloat {
        canvas?.zoomScale ?? 1
    }

    /// Canonical size of the current page (the coordinate space of the drawing).
    var pageSize: CGSize {
        canvas?.pageSize ?? WorkbookGeometry.canonicalSize(aspect: lastAspect)
    }

    // MARK: - Canvas attachment

    func attach(_ canvas: WorkbookCanvasView) {
        self.canvas = canvas
        canvas.tool = tool.pkTool
        canvas.drawingPolicy = targetPolicy
        canvas.pencilSensor.onTouchBegan = { [weak self] type in
            self?.touchBegan(type: type)
        }
        canvas.onWindowChanged = { [weak self] isInWindow in
            guard let self else { return }
            self.diagnostics.isInWindow = isInWindow
            // A focus requested before the canvas was on screen (e.g. opening a review) runs now.
            if isInWindow, !self.isPageImageLoading, let box = self.pendingFocus {
                self.pendingFocus = nil
                DispatchQueue.main.async { [weak self] in
                    self?.focus(on: box)
                }
            }
        }
        canvas.onBadgeTap = { [weak self] id in
            self?.onBadgeTapped?(id)
        }
        canvas.underlay.badgeLayer.badges = badges
        canvas.underlay.badgeLayer.showsBadges = showsBadges
        let interaction = UIPencilInteraction()
        interaction.delegate = PencilTapHandler.shared
        PencilTapHandler.shared.controller = self
        canvas.addInteraction(interaction)
        if let page {
            apply(pendingDrawing ?? latestDrawing, page: page, to: canvas)
            pendingDrawing = nil
        }
        refreshDiagnostics()
    }

    func detach(_ canvas: WorkbookCanvasView) {
        guard self.canvas === canvas else { return }
        flush()
        latestDrawing = canvas.drawing
        canvas.pencilSensor.onTouchBegan = nil
        canvas.onWindowChanged = nil
        canvas.onBadgeTap = nil
        self.canvas = nil
    }

    // MARK: - Pages

    /// Saves the current page's ink, then shows `newPage` on the same canvas. Returns the loaded drawing.
    @discardableResult
    func show(_ newPage: WorkbookPage) -> PKDrawing {
        flush()
        page = newPage
        pageToken += 1
        pendingFocus = nil
        setBadges([])
        ghostDrawing = newPage.ghostDrawingRelativePath.map { DrawingStore.shared.load(relativePath: $0) }
        ghostImage = nil
        let loaded = DrawingStore.shared.load(relativePath: newPage.drawingRelativePath)
        latestDrawing = loaded
        if let canvas {
            apply(loaded, page: newPage, to: canvas)
        } else {
            pendingDrawing = loaded
        }
        return loaded
    }

    func setWhitened(_ whitened: Bool) {
        guard var current = page, current.whitened != whitened else { return }
        current.whitened = whitened
        page = current
        pageToken += 1
        loadPageImage(current, token: pageToken)
    }

    private func apply(_ drawing: PKDrawing, page: WorkbookPage, to canvas: WorkbookCanvasView) {
        isLoadingDrawing = true
        canvas.drawing = drawing
        isLoadingDrawing = false
        canvas.undoManager?.removeAllActions()
        canvas.underlay.image = nil
        let aspect = aspects[page.pageIndex] ?? lastAspect
        canvas.showPage(size: WorkbookGeometry.canonicalSize(aspect: aspect))
        refreshGhost()
        diagnostics.strokeCount = drawing.strokes.count
        diagnostics.lastStrokeAt = nil
        refreshDiagnostics()
        loadPageImage(page, token: pageToken)
    }

    private func loadPageImage(_ page: WorkbookPage, token: Int) {
        isPageImageLoading = true
        Task { @MainActor [weak self] in
            let image = await PageImageStore.shared.image(pdfRelativePath: page.pdfRelativePath,
                                                          cacheKey: page.cacheKey,
                                                          pageIndex: page.pageIndex,
                                                          longSide: PageImageStore.workbookLongSide,
                                                          whitened: page.whitened)
            guard let self, token == self.pageToken else { return }
            self.isPageImageLoading = false
            guard let canvas = self.canvas else { return }
            if let image {
                let aspect = image.size.height / max(1, image.size.width)
                self.aspects[page.pageIndex] = aspect
                self.lastAspect = aspect
                canvas.underlay.image = image
                canvas.updatePageSize(WorkbookGeometry.canonicalSize(aspect: aspect))
                self.refreshGhost()
                self.refreshDiagnostics()
                self.prefetchNeighbors(of: page)
            }
            if let box = self.pendingFocus {
                self.pendingFocus = nil
                // Let the refit from the new page size settle first.
                DispatchQueue.main.async { [weak self] in
                    self?.focus(on: box)
                }
            }
        }
    }

    private func prefetchNeighbors(of page: WorkbookPage) {
        Task.detached(priority: .utility) {
            for index in [page.pageIndex + 1, page.pageIndex - 1] where index >= 0 {
                await PageImageStore.shared.prefetch(pdfRelativePath: page.pdfRelativePath,
                                                     cacheKey: page.cacheKey,
                                                     pageIndex: index,
                                                     longSide: PageImageStore.workbookLongSide,
                                                     whitened: page.whitened)
            }
        }
    }

    // MARK: - Badges, focus & review ghost

    func setBadges(_ newBadges: [PageBadge]) {
        badges = newBadges
        canvas?.underlay.badgeLayer.badges = newBadges
    }

    func setBadgesVisible(_ visible: Bool) {
        showsBadges = visible
        canvas?.underlay.badgeLayer.showsBadges = visible
    }

    /// Zooms to `box` and blinks a highlight around it. Waits for the page image when it is still loading.
    func focus(on box: NormalizedRect) {
        guard let canvas, canvas.window != nil, !isPageImageLoading else {
            pendingFocus = box
            return
        }
        let size = canvas.pageSize
        canvas.focus(on: box.canonicalRect(in: size), animated: true)
        canvas.underlay.badgeLayer.flash(box)
    }

    func setGhostVisible(_ visible: Bool) {
        guard isGhostVisible != visible else { return }
        isGhostVisible = visible
        refreshGhost()
    }

    var hasGhost: Bool {
        !(ghostDrawing?.strokes.isEmpty ?? true)
    }

    /// Renders the original ink once per page size; the underlay scales it with the zoom like the page image.
    private func refreshGhost() {
        guard let canvas else { return }
        guard isGhostVisible, let ghostDrawing, !ghostDrawing.strokes.isEmpty else {
            canvas.underlay.ghostInk = nil
            return
        }
        let size = canvas.pageSize
        if ghostImage == nil || ghostImageSize != size {
            var image: UIImage?
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                image = ghostDrawing.image(from: CGRect(origin: .zero, size: size), scale: 2)
            }
            ghostImage = image
            ghostImageSize = size
        }
        canvas.underlay.ghostInk = ghostImage
    }

    // MARK: - Ink

    func drawingDidChange() {
        guard !isLoadingDrawing, let canvas else { return }
        let current = canvas.drawing
        latestDrawing = current
        isDirty = true
        diagnostics.strokeCount = current.strokes.count
        diagnostics.lastStrokeAt = Date()
        onDrawingChanged?(current)
        scheduleSave()
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flush()
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + WorkbookCanvasController.saveDebounceSeconds, execute: work)
    }

    /// Hands unsaved ink to `DrawingStore` right away (page change, break, background, leaving).
    func flush() {
        saveWork?.cancel()
        saveWork = nil
        guard isDirty, let page else { return }
        isDirty = false
        let snapshot = latestDrawing
        DrawingStore.shared.save(snapshot, relativePath: page.drawingRelativePath)
        onSaved?(snapshot)
    }

    func undo() {
        canvas?.undoManager?.undo()
    }

    func redo() {
        canvas?.undoManager?.redo()
    }

    /// Not undoable (PencilKit only records undo for strokes), so callers confirm first.
    func clearPage() {
        canvas?.drawing = PKDrawing()
    }

    // MARK: - Tools

    func setTool(_ newTool: CanvasTool) {
        if newTool != .eraser {
            lastPenTool = newTool
        }
        tool = newTool
        canvas?.tool = newTool.pkTool
    }

    /// Apple Pencil double tap: eraser ↔ last pen.
    func toggleEraser() {
        setTool(tool == .eraser ? lastPenTool : .eraser)
    }

    // MARK: - Input policy

    /// `resetDetection` forgets an earlier Pencil touch, so auto mode starts again from "any input".
    func setInputMode(_ mode: CanvasInputMode, resetDetection: Bool) {
        inputMode = mode
        if resetDetection {
            isPencilDetected = false
        }
        applyPolicy()
    }

    private var targetPolicy: PKCanvasViewDrawingPolicy {
        switch inputMode {
        case .auto: return isPencilDetected ? .pencilOnly : .anyInput
        case .pencilOnly: return .pencilOnly
        case .anyInput: return .anyInput
        }
    }

    private func applyPolicy() {
        let policy = targetPolicy
        effectivePolicy = policy
        if let canvas, canvas.drawingPolicy != policy {
            canvas.drawingPolicy = policy
        }
        diagnostics.drawingPolicy = policy
    }

    private func touchBegan(type: UITouch.TouchType) {
        diagnostics.lastTouchType = type
        diagnostics.lastTouchAt = Date()
        guard type == .pencil, !isPencilDetected else { return }
        isPencilDetected = true
        guard inputMode == .auto else { return }
        // Switch after the current touch is delivered so the first Pencil stroke is not interrupted.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyPolicy()
            self.showToast("Apple Pencil 감지 · 이제 손가락은 스크롤만 합니다")
        }
    }

    // MARK: - Toast & diagnostics

    func showToast(_ message: String) {
        toastWork?.cancel()
        toast = message
        let work = DispatchWorkItem { [weak self] in
            self?.toast = nil
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    func zoomDidChange() {
        refreshDiagnostics()
    }

    private func refreshDiagnostics() {
        guard let canvas else { return }
        diagnostics.drawingPolicy = canvas.drawingPolicy
        diagnostics.zoomScale = canvas.zoomScale
        diagnostics.fitScale = canvas.fitScale
        diagnostics.canonicalSize = canvas.pageSize
        diagnostics.isInWindow = canvas.window != nil
    }
}

/// `UIPencilInteraction` holds its delegate weakly; this keeps one alive and routes to the visible workbook.
final class PencilTapHandler: NSObject, UIPencilInteractionDelegate {
    static let shared = PencilTapHandler()
    weak var controller: WorkbookCanvasController?

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        switch UIPencilInteraction.preferredTapAction {
        case .switchEraser, .switchPrevious:
            controller?.toggleEraser()
        default:
            break
        }
    }
}
