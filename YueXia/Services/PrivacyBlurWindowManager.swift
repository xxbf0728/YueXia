import UIKit

@MainActor
final class PrivacyBlurWindowManager {
    static let shared = PrivacyBlurWindowManager()
    private var blurWindow: UIWindow?
    var isEnabled: () -> Bool = { true }

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func handleWillResignActive() {
        guard isEnabled(), blurWindow == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive })
        else { return }

        let win = UIWindow(windowScene: scene)
        win.windowLevel = .alert + 100
        win.backgroundColor = .clear
        if let activeStyle = scene.windows.first?.overrideUserInterfaceStyle {
            win.overrideUserInterfaceStyle = activeStyle
        }

        let vc = UIViewController()
        vc.view.backgroundColor = .clear
        let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        blurView.frame = vc.view.bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        vc.view.addSubview(blurView)

        win.rootViewController = vc
        win.isHidden = false
        blurWindow = win
    }

    @objc private func handleDidBecomeActive() {
        guard let win = blurWindow else { return }
        blurWindow = nil
        win.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.18, animations: {
            win.alpha = 0
        }, completion: { _ in
            win.isHidden = true
        })
    }
}
