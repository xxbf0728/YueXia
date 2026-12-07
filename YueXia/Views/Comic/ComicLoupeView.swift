import SwiftUI
import UIKit

struct ComicLoupeView: View {
    let image: UIImage
    let normalizedPoint: CGPoint // 0...1 in image coordinates
    let screenPoint: CGPoint
    let containerSize: CGSize
    var magnification: CGFloat = 2.8
    var diameter: CGFloat = 158

    private var croppedPatch: UIImage? {
        guard let cg = image.cgImage else { return nil }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        guard w > 10, h > 10 else { return nil }

        let patchSize = min(w, h) / (magnification * 1.65)
        let centerX = max(0, min(1, normalizedPoint.x)) * w
        let centerY = max(0, min(1, normalizedPoint.y)) * h
        let originX = max(0, min(w - patchSize, centerX - patchSize / 2))
        let originY = max(0, min(h - patchSize, centerY - patchSize / 2))
        let cropRect = CGRect(x: originX, y: originY, width: patchSize, height: patchSize)

        guard let cropped = cg.cropping(to: cropRect) else { return nil }
        return UIImage(cgImage: cropped, scale: 1.0, orientation: image.imageOrientation)
    }

    private var loupeCenter: CGPoint {
        let half = diameter / 2
        let x = max(half + 12, min(containerSize.width - half - 12, screenPoint.x))
        let preferredY = screenPoint.y - half - 54
        let y = preferredY > half + 16 ? preferredY : min(containerSize.height - half - 130, screenPoint.y + half + 54)
        return CGPoint(x: x, y: y)
    }

    var body: some View {
        if let patch = croppedPatch {
            ZStack(alignment: .bottom) {
                Image(uiImage: patch)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())

                Text(String(format: "%.1f×", magnification))
                    .font(.system(size: 11, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.68), in: Capsule())
                    .padding(.bottom, 8)
            }
            .overlay(
                Circle()
                    .stroke(Color.white.opacity(0.92), lineWidth: 3)
            )
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            .position(loupeCenter)
            .allowsHitTesting(false)
        }
    }
}
