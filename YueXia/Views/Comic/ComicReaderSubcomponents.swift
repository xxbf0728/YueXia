import SwiftUI
import UIKit

struct ComicPullToDismissBridge: UIViewControllerRepresentable {
    let isEnabled: Bool
    let onDragChanged: (CGFloat) -> Void
    let onDragCancelled: () -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            onDragChanged: onDragChanged,
            onDragCancelled: onDragCancelled,
            onDismiss: onDismiss
        )
    }

    func makeUIViewController(context: Context) -> BridgeViewController {
        let vc = BridgeViewController()
        vc.coordinator = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: BridgeViewController, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onDragChanged = onDragChanged
        context.coordinator.onDragCancelled = onDragCancelled
        context.coordinator.onDismiss = onDismiss
        context.coordinator.attachIfNeeded(from: uiViewController)
    }

    static func dismantleUIViewController(_ uiViewController: BridgeViewController, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeViewController: UIViewController {
        weak var coordinator: Coordinator?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            coordinator?.attachIfNeeded(from: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            coordinator?.attachIfNeeded(from: self)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            coordinator?.restoreInteractivePopGesture()
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var onDragChanged: (CGFloat) -> Void
        var onDragCancelled: () -> Void
        var onDismiss: () -> Void

        private weak var attachedView: UIView?
        private weak var disabledNavigationController: UINavigationController?
        private var panRecognizer: UIPanGestureRecognizer?

        init(
            isEnabled: Bool,
            onDragChanged: @escaping (CGFloat) -> Void,
            onDragCancelled: @escaping () -> Void,
            onDismiss: @escaping () -> Void
        ) {
            self.isEnabled = isEnabled
            self.onDragChanged = onDragChanged
            self.onDragCancelled = onDragCancelled
            self.onDismiss = onDismiss
        }

        func attachIfNeeded(from viewController: UIViewController) {
            guard let hostView = resolveHostView(from: viewController) else {
                if let nav = resolveNavigationController(from: viewController) {
                    nav.interactivePopGestureRecognizer?.isEnabled = false
                    disabledNavigationController = nav
                }
                return
            }

            if attachedView !== hostView || panRecognizer == nil {
                detach()

                let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
                pan.maximumNumberOfTouches = 1
                pan.cancelsTouchesInView = false
                pan.delegate = self
                hostView.addGestureRecognizer(pan)
                attachedView = hostView
                panRecognizer = pan
            }

            if let nav = resolveNavigationController(from: viewController) {
                nav.interactivePopGestureRecognizer?.isEnabled = false
                disabledNavigationController = nav
            }
        }

        func restoreInteractivePopGesture() {
            disabledNavigationController?.interactivePopGestureRecognizer?.isEnabled = true
            disabledNavigationController = nil
        }

        func detach() {
            restoreInteractivePopGesture()
            if let pan = panRecognizer, let view = attachedView {
                view.removeGestureRecognizer(pan)
            }
            panRecognizer = nil
            attachedView = nil
        }

        private func resolveNavigationController(from viewController: UIViewController) -> UINavigationController? {
            if let nav = viewController.navigationController {
                return nav
            }
            var current: UIViewController? = viewController
            while let parent = current?.parent {
                if let nav = parent as? UINavigationController {
                    return nav
                }
                current = parent
            }
            return nil
        }

        private func resolveHostView(from viewController: UIViewController) -> UIView? {
            var current: UIViewController? = viewController
            while let parent = current?.parent {
                if parent is UINavigationController || parent is UITabBarController {
                    break
                }
                current = parent
            }
            return current?.view ?? viewController.view.superview
        }

        private func hasZoomedScrollView(in view: UIView) -> Bool {
            if let sv = view as? UIScrollView,
               sv.maximumZoomScale > 1.01,
               sv.zoomScale > 1.01 {
                return true
            }
            for subview in view.subviews {
                if hasZoomedScrollView(in: subview) {
                    return true
                }
            }
            return false
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else {
                return false
            }
            let loc = pan.location(in: view)
            // 避开左右 44pt 边缘，不干扰翻页与侧边抽拉盒
            guard loc.x > 44, loc.x < view.bounds.width - 44 else { return false }
            let vel = pan.velocity(in: view)
            let trans = pan.translation(in: view)
            // 必须是明显向下的纯纵向手势（纵向速度 > 横向速度 * 2.0）
            guard vel.y > 0 && trans.y >= 0 && abs(vel.y) > abs(vel.x) * 2.0 else {
                return false
            }
            if hasZoomedScrollView(in: view) {
                return false
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let view = attachedView else { return }
            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)

            switch pan.state {
            case .changed:
                // 加入 18pt 死区，未超 18pt 绝不产生 1px 位移
                let rawY = translation.y
                let effectiveY = rawY > 18 ? (rawY - 18) : 0
                onDragChanged(effectiveY)
            case .ended:
                let rawY = translation.y
                let effectiveY = rawY > 18 ? (rawY - 18) : 0
                if effectiveY > 0 && rawY > abs(translation.x) * 1.5 && (effectiveY > 110 || (effectiveY > 40 && velocity.y > 600)) {
                    onDismiss()
                } else {
                    onDragCancelled()
                }
            case .cancelled, .failed:
                onDragCancelled()
            default:
                break
            }
        }
    }
}

struct ComicPageCurlView: UIViewControllerRepresentable {
    let itemCount: Int
    let currentIndex: Int
    let navigationOrientation: UIPageViewController.NavigationOrientation
    let onPageChanged: (Int) -> Void
    let pageBuilder: (Int) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: navigationOrientation,
            options: nil
        )
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .clear

        if let pan = controller.gestureRecognizers.compactMap({ $0 as? UIPanGestureRecognizer }).first {
            context.coordinator.curlPanGesture = pan
            context.coordinator.originalPanDelegate = pan.delegate
            pan.delegate = context.coordinator
        }

        if itemCount > 0 {
            let clamped = max(0, min(currentIndex, itemCount - 1))
            let vc = context.coordinator.hostingController(for: clamped)
            controller.setViewControllers([vc], direction: .forward, animated: false)
            context.coordinator.activeIndex = clamped
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIPageViewController, context: Context) {
        context.coordinator.parent = self
        guard itemCount > 0 else { return }
        guard !context.coordinator.isTransitioning else { return }
        let clamped = max(0, min(currentIndex, itemCount - 1))
        if context.coordinator.activeIndex != clamped {
            let wasUnset = context.coordinator.activeIndex < 0
            let dir: UIPageViewController.NavigationDirection = clamped >= context.coordinator.activeIndex ? .forward : .reverse
            let vc = context.coordinator.hostingController(for: clamped)
            context.coordinator.activeIndex = clamped
            uiViewController.setViewControllers([vc], direction: dir, animated: !wasUnset)
        } else if let currentVC = uiViewController.viewControllers?.first as? IndexedHostingController,
                  currentVC.index == clamped {
            currentVC.rootView = pageBuilder(clamped)
        } else {
            let vc = context.coordinator.hostingController(for: clamped)
            context.coordinator.activeIndex = clamped
            uiViewController.setViewControllers([vc], direction: .forward, animated: false)
        }
    }

    static func dismantleUIViewController(_ uiViewController: UIPageViewController, coordinator: Coordinator) {
        coordinator.curlPanGesture?.delegate = coordinator.originalPanDelegate
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        var parent: ComicPageCurlView
        var activeIndex: Int = -1
        var isTransitioning: Bool = false
        weak var curlPanGesture: UIPanGestureRecognizer?
        weak var originalPanDelegate: UIGestureRecognizerDelegate?

        init(parent: ComicPageCurlView) {
            self.parent = parent
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === curlPanGesture,
               let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: pan.view)
                if parent.navigationOrientation == .horizontal {
                    if abs(velocity.y) > abs(velocity.x) * 1.15 {
                        return false
                    }
                } else {
                    if abs(velocity.x) > abs(velocity.y) * 1.15 {
                        return false
                    }
                }
            }
            return originalPanDelegate?.gestureRecognizerShouldBegin?(gestureRecognizer) ?? true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            originalPanDelegate?.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            originalPanDelegate?.gestureRecognizer?(gestureRecognizer, shouldRecognizeSimultaneouslyWith: otherGestureRecognizer) ?? false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            originalPanDelegate?.gestureRecognizer?(gestureRecognizer, shouldRequireFailureOf: otherGestureRecognizer) ?? false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            originalPanDelegate?.gestureRecognizer?(gestureRecognizer, shouldBeRequiredToFailBy: otherGestureRecognizer) ?? false
        }

        func hostingController(for index: Int) -> IndexedHostingController {
            let vc = IndexedHostingController(index: index, rootView: parent.pageBuilder(index))
            vc.view.backgroundColor = .clear
            return vc
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let indexed = viewController as? IndexedHostingController else { return nil }
            let prev = indexed.index - 1
            guard prev >= 0, prev < parent.itemCount else { return nil }
            return hostingController(for: prev)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let indexed = viewController as? IndexedHostingController else { return nil }
            let next = indexed.index + 1
            guard next >= 0, next < parent.itemCount else { return nil }
            return hostingController(for: next)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            willTransitionTo pendingViewControllers: [UIViewController]
        ) {
            isTransitioning = true
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            isTransitioning = false
            guard let currentVC = pageViewController.viewControllers?.first as? IndexedHostingController else {
                return
            }
            activeIndex = currentVC.index
            if completed {
                parent.onPageChanged(currentVC.index)
            }
        }
    }

    final class IndexedHostingController: UIHostingController<AnyView> {
        let index: Int

        init(index: Int, rootView: AnyView) {
            self.index = index
            super.init(rootView: rootView)
        }

        @MainActor @preconcurrency required dynamic init?(coder aDecoder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }
}

