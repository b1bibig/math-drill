import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit

/// Canonical page coordinates: every page is 1000pt wide and keeps its aspect ratio.
/// PKDrawing points are stored in this space, so ink never drifts across zoom, rotation or devices.
enum WorkbookGeometry {
    static let canonicalWidth: CGFloat = 1000
    static let maximumZoomFactor: CGFloat = 5
    /// A4-ish height/width until the real page image arrives.
    static let defaultAspect: CGFloat = 1.414

    static func canonicalSize(aspect: CGFloat) -> CGSize {
        CGSize(width: canonicalWidth, height: (canonicalWidth * max(0.1, aspect)).rounded())
    }
}

/// The PDF page image, living inside the canvas below PencilKit's own views.
/// Above the page: the original ink as a faint ghost (review mode) and the O/△/X badges.
final class PageUnderlayView: UIView {
    private let imageView = UIImageView()
    private let ghostInkView = UIImageView()
    let badgeLayer = PageBadgeLayerView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .white
        for view in [imageView, ghostInkView] {
            view.contentMode = .scaleToFill
            view.layer.minificationFilter = .trilinear
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
        ghostInkView.alpha = 0.35
        badgeLayer.frame = bounds
        badgeLayer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(badgeLayer)
    }

    var ghostInk: UIImage? {
        get { ghostInkView.image }
        set { ghostInkView.image = newValue }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var image: UIImage? {
        get { imageView.image }
        set { imageView.image = newValue }
    }
}

/// Reports the touch type of every touch on the canvas and then fails at once,
/// so it never delays, cancels or competes with PencilKit's drawing recognizer.
final class PencilSensingRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onTouchBegan: ((UITouch.TouchType) -> Void)?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let types = touches.map(\.type)
        if let type = types.first(where: { $0 == .pencil }) ?? types.first {
            onTouchBegan?(type)
        }
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

/// PKCanvasView is the one and only zoom/scroll container. The page image is its bottom-most subview,
/// sized in canonical points and scaled with `zoomScale`, so ink and page always zoom together.
final class WorkbookCanvasView: PKCanvasView {
    let underlay = PageUnderlayView(frame: CGRect(origin: .zero, size: WorkbookGeometry.canonicalSize(aspect: WorkbookGeometry.defaultAspect)))
    let pencilSensor = PencilSensingRecognizer()
    let badgeTap = BadgeTapRecognizer(target: nil, action: nil)
    private(set) var pageSize = WorkbookGeometry.canonicalSize(aspect: WorkbookGeometry.defaultAspect)
    private(set) var fitScale: CGFloat = 1
    var onWindowChanged: ((Bool) -> Void)?
    /// A finger tap landed on an O/△/X badge.
    var onBadgeTap: ((UUID) -> Void)?

    private var lastViewportSize: CGSize = .zero
    private var isRefitting = false
    private weak var popGestureNavigation: UINavigationController?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Light trait keeps ink colors stable; in dark mode PencilKit would otherwise invert them.
        overrideUserInterfaceStyle = .light
        backgroundColor = .clear
        isOpaque = false
        contentInsetAdjustmentBehavior = .never
        bouncesZoom = true
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        insertSubview(underlay, at: 0)
        addGestureRecognizer(pencilSensor)
        badgeTap.addTarget(self, action: #selector(handleBadgeTap(_:)))
        addGestureRecognizer(badgeTap)
    }

    @objc private func handleBadgeTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let onBadgeTap else { return }
        let badgeLayer = underlay.badgeLayer
        // `location(in:)` accounts for the underlay's zoom transform.
        if let id = badgeLayer.badgeID(at: recognizer.location(in: badgeLayer)) {
            onBadgeTap(id)
        }
    }

