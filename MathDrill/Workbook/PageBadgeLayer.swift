import UIKit

/// One O/△/X mark drawn on the PDF page, positioned by the problem's page-normalized box.
struct PageBadge: Equatable {
    let id: UUID
    let box: NormalizedRect
    let mark: String
    let color: UIColor
}

/// Lives inside `PageUnderlayView` (canonical coordinates, below the ink, never hit-tested).
/// Taps reach it only through `BadgeTapRecognizer` on the canvas.
final class PageBadgeLayerView: UIView {
    static let badgeSize: CGFloat = 40
    /// Labels are scaled up with the page zoom; render them sharper than the screen scale.
    private static let renderScale: CGFloat = 6

    private var labels: [UUID: UILabel] = [:]
    private let focusView = UIView()

    var badges: [PageBadge] = [] {
        didSet {
            guard badges != oldValue else { return }
            rebuild()
        }
    }

    /// Hides only the marks; the focus highlight still blinks when badges are off.
    var showsBadges = true {
        didSet {
            guard showsBadges != oldValue else { return }
            for label in labels.values {
                label.isHidden = !showsBadges
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        focusView.isUserInteractionEnabled = false
        focusView.layer.borderColor = UIColor.systemYellow.cgColor
        focusView.layer.borderWidth = 5
        focusView.layer.cornerRadius = 8
        focusView.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.12)
        focusView.alpha = 0
        addSubview(focusView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for badge in badges {
            labels[badge.id]?.frame = frame(for: badge)
        }
    }

    /// Badge under `point` (this view's coordinates), with a generous touch margin.
    func badgeID(at point: CGPoint) -> UUID? {
        guard showsBadges else { return nil }
        let hits = badges.filter { frame(for: $0).insetBy(dx: -14, dy: -14).contains(point) }
        return hits.min { distance(from: point, to: frame(for: $0)) < distance(from: point, to: frame(for: $1)) }?.id
    }

    /// Blinks a highlight around `box` for about 1.5 seconds.
    func flash(_ box: NormalizedRect) {
        let rect = box.canonicalRect(in: bounds.size).insetBy(dx: -8, dy: -8)
        focusView.layer.removeAllAnimations()
        focusView.frame = rect
        focusView.alpha = 0
        bringSubviewToFront(focusView)
        UIView.animateKeyframes(withDuration: 1.5, delay: 0, options: [.beginFromCurrentState]) {
            for step in 0..<6 {
                UIView.addKeyframe(withRelativeStartTime: Double(step) / 6, relativeDuration: 1.0 / 6) {
                    self.focusView.alpha = step % 2 == 0 ? 1 : 0.2
                }
            }
        } completion: { _ in
            UIView.animate(withDuration: 0.3) { self.focusView.alpha = 0 }
        }
    }

    private func rebuild() {
        let ids = Set(badges.map(\.id))
        for (id, label) in labels where !ids.contains(id) {
            label.removeFromSuperview()
            labels[id] = nil
        }
        for badge in badges {
            let label = labels[badge.id] ?? makeLabel()
            labels[badge.id] = label
            label.text = badge.mark
            label.textColor = badge.color
            label.backgroundColor = badge.color.withAlphaComponent(0.14)
            label.layer.borderColor = badge.color.cgColor
            label.isHidden = !showsBadges
            label.frame = frame(for: badge)
        }
        bringSubviewToFront(focusView)
    }

    private func makeLabel() -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: 26, weight: .heavy)
        label.textAlignment = .center
        label.layer.cornerRadius = PageBadgeLayerView.badgeSize / 2
        label.layer.borderWidth = 2.5
        label.layer.masksToBounds = true
        label.contentScaleFactor = PageBadgeLayerView.renderScale
        label.isUserInteractionEnabled = false
        addSubview(label)
        return label
    }

    /// Top-left corner of the printed problem, like a teacher circling the problem number.
    private func frame(for badge: PageBadge) -> CGRect {
        let rect = badge.box.canonicalRect(in: bounds.size)
        let size = PageBadgeLayerView.badgeSize
        let x = min(max(2, rect.minX - size * 0.35), max(2, bounds.width - size - 2))
        let y = min(max(2, rect.minY - size * 0.35), max(2, bounds.height - size - 2))
        return CGRect(x: x, y: y, width: size, height: size)
    }

    private func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        hypot(point.x - rect.midX, point.y - rect.midY)
    }
}

/// Finger taps only (a Pencil tap is a stroke). Never cancels or delays touches, so ink and scrolling are untouched.
final class BadgeTapRecognizer: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