struct ComicPageSlotView: View {
    let engine: ComicImageEngine?
    let vPage: VirtualComicPage
    let autoCrop: Bool
    let fitMode: ComicFitMode
    let tapZonesEnabled: Bool
    let size: CGSize
    let onTapLeftEdge: () -> Void
    let onTapRightEdge: () -> Void
    let onTapCenter: () -> Void
    let onLoupeChanged: (UIImage, (CGPoint, CGPoint)?) -> Void

    @State private var pageImage: UIImage?
    @State private var loadedKey: String = ""

    private var cacheKey: String {
        "\(vPage.id)-\(autoCrop)"
    }

    init(
        engine: ComicImageEngine?,
        vPage: VirtualComicPage,
        autoCrop: Bool,
        fitMode: ComicFitMode,
        tapZonesEnabled: Bool,
        size: CGSize,
        onTapLeftEdge: @escaping () -> Void,
        onTapRightEdge: @escaping () -> Void,
        onTapCenter: @escaping () -> Void,
        onLoupeChanged: @escaping (UIImage, (CGPoint, CGPoint)?) -> Void
    ) {
        self.engine = engine
        self.vPage = vPage
        self.autoCrop = autoCrop
        self.fitMode = fitMode
        self.tapZonesEnabled = tapZonesEnabled
        self.size = size
        self.onTapLeftEdge = onTapLeftEdge
        self.onTapRightEdge = onTapRightEdge
        self.onTapCenter = onTapCenter
        self.onLoupeChanged = onLoupeChanged
        let key = "\(vPage.id)-\(autoCrop)"
        let cached = engine?.cachedImage(for: vPage, autoCrop: autoCrop)
        _pageImage = State(initialValue: cached)
        _loadedKey = State(initialValue: cached == nil ? "" : key)
    }

    var body: some View {
        let displayImage = (loadedKey == cacheKey ? pageImage : nil)
            ?? engine?.cachedImage(for: vPage, autoCrop: autoCrop)

        Group {
            if let displayImage {
                ZoomableComicPageView(
                    image: displayImage,
                    fitMode: fitMode,
                    tapZonesEnabled: tapZonesEnabled,
                    onTapLeftEdge: onTapLeftEdge,
                    onTapRightEdge: onTapRightEdge,
                    onTapCenter: onTapCenter,
                    onLoupeChanged: { info in
                        onLoupeChanged(displayImage, info)
                    }
                )
                .frame(width: size.width, height: size.height)
            } else {
                ZStack {
                    Color.clear
                    ProgressView().tint(.white)
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .onTapGesture(perform: onTapCenter)
            }
        }
        .task(id: cacheKey) {
            if let cached = engine?.cachedImage(for: vPage, autoCrop: autoCrop) {
                pageImage = cached
                loadedKey = cacheKey
                return
            }
            guard let engine else { return }
            let loaded = await engine.loadImage(for: vPage, autoCrop: autoCrop)
            guard !Task.isCancelled else { return }
            if let loaded {
                pageImage = loaded
                loadedKey = cacheKey
            }
        }
    }
}