    /// Zooms so `rect` (canonical points) fills the viewport with some margin, then scrolls it to the center.
    func focus(on rect: CGRect, animated: Bool) {
        let viewport = bounds.size
        guard viewport.width > 1, viewport.height > 1, !rect.isNull, !rect.isInfinite else { return }
        let target = rect.insetBy(dx: -max(24, rect.width * 0.12), dy: -max(24, rect.height * 0.12))
        let fitting = min(viewport.width / max(1, target.width), viewport.height / max(1, target.height))
        let scale = min(max(fitting, minimumZoomScale), maximumZoomScale)
        if abs(scale - zoomScale) > 0.001 {
            setZoomScale(scale, animated: false)
        }
        syncContentLayout()

        let content = CGSize(width: pageSize.width * scale, height: pageSize.height * scale)
        let minX = -contentInset.left
        let minY = -contentInset.top
        let maxX = max(minX, content.width - viewport.width + contentInset.right)
        let maxY = max(minY, content.height - viewport.height + contentInset.bottom)
        let offset = CGPoint(x: min(max(target.midX * scale - viewport.width / 2, minX), maxX),
                             y: min(max(target.midY * scale - viewport.height / 2, minY), maxY))
        setContentOffset(offset, animated: animated)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeFirstResponder: Bool { true }

    // Viewport changes (rotation, Split View) refit here; layoutSubviews never touches contentSize.
    override var frame: CGRect {
        didSet { viewportMayHaveChanged() }
    }

    override var bounds: CGRect {
        didSet { viewportMayHaveChanged() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // PencilKit may add its own subviews later; the page must stay underneath the ink.
        if subviews.first !== underlay {
            sendSubviewToBack(underlay)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            disableEdgeSwipeBack()
            if lastViewportSize == .zero { viewportMayHaveChanged() }
        } else {
            restoreEdgeSwipeBack()
        }
        onWindowChanged?(window != nil)
    }

    /// New page: canonical size changes, zoom returns to fit-width and the view scrolls to the top.
    func showPage(size: CGSize) {
        pageSize = size
        refit(resetZoom: true)
    }

    /// Same page, refined size (real aspect ratio arrived): keep the user's zoom.
    func updatePageSize(_ size: CGSize) {
        guard abs(size.width - pageSize.width) > 0.5 || abs(size.height - pageSize.height) > 0.5 else { return }
        pageSize = size
        refit(resetZoom: false)
    }

    /// Called from `scrollViewDidZoom`: only the underlay transform, contentSize and centering insets change.
    func syncContentLayout() {
        let zoom = zoomScale
        let target = CGSize(width: pageSize.width * zoom, height: pageSize.height * zoom)
        if abs(contentSize.width - target.width) > 0.5 || abs(contentSize.height - target.height) > 0.5 {
            contentSize = target
        }
        if underlay.bounds.size != pageSize {
            underlay.bounds = CGRect(origin: .zero, size: pageSize)
        }
        underlay.transform = CGAffineTransform(scaleX: zoom, y: zoom)
        underlay.center = CGPoint(x: target.width / 2, y: target.height / 2)

        let insetX = max(0, (bounds.width - target.width) / 2)
        let insetY = max(0, (bounds.height - target.height) / 2)
        let inset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        if contentInset != inset {
            contentInset = inset
        }
    }

    private func viewportMayHaveChanged() {
        let size = bounds.size
        guard abs(size.width - lastViewportSize.width) > 0.5 || abs(size.height - lastViewportSize.height) > 0.5 else { return }
        lastViewportSize = size
        refit(resetZoom: false)
    }

    private func refit(resetZoom: Bool) {
        guard !isRefitting else { return }
        let viewport = bounds.size
        guard viewport.width > 1, viewport.height > 1 else { return }
        isRefitting = true
        defer { isRefitting = false }

        let wasAtFit = zoomScale <= fitScale * 1.01
        let newFit = viewport.width / pageSize.width
        fitScale = newFit
        minimumZoomScale = newFit
        maximumZoomScale = newFit * WorkbookGeometry.maximumZoomFactor
        if resetZoom || wasAtFit || zoomScale < newFit || zoomScale > maximumZoomScale {
            let target = (resetZoom || wasAtFit) ? newFit : min(max(zoomScale, newFit), maximumZoomScale)
            setZoomScale(target, animated: false)
        }
        syncContentLayout()
        if resetZoom {
            setContentOffset(CGPoint(x: -contentInset.left, y: -contentInset.top), animated: false)
        }
    }

    // MARK: - Edge swipe

    /// A stroke that starts at the left edge must not pop the navigation stack.
    private func disableEdgeSwipeBack() {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController, let navigation = controller.navigationController {
                navigation.interactivePopGestureRecognizer?.isEnabled = false
                popGestureNavigation = navigation
                return
            }
            responder = current.next
        }
    }

    private func restoreEdgeSwipeBack() {
        popGestureNavigation?.interactivePopGestureRecognizer?.isEnabled = true
        popGestureNavigation = nil
    }
}

struct WorkbookCanvasRepresentable: UIViewRepresentable {
    let controller: WorkbookCanvasController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> WorkbookCanvasView {
        let canvas = WorkbookCanvasView(frame: .zero)
        canvas.delegate = context.coordinator
        controller.attach(canvas)
        return canvas
    }

    /// Intentionally empty: drawing, tool, policy and contentSize are owned by the controller,
    /// so SwiftUI re-renders can never reset ink, undo history or zoom.
    func updateUIView(_ canvas: WorkbookCanvasView, context: Context) {}

    static func dismantleUIView(_ canvas: WorkbookCanvasView, coordinator: Coordinator) {
        coordinator.controller.detach(canvas)
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let controller: WorkbookCanvasController

        init(controller: WorkbookCanvasController) {
            self.controller = controller
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            controller.drawingDidChange()
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? WorkbookCanvasView)?.syncContentLayout()
            controller.zoomDidChange()
        }
    }
}
