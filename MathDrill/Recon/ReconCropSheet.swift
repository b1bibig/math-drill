import SwiftUI

/// Rectangle crop over the full-resolution page photo for one `[그림 생략]` slot.
struct ReconCropSheet: View {
    let image: UIImage
    let figureDescription: String?
    let onCrop: (NormalizedRect) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rect = NormalizedRect(x0: 200, y0: 300, x1: 800, y1: 600)
    @State private var dragOrigin: NormalizedRect?

    private static let minSide: Double = 30
    private static let handleSize: CGFloat = 28
    private static let space = "reconCrop"

    private enum Handle: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let figureDescription, !figureDescription.isEmpty {
                    Text("모델 설명: \(figureDescription)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                GeometryReader { geometry in
                    let frame = Self.fittedFrame(imageSize: image.size, in: geometry.size)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image)
                            .resizable()
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                        selectionOverlay(in: frame)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .coordinateSpace(name: Self.space)
                }
                Text("사각형 안을 끌어 옮기고, 모서리를 끌어 크기를 조절하세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .navigationTitle("그림 잘라 넣기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("넣기") {
                        onCrop(rect.clamped())
                        dismiss()
                    }
                }
            }
        }
    }

    private func selectionOverlay(in frame: CGRect) -> some View {
        let selection = viewRect(rect, in: frame)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(frame)
                path.addRect(selection)
            }
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            Rectangle()
                .stroke(Color.accentColor, lineWidth: 2)
                .background(Color.white.opacity(0.001))
                .frame(width: selection.width, height: selection.height)
                .offset(x: selection.minX, y: selection.minY)
                .gesture(moveGesture(in: frame))

            ForEach(Handle.allCases, id: \.self) { handle in
                let point = handlePoint(handle, of: selection)
                Circle()
                    .fill(Color.accentColor)
                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                    .frame(width: Self.handleSize, height: Self.handleSize)
                    .offset(x: point.x - Self.handleSize / 2, y: point.y - Self.handleSize / 2)
                    .gesture(resizeGesture(handle, in: frame))
            }
        }
    }

    // MARK: - Gestures

    private func moveGesture(in frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let start = dragOrigin ?? rect
                if dragOrigin == nil { dragOrigin = rect }
                let dx = Double(value.translation.width / max(frame.width, 1)) * NormalizedRect.scale
                let dy = Double(value.translation.height / max(frame.height, 1)) * NormalizedRect.scale
                let clampedDX = min(max(dx, -start.x0), NormalizedRect.scale - start.x1)
                let clampedDY = min(max(dy, -start.y0), NormalizedRect.scale - start.y1)
                rect = NormalizedRect(x0: start.x0 + clampedDX, y0: start.y0 + clampedDY,
                                      x1: start.x1 + clampedDX, y1: start.y1 + clampedDY)
            }
            .onEnded { _ in dragOrigin = nil }
    }

    private func resizeGesture(_ handle: Handle, in frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let x = min(max(Double((value.location.x - frame.minX) / max(frame.width, 1)), 0), 1) * NormalizedRect.scale
                let y = min(max(Double((value.location.y - frame.minY) / max(frame.height, 1)), 0), 1) * NormalizedRect.scale
                var next = rect
                switch handle {
                case .topLeft:
                    next.x0 = min(x, rect.x1 - Self.minSide)
                    next.y0 = min(y, rect.y1 - Self.minSide)
                case .topRight:
                    next.x1 = max(x, rect.x0 + Self.minSide)
                    next.y0 = min(y, rect.y1 - Self.minSide)
                case .bottomLeft:
                    next.x0 = min(x, rect.x1 - Self.minSide)
                    next.y1 = max(y, rect.y0 + Self.minSide)
                case .bottomRight:
                    next.x1 = max(x, rect.x0 + Self.minSide)
                    next.y1 = max(y, rect.y0 + Self.minSide)
                }
                rect = next.clamped()
            }
    }

    // MARK: - Geometry

    private func viewRect(_ rect: NormalizedRect, in frame: CGRect) -> CGRect {
        let local = rect.pixelRect(in: frame.size)
        return local.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    private func handlePoint(_ handle: Handle, of rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }

    static func fittedFrame(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (container.width - size.width) / 2, y: (container.height - size.height) / 2,
                      width: size.width, height: size.height)
    }
}
