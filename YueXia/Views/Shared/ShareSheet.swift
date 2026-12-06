import SwiftUI
import UIKit

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct BrightnessHelper {
    static func apply(_ value: Double) {
        for scene in UIApplication.shared.connectedScenes {
            if let windowScene = scene as? UIWindowScene {
                windowScene.screen.brightness = CGFloat(max(0.05, min(1.0, value)))
            }
        }
    }

    static var currentSystemBrightness: Double {
        for scene in UIApplication.shared.connectedScenes {
            if let windowScene = scene as? UIWindowScene {
                return Double(windowScene.screen.brightness)
            }
        }
        return 0.75
    }
}
