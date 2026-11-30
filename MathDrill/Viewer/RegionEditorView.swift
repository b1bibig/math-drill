import SwiftUI

/// Shows a page image with editable problem rectangles: drag inside a box to move it,
/// drag a corner handle to resize, and (when drawing is enabled) drag on empty space to add one.
struct RegionEditorView: View {
    let image: UIImage
    @Binding var regions: [EditableRegion]
    @Binding var selectedID: UUID?
    let isDrawingEnabled: Bool
    let makeNumber: () -> String

    @State private var draftStart: CGPoint?
    @State private var draftEnd: CGPoint?

    private static let minimumDraftSide: CGFloat = 16

    var body: some View {
        GeometryReader { proxy in
            let fitted = RegionEditorView.fittedRect(imageSize: image.size, in: proxy.size)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)
                    .position(x: fitted.midX, y: fitted.midY)

                backgroundLayer(fitted: fitted)

                ForEach($regions) { $region in
                    RegionBoxView(region: $region,
                                  canvas: fitted,
                                  isSelected: selectedID == region.id,
                                  onSelect: { selectedID = region.id })
                }

                draftLayer(fitted: fitted)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func backgroundLayer(fitted: CGRect) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: fitted.width, height: fitted.height)
            .position(x: fitted.midX, y: fitted.midY)
            .onTapGesture { selectedID = nil }
            .gesture(drawGesture(fitted: fitted),
                     including: isDrawingEnabled ? GestureMask.all : GestureMask.subviews)
    }

    @ViewBuilder
    private func draftLayer(fitted: CGRect) -> some View {
        if let start = draftStart, let end = draftEnd {
            let rect = RegionEditorView.rect(from: start, to: end)
            Rectangle()
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .background(Color.accentColor.opacity(0.08))
                .frame(width: rect.width, height: rect.height)
                .position(x: fitted.minX + rect.midX, y: fitted.minY + rect.midY)
                .allowsHitTesting(false)
        }
    }

    private func drawGesture(fitted: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                draftStart = RegionEditorView.clampPoint(value.startLocation, to: fitted.size)
                draftEnd = RegionEditorView.clampPoint(value.location, to: fitted.size)
            }
            .onEnded { value in
                let start = RegionEditorView.clampPoint(value.startLocation, to: fitted.size)
                let end = RegionEditorView.clampPoint(value.location, to: fitted.size)
                draftStart = nil
                draftEnd = nil
                let rect = RegionEditorView.rect(from: start, to: end)
                guard rect.width >= RegionEditorView.minimumDraftSide,
                      rect.height >= RegionEditorView.minimumDraftSide else { return }
                let normalized = NormalizedRect.fromPixelRect(rect, in: fitted.size)
                let region = EditableRegion(manualRect: normalized, number: makeNumber())
                regions.append(region)
                selectedID = region.id
            }
    }

    static func fittedRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return .zero
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (container.width - size.width) / 2,
                      y: (container.height - size.height) / 2,
                      width: size.width,
                      height: size.height)
    }

    static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    static func clampPoint(_ point: CGPoint, to size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }
}

private struct RegionBoxView: View {
    @Binding var region: EditableRegion
    let canvas: CGRect
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var moveOrigin: NormalizedRect?
    @State private var resizeOrigin: NormalizedRect?

    private static let minimumSide: Double = 12
    private static let handleSize: CGFloat = 28

    private var frame: CGRect {
        region.rect.pixelRect(in: canvas.size).offsetBy(dx: canvas.minX, dy: canvas.minY)
    }

    private var tint: Color {
        if isSelected { return .accentColor }
        return region.problemID == nil ? .orange : .green
    }

    var body: some View {
        let box = frame
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(tint.opacity(isSelected ? 0.14 : 0.07))
                .overlay(Rectangle().stroke(tint, lineWidth: isSelected ? 3 : 2))
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
                .gesture(moveGesture)

            Text(region.number.isEmpty ? "?" : region.number)
                .font(.caption.bold())
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(tint, in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(.white)
                .offset(x: 2, y: 2)
                .allowsHitTesting(false)

            if isSelected {
                handle(corner: .topLeading)
                    .offset(x: -RegionBoxView.handleSize / 2, y: -RegionBoxView.handleSize / 2)
                handle(corner: .bottomTrailing)
                    .offset(x: box.width - RegionBoxView.handleSize / 2,
                            y: box.height - RegionBoxView.handleSize / 2)
            }
        }
        .frame(width: box.width, height: box.height, alignment: .topLeading)
        .position(x: box.midX, y: box.midY)
    }

    private enum Corner {
        case topLeading
        case bottomTrailing
    }

    private func handle(corner: Corner) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Color.accentColor, lineWidth: 3))
            .frame(width: RegionBoxView.handleSize, height: RegionBoxView.handleSize)
            .contentShape(Circle())
            .gesture(resizeGesture(corner: corner))
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                onSelect()
                let start = moveOrigin ?? region.rect
                if moveOrigin == nil { moveOrigin = start }
                let delta = normalizedDelta(value.translation)
                let dx = min(max(delta.width, -start.x0), NormalizedRect.scale - start.x1)
                let dy = min(max(delta.height, -start.y0), NormalizedRect.scale - start.y1)
                region.rect = NormalizedRect(x0: start.x0 + dx, y0: start.y0 + dy,
                                             x1: start.x1 + dx, y1: start.y1 + dy)
                region.rectChanged = true
            }
            .onEnded { _ in moveOrigin = nil }
    }

    private func resizeGesture(corner: Corner) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let start = resizeOrigin ?? region.rect
                if resizeOrigin == nil { resizeOrigin = start }
                let delta = normalizedDelta(value.translation)
                var next = start
                switch corner {
                case .topLeading:
                    next.x0 = min(max(start.x0 + delta.width, 0), start.x1 - RegionBoxView.minimumSide)
                    next.y0 = min(max(start.y0 + delta.height, 0), start.y1 - RegionBoxView.minimumSide)
                case .bottomTrailing:
                    next.x1 = max(min(start.x1 + delta.width, NormalizedRect.scale), start.x0 + RegionBoxView.minimumSide)
                    next.y1 = max(min(start.y1 + delta.height, NormalizedRect.scale), start.y0 + RegionBoxView.minimumSide)
                }
                region.rect = next
                region.rectChanged = true
            }
            .onEnded { _ in resizeOrigin = nil }
    }

    private func normalizedDelta(_ translation: CGSize) -> (width: Double, height: Double) {
        guard canvas.width > 0, canvas.height > 0 else { return (0, 0) }
        return (Double(translation.width / canvas.width) * NormalizedRect.scale,
                Double(translation.height / canvas.height) * NormalizedRect.scale)
    }
}
