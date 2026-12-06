import SwiftUI

struct ComicAnnotationOverlay: View {
    let annotations: [AnnotationItem]
    let imageDisplayRect: CGRect
    let isAnnotationMode: Bool
    let activeColor: HighlightColor
    let onCreatePin: (CGPoint) -> Void
    let onCreateBox: (NormalizedRect) -> Void
    let onTapAnnotation: (AnnotationItem) -> Void

    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Render saved annotations mapped onto current image rect
            ForEach(Array(annotations.enumerated()), id: \.element.id) { index, item in
                if item.kind == .comicPin,
                   let nx = item.normalizedX,
                   let ny = item.normalizedY {
                    let pt = CGPoint(
                        x: imageDisplayRect.minX + CGFloat(nx) * imageDisplayRect.width,
                        y: imageDisplayRect.minY + CGFloat(ny) * imageDisplayRect.height
                    )
                    Button {
                        onTapAnnotation(item)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(item.color.swiftUIColor)
                                .frame(width: 26, height: 26)
                                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                            Text("\(index + 1)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain)
                    .position(pt)
                } else if item.kind == .comicBox,
                          let rect = item.normalizedRect {
                    let boxFrame = CGRect(
                        x: imageDisplayRect.minX + CGFloat(rect.x) * imageDisplayRect.width,
                        y: imageDisplayRect.minY + CGFloat(rect.y) * imageDisplayRect.height,
                        width: max(18, CGFloat(rect.width) * imageDisplayRect.width),
                        height: max(18, CGFloat(rect.height) * imageDisplayRect.height)
                    )
                    Button {
                        onTapAnnotation(item)
                    } label: {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(item.color.swiftUIColor.opacity(0.18))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .stroke(item.color.swiftUIColor, lineWidth: 2)
                            )
                            .overlay(alignment: .topLeading) {
                                Text("\(index + 1)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(item.color.swiftUIColor, in: Capsule())
                                    .offset(x: -4, y: -10)
                            }
                    }
                    .buttonStyle(.plain)
                    .frame(width: boxFrame.width, height: boxFrame.height)
                    .position(x: boxFrame.midX, y: boxFrame.midY)
                }
            }

            // Annotation capture layer when Annotation Mode is active
            if isAnnotationMode && imageDisplayRect.width > 10 && imageDisplayRect.height > 10 {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                guard imageDisplayRect.contains(value.location) else { return }
                                let nx = Double((value.location.x - imageDisplayRect.minX) / imageDisplayRect.width)
                                let ny = Double((value.location.y - imageDisplayRect.minY) / imageDisplayRect.height)
                                onCreatePin(CGPoint(x: max(0, min(1, nx)), y: max(0, min(1, ny))))
                            }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 14)
                            .onChanged { value in
                                if dragStart == nil { dragStart = value.startLocation }
                                dragCurrent = value.location
                            }
                            .onEnded { value in
                                defer {
                                    dragStart = nil
                                    dragCurrent = nil
                                }
                                let p1 = clampPoint(value.startLocation, to: imageDisplayRect)
                                let p2 = clampPoint(value.location, to: imageDisplayRect)
                                let w = abs(p2.x - p1.x)
                                let h = abs(p2.y - p1.y)
                                guard w > 18 && h > 18 else { return }
                                let rect = NormalizedRect(
                                    x: Double((min(p1.x, p2.x) - imageDisplayRect.minX) / imageDisplayRect.width),
                                    y: Double((min(p1.y, p2.y) - imageDisplayRect.minY) / imageDisplayRect.height),
                                    width: Double(w / imageDisplayRect.width),
                                    height: Double(h / imageDisplayRect.height)
                                )
                                onCreateBox(rect)
                            }
                    )

                if let dragStart, let dragCurrent {
                    let previewRect = CGRect(
                        x: min(dragStart.x, dragCurrent.x),
                        y: min(dragStart.y, dragCurrent.y),
                        width: abs(dragCurrent.x - dragStart.x),
                        height: abs(dragCurrent.y - dragStart.y)
                    )
                    RoundedRectangle(cornerRadius: 4)
                        .fill(activeColor.swiftUIColor.opacity(0.22))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(activeColor.swiftUIColor, style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
                        )
                        .frame(width: previewRect.width, height: previewRect.height)
                        .position(x: previewRect.midX, y: previewRect.midY)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func clampPoint(_ pt: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(
            x: max(rect.minX, min(rect.maxX, pt.x)),
            y: max(rect.minY, min(rect.maxY, pt.y))
        )
    }
}
