import SwiftUI
import UIKit

struct ComicPullToDismissBridge: UIViewControllerRepresentable {
    let isEnabled: Bool
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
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
        context.coordinator.onDismiss = onDismiss
        if uiViewController.isActive {
            context.coordinator.attachIfNeeded(from: uiViewController)
        }
    }

    static func dismantleUIViewController(_ uiViewController: BridgeViewController, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeViewController: UIViewController {
        weak var coordinator: Coordinator?
        private(set) var isActive = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent != nil && isActive {
                coordinator?.attachIfNeeded(from: self)
            }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isActive = true
            coordinator?.resetDismissState()
            coordinator?.attachIfNeeded(from: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isActive = true
            coordinator?.attachIfNeeded(from: self)
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.coordinator?.disableNavigationBackGestures(from: self)
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isActive = false
            coordinator?.restoreInteractivePopGesture()
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var onDismiss: () -> Void

        private weak var attachedView: UIView?
        private weak var disabledNavigationController: UINavigationController?
        private var disabledEdgePanRecognizers: [UIScreenEdgePanGestureRecognizer] = []
        private var panRecognizer: UIPanGestureRecognizer?
        private var hasTriggeredDismiss = false

        init(
            isEnabled: Bool,
            onDismiss: @escaping () -> Void
        ) {
            self.isEnabled = isEnabled
            self.onDismiss = onDismiss
        }

        func resetDismissState() {
            hasTriggeredDismiss = false
        }

        func attachIfNeeded(from viewController: UIViewController) {
            disableNavigationBackGestures(from: viewController)

            guard let hostView = resolveHostView(from: viewController) else {
                return
            }

            if attachedView !== hostView || panRecognizer == nil {
                if let pan = panRecognizer, let view = attachedView {
                    view.removeGestureRecognizer(pan)
                }
                panRecognizer = nil
                attachedView = nil

                let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
                pan.maximumNumberOfTouches = 1
                pan.cancelsTouchesInView = false
                pan.delegate = self
                hostView.addGestureRecognizer(pan)
                attachedView = hostView
                panRecognizer = pan
            }
        }

        func disableNavigationBackGestures(from viewController: UIViewController) {
            guard let nav = resolveNavigationController(from: viewController) else { return }
            nav.interactivePopGestureRecognizer?.isEnabled = false
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                nav.interactiveContentPopGestureRecognizer?.isEnabled = false
            }
            #endif
            disabledNavigationController = nav

            disableLeftEdgePanRecognizers(in: nav.view)
            if let hostView = resolveHostView(from: viewController),
               hostView !== nav.view,
               !hostView.isDescendant(of: nav.view) {
                disableLeftEdgePanRecognizers(in: hostView)
            }
        }

        private func disableLeftEdgePanRecognizers(in view: UIView) {
            for recognizer in view.gestureRecognizers ?? [] {
                if let edgePan = recognizer as? UIScreenEdgePanGestureRecognizer,
                   edgePan.edges.contains(.left),
                   edgePan.isEnabled {
                    edgePan.isEnabled = false
                    if !disabledEdgePanRecognizers.contains(where: { $0 === edgePan }) {
                        disabledEdgePanRecognizers.append(edgePan)
                    }
                }
            }
            for subview in view.subviews {
                disableLeftEdgePanRecognizers(in: subview)
            }
        }

        func restoreInteractivePopGesture() {
            if let nav = disabledNavigationController {
                nav.interactivePopGestureRecognizer?.isEnabled = true
                #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    nav.interactiveContentPopGestureRecognizer?.isEnabled = true
                }
                #endif
            }
            disabledNavigationController = nil
            for edgePan in disabledEdgePanRecognizers {
                edgePan.isEnabled = true
            }
            disabledEdgePanRecognizers.removeAll()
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
                if let nav = parent.navigationController {
                    return nav
                }
                current = parent
            }
            var responder: UIResponder? = viewController.view
            while let next = responder?.next {
                if let nav = next as? UINavigationController {
                    return nav
                }
                if let vc = next as? UIViewController, let nav = vc.navigationController {
                    return nav
                }
                responder = next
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
            if let sv = view as? UIScrollView {
                if sv.maximumZoomScale > 1.01, sv.zoomScale > 1.01 {
                    return true
                }
                if sv.contentSize.height > sv.bounds.height + 1, sv.contentOffset.y > 1 {
                    return true
                }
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
                  !hasTriggeredDismiss,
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
            guard isEnabled, let view = attachedView else { return }
            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)

            switch pan.state {
            case .began:
                break
            case .ended:
                guard !hasTriggeredDismiss else { return }
                let isVerticalDown = translation.y > 0 && translation.y >= abs(translation.x) * 1.5
                if isVerticalDown && (translation.y > 70 || velocity.y > 600) {
                    hasTriggeredDismiss = true
                    DispatchQueue.main.async { [weak self] in
                        self?.onDismiss()
                    }
                }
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
    let onSkipPage: () -> Void
    let onCloseReader: () -> Void
    let onLoupeChanged: (UIImage, (CGPoint, CGPoint)?) -> Void

    @State private var pageSegments: [UIImage]?
    @State private var loadedKey: String = ""
    @State private var didFailDecode = false
    @State private var retryNonce = 0

    private var cacheKey: String {
        "\(vPage.id)-\(autoCrop)-\(retryNonce)"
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
        onSkipPage: @escaping () -> Void,
        onCloseReader: @escaping () -> Void,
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
        self.onSkipPage = onSkipPage
        self.onCloseReader = onCloseReader
        self.onLoupeChanged = onLoupeChanged
        let key = "\(vPage.id)-\(autoCrop)-0"
        let cached = engine?.cachedSegments(for: vPage, autoCrop: autoCrop)
        _pageSegments = State(initialValue: cached)
        _loadedKey = State(initialValue: cached == nil ? "" : key)
    }

    var body: some View {
        let displaySegments = (loadedKey == cacheKey ? pageSegments : nil)
            ?? engine?.cachedSegments(for: vPage, autoCrop: autoCrop)

        Group {
            if let displaySegments, let firstImage = displaySegments.first {
                ZoomableComicPageView(
                    image: firstImage,
                    segments: displaySegments,
                    fitMode: fitMode,
                    tapZonesEnabled: tapZonesEnabled,
                    onTapLeftEdge: onTapLeftEdge,
                    onTapRightEdge: onTapRightEdge,
                    onTapCenter: onTapCenter,
                    onLoupeChanged: { info in
                        onLoupeChanged(firstImage, info)
                    },
                    onRequestDetailCrop: engine.map { eng in
                        { rect in
                            await eng.loadDetailCrop(for: vPage, normalizedRect: rect, autoCrop: autoCrop)
                        }
                    }
                )
                .frame(width: size.width, height: size.height)
            } else if didFailDecode {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.orange)
                    Text("第 \(vPage.physicalPageIndex + 1) 页解码失败")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("图片数据可能已损坏或校验失败")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                    HStack(spacing: 10) {
                        Button("重试") {
                            didFailDecode = false
                            retryNonce &+= 1
                        }
                        .buttonStyle(.borderedProminent)
                        Button("跳过本页", action: onSkipPage)
                            .buttonStyle(.bordered)
                            .tint(.white)
                        Button("返回", action: onCloseReader)
                            .buttonStyle(.plain)
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(.top, 4)
                }
                .padding(20)
                .background(Color.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
            didFailDecode = false
            if let cached = engine?.cachedSegments(for: vPage, autoCrop: autoCrop), !cached.isEmpty {
                pageSegments = cached
                loadedKey = cacheKey
                return
            }
            guard let engine else { return }
            let targetWidthPx = max(1200, size.width * 3.0)
            let loaded = await engine.loadPageSegments(
                for: vPage,
                autoCrop: autoCrop,
                targetWidthPixels: targetWidthPx
            )
            guard !Task.isCancelled else { return }
            if let loaded, !loaded.isEmpty {
                pageSegments = loaded
                loadedKey = cacheKey
            } else {
                didFailDecode = true
            }
        }
    }
}
