import UIKit

@MainActor
enum PaperTextureGenerator {
    private static var darkTile: UIImage?
    private static var lightTile: UIImage?

    static func tileImage(isDark: Bool) -> UIImage {
        if isDark, let cached = darkTile { return cached }
        if !isDark, let cached = lightTile { return cached }

        let size = CGSize(width: 128, height: 128)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3.0
        format.opaque = false
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            // 1. 极细密纵向莱妮竖纹（间距 2.5pt，克制低透明度不抢字）
            var x: CGFloat = 0
            var toggle = false
            while x < size.width {
                let color: UIColor = isDark
                    ? (toggle ? UIColor.white.withAlphaComponent(0.022) : UIColor.black.withAlphaComponent(0.032))
                    : (toggle ? UIColor.black.withAlphaComponent(0.020) : UIColor.white.withAlphaComponent(0.025))
                cg.setFillColor(color.cgColor)
                cg.fill(CGRect(x: x, y: 0, width: 1.0, height: size.height))
                x += 2.5
                toggle.toggle()
            }
            // 2. 极轻微哑光纸纤维颗粒噪点（固定种子保证稳定）
            var seed: UInt64 = isDark ? 0x5EED_DA4C : 0x5EED_1167
            for _ in 0..<900 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let px = CGFloat((seed >> 16) % 128)
                let py = CGFloat((seed >> 32) % 128)
                let bright = ((seed >> 8) & 1) == 0
                let alpha: CGFloat = isDark ? (bright ? 0.022 : 0.030) : (bright ? 0.018 : 0.022)
                cg.setFillColor((bright ? UIColor.white : UIColor.black).withAlphaComponent(alpha).cgColor)
                cg.fill(CGRect(x: px, y: py, width: 1.0, height: 1.0))
            }
        }
        if isDark { darkTile = img } else { lightTile = img }
        return img
    }
}
