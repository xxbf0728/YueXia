import SwiftUI
import UIKit

struct ComicCollectionScrollTarget: Equatable {
    let token = UUID()
    let visualIndex: Int
    let animated: Bool
    var center: Double? = nil
}

struct ComicCollectionCanvasView: UIViewRepresentable {
    let engine: ComicImageEngine?
    let displayGroups: [[VirtualComicPage]]
    let transition: ComicPageTransition
    let scrollDirection: ComicScrollDirection
    let fitMode: ComicFitMode
    let autoCrop: Bool
    let tapZonesEnabled: Bool
    let isRTL: Bool
    let webtoonZeroGap: Bool
    let navigationTarget: ComicCollectionScrollTarget
    let onVisualPageChanged: (Int) -> Void
    let onVerticalPosition: (Int, Double) -> Void
    let onTapLeftEdge: () -> Void
    let onTapRightEdge: () -> Void
    let onTapCenter: () -> Void
    let onSkipPage: () -> Void
    let onCloseReader: () -> Void
    let onLoupeChanged: (UIImage, (CGPoint, CGPoint)?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ComicCollectionContainerView {
        let container = ComicCollectionContainerView()
        container.coordinator = context.coordinator
        context.coordinator.containerView = container

        let cv = container.collectionView
        cv.dataSource = context.coordinator
        cv.delegate = context.coordinator
        cv.prefetchDataSource = context.coordinator
        cv.register(ComicCollectionPageCell.self, forCellWithReuseIdentifier: ComicCollectionPageCell.reuseID)

        context.coordinator.updateIfNeeded(in: container, with: self)
        return container
    }

    func updateUIView(_ uiView: ComicCollectionContainerView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.containerView = uiView
        uiView.coordinator = context.coordinator
        context.coordinator.updateIfNeeded(in: uiView, with: self)
    }

    static func dismantleUIView(_ uiView: ComicCollectionContainerView, coordinator: Coordinator) {
        coordinator.cancelAllPrefetchTasks()
        uiView.collectionView.dataSource = nil
        uiView.collectionView.delegate = nil
        uiView.collectionView.prefetchDataSource = nil
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UICollectionViewDataSourcePrefetching {
        var parent: ComicCollectionCanvasView
        weak var containerView: ComicCollectionContainerView?

        private var lastGroupIDs: [[String]] = []
        private var lastTransition: ComicPageTransition?
        private var lastScrollDirection: ComicScrollDirection?
        private var lastFitMode: ComicFitMode?
        private var lastAutoCrop: Bool?
        private var lastTapZonesEnabled: Bool?
        private var lastIsRTL: Bool?
        private var lastWebtoonZeroGap: Bool?
        private var lastHandledNavToken: UUID?

        var lastCenter: Double?
        private var lastSample = Date.distantPast
        var pendingScrollTarget: (visualIndex: Int, animated: Bool, center: Double?)?
        var lastCommittedVisualIndex: Int = -1
        private var isApplyingProgrammaticScroll = false
        private var cachedAspectRatios: [String: CGFloat] = [:]
        private var pendingAspectLayoutInvalidation = false

        init(parent: ComicCollectionCanvasView) {
            self.parent = parent
        }

        func cancelAllPrefetchTasks() {
            // Unified prefetching is managed by ComicImageEngine.
        }

        func updateIfNeeded(in container: ComicCollectionContainerView, with newParent: ComicCollectionCanvasView) {
            let newGroupIDs = newParent.displayGroups.map { $0.map(\.id) }
            let dataChanged = (newGroupIDs != lastGroupIDs)
            let layoutModeChanged = (lastTransition != newParent.transition) || (lastScrollDirection != newParent.scrollDirection)
            let zeroGapChanged = (lastWebtoonZeroGap != newParent.webtoonZeroGap)
            let cropChanged = (lastAutoCrop != newParent.autoCrop)
            let cellConfigChanged = (lastFitMode != newParent.fitMode)
                || cropChanged
                || (lastTapZonesEnabled != newParent.tapZonesEnabled)
                || (lastIsRTL != newParent.isRTL)
            let navChanged = (lastHandledNavToken != newParent.navigationTarget.token)

            lastGroupIDs = newGroupIDs
            lastTransition = newParent.transition
            lastScrollDirection = newParent.scrollDirection
            lastFitMode = newParent.fitMode
            lastAutoCrop = newParent.autoCrop
            lastTapZonesEnabled = newParent.tapZonesEnabled
            lastIsRTL = newParent.isRTL
            lastWebtoonZeroGap = newParent.webtoonZeroGap

            if dataChanged || cropChanged {
                cancelAllPrefetchTasks()
                if cropChanged {
                    cachedAspectRatios.removeAll()
                }
            }

            if layoutModeChanged {
                container.applyLayoutMode(
                    transition: newParent.transition,
                    scrollDirection: newParent.scrollDirection,
                    webtoonZeroGap: newParent.webtoonZeroGap
                )
            } else if zeroGapChanged {
                applyZeroGapLayoutUpdate(in: container, webtoonZeroGap: newParent.webtoonZeroGap)
            }

            if dataChanged || layoutModeChanged || cellConfigChanged {
                container.collectionView.reloadData()
            }

            if navChanged || dataChanged || layoutModeChanged {
                lastHandledNavToken = newParent.navigationTarget.token
                let useCommittedFallback = !navChanged
                    && (layoutModeChanged || dataChanged)
                    && lastCommittedVisualIndex >= 0
                    && !newParent.displayGroups.isEmpty
                let targetIndex = useCommittedFallback
                    ? min(lastCommittedVisualIndex, newParent.displayGroups.count - 1)
                    : newParent.navigationTarget.visualIndex
                let targetCenter: Double? = useCommittedFallback
                    ? lastCenter
                    : newParent.navigationTarget.center
                pendingScrollTarget = (
                    targetIndex,
                    navChanged ? newParent.navigationTarget.animated : false,
                    targetCenter
                )
                applyPendingScrollIfReady(in: container)
            }
        }

        private func applyZeroGapLayoutUpdate(in container: ComicCollectionContainerView, webtoonZeroGap: Bool) {
            guard parent.transition == .continuous else {
                container.applyWebtoonZeroGap(webtoonZeroGap)
                return
            }

            let cv = container.collectionView
            guard cv.bounds.width > 10, cv.bounds.height > 10, !parent.displayGroups.isEmpty else {
                container.applyWebtoonZeroGap(webtoonZeroGap)
                return
            }

            let anchorIndex = resolveCenterVisualIndex(in: cv)
            let oldFrame = anchorIndex.flatMap { cv.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame }
            let oldOffset = cv.contentOffset

            UIView.performWithoutAnimation {
                container.applyWebtoonZeroGap(webtoonZeroGap)
                cv.layoutIfNeeded()

                if let anchorIndex,
                   let oldFrame,
                   let newFrame = cv.layoutAttributesForItem(at: IndexPath(item: anchorIndex, section: 0))?.frame {
                    isApplyingProgrammaticScroll = true
                    if parent.scrollDirection == .vertical {
                        let relativeY = oldFrame.minY - oldOffset.y
                        let maxY = max(0, cv.contentSize.height - cv.bounds.height)
                        cv.contentOffset.y = max(0, min(maxY, newFrame.minY - relativeY))
                    } else {
                        let relativeX = oldFrame.minX - oldOffset.x
                        let maxX = max(0, cv.contentSize.width - cv.bounds.width)
                        cv.contentOffset.x = max(0, min(maxX, newFrame.minX - relativeX))
                    }
                    isApplyingProgrammaticScroll = false
                }
            }
        }

        func applyPendingScrollIfReady(in container: ComicCollectionContainerView) {
            guard let target = pendingScrollTarget,
                  container.bounds.width > 10,
                  container.bounds.height > 10,
                  parent.displayGroups.indices.contains(target.visualIndex) else {
                return
            }

            let cv = container.collectionView
            if cv.numberOfItems(inSection: 0) != parent.displayGroups.count {
                cv.reloadData()
            }
            cv.layoutIfNeeded()
            guard cv.numberOfItems(inSection: 0) > target.visualIndex else { return }

            pendingScrollTarget = nil
            lastCommittedVisualIndex = target.visualIndex

            let indexPath = IndexPath(item: target.visualIndex, section: 0)
            let scrollPosition: UICollectionView.ScrollPosition
            if parent.scrollDirection == .horizontal {
                scrollPosition = .centeredHorizontally
            } else if parent.transition == .continuous {
                scrollPosition = .top
            } else {
                scrollPosition = .centeredVertically
            }

            isApplyingProgrammaticScroll = true
            lastCenter = tracksCenter ? target.center : nil
            if let center = target.center, tracksCenter, let frame = cv.layoutAttributesForItem(at: indexPath)?.frame {
                restore(center, frame: frame, in: cv)
            } else {
                cv.scrollToItem(at: indexPath, at: scrollPosition, animated: target.animated)
            }
            isApplyingProgrammaticScroll = false
        }

        // MARK: - UICollectionViewDataSource

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.displayGroups.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: ComicCollectionPageCell.reuseID,
                for: indexPath
            ) as? ComicCollectionPageCell else {
                return UICollectionViewCell()
            }

            let group = parent.displayGroups[indexPath.item]
            let orderedPages: [VirtualComicPage]
            if group.count == 2 {
                orderedPages = parent.isRTL ? [group[1], group[0]] : [group[0], group[1]]
            } else {
                orderedPages = group
            }

            let insets: UIEdgeInsets
            if parent.transition == .paged {
                insets = (parent.scrollDirection == .horizontal)
                    ? UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
                    : UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
            } else {
                insets = .zero
            }

            cell.configure(
                visualIndex: indexPath.item,
                orderedPages: orderedPages,
                engine: parent.engine,
                fitMode: parent.fitMode,
                autoCrop: parent.autoCrop,
                tapZonesEnabled: parent.tapZonesEnabled,
                contentInsets: insets,
                onTapLeftEdge: parent.onTapLeftEdge,
                onTapRightEdge: parent.onTapRightEdge,
                onTapCenter: parent.onTapCenter,
                onSkipPage: parent.onSkipPage,
                onCloseReader: parent.onCloseReader,
                onLoupeChanged: parent.onLoupeChanged,
                onAspectRatioResolved: { [weak self] visualIdx, pageId, ratio in
                    self?.handleResolvedAspectRatio(visualIndex: visualIdx, pageId: pageId, aspectRatio: ratio)
                }
            )
            return cell
        }

        // MARK: - UICollectionViewDelegateFlowLayout

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            sizeForItemAt indexPath: IndexPath
        ) -> CGSize {
            let boundsSize = containerView?.bounds.size ?? collectionView.bounds.size
            guard boundsSize.width > 10, boundsSize.height > 10 else {
                return CGSize(width: 300, height: 400)
            }

            if parent.transition == .paged {
                if parent.scrollDirection == .horizontal {
                    return CGSize(width: boundsSize.width + 16, height: boundsSize.height)
                } else {
                    return CGSize(width: boundsSize.width, height: boundsSize.height + 16)
                }
            }

            if parent.scrollDirection == .vertical && parent.fitMode == .fitWidth {
                let group = parent.displayGroups[indexPath.item]
                if !group.isEmpty {
                    let itemWidth = (group.count == 2) ? (boundsSize.width * 0.5) : boundsSize.width
                    let maxRatio = group.map { resolvedAspectRatio(for: $0) }.max() ?? 1.42
                    return CGSize(width: boundsSize.width, height: max(200, itemWidth * maxRatio))
                }
            }

            return boundsSize
        }

        private func resolvedAspectRatio(for page: VirtualComicPage) -> CGFloat {
            if let cachedRatio = cachedAspectRatios[page.id] {
                return cachedRatio
            }
            if !parent.autoCrop, let indexedRatio = parent.engine?.cachedAspectRatio(for: page) {
                cachedAspectRatios[page.id] = indexedRatio
                return indexedRatio
            }
            if let segments = parent.engine?.cachedSegments(for: page, autoCrop: parent.autoCrop),
               !segments.isEmpty {
                let totalW = segments.map(\.size.width).max() ?? 0
                let totalH = segments.reduce(CGFloat(0)) { $0 + $1.size.height }
                if totalW > 0, totalH > 0 {
                    let computed = totalH / totalW
                    cachedAspectRatios[page.id] = computed
                    return computed
                }
            }
            return 1.42
        }

        private func handleResolvedAspectRatio(visualIndex: Int, pageId: String, aspectRatio: CGFloat) {
            let oldRatio = cachedAspectRatios[pageId] ?? 1.42
            cachedAspectRatios[pageId] = aspectRatio
            guard abs(aspectRatio - oldRatio) > 0.01,
                  parent.scrollDirection == .vertical,
                  parent.transition == .continuous,
                  parent.fitMode == .fitWidth,
                  containerView?.collectionView != nil,
                  parent.displayGroups.indices.contains(visualIndex) else {
                return
            }

            guard !pendingAspectLayoutInvalidation else { return }
            pendingAspectLayoutInvalidation = true

            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingAspectLayoutInvalidation = false
                    guard self.parent.scrollDirection == .vertical,
                          self.parent.transition == .continuous,
                          self.parent.fitMode == .fitWidth,
                          let cv = self.containerView?.collectionView,
                          self.parent.displayGroups.indices.contains(self.lastCommittedVisualIndex) else {
                        return
                    }

                    let path = IndexPath(item: self.lastCommittedVisualIndex, section: 0)
                    let oldTop = cv.layoutAttributesForItem(at: path)?.frame.minY
                    let wasApplying = self.isApplyingProgrammaticScroll
                    self.isApplyingProgrammaticScroll = true
                    defer { self.isApplyingProgrammaticScroll = wasApplying }
                    cv.collectionViewLayout.invalidateLayout()
                    cv.layoutIfNeeded()
                    guard let frame = cv.layoutAttributesForItem(at: path)?.frame else { return }
                    if let center = self.lastCenter {
                        self.restore(center, frame: frame, in: cv)
                    } else if let oldTop {
                        cv.contentOffset.y = max(0, cv.contentOffset.y + frame.minY - oldTop)
                    }
                }
            }
        }

        private var tracksCenter: Bool {
            parent.scrollDirection == .vertical && parent.transition == .continuous && parent.fitMode == .fitWidth
        }

        private func restore(_ center: Double, frame: CGRect, in cv: UICollectionView) {
            cv.contentOffset.y = ComicAnchor.scrollOffset(center: center, frame: frame,
                                                         viewport: cv.bounds.height, content: cv.contentSize.height)
        }

        private func recordPosition(in cv: UICollectionView, settled: Bool) {
            guard tracksCenter, pendingScrollTarget == nil, parent.displayGroups.indices.contains(lastCommittedVisualIndex),
                  let frame = cv.layoutAttributesForItem(at: IndexPath(item: lastCommittedVisualIndex, section: 0))?.frame,
                  frame.height > 0 else { return }
            let center = Double(min(1, max(0, (cv.bounds.midY - frame.minY) / frame.height)))
            lastCenter = center
            guard settled || Date().timeIntervalSince(lastSample) >= 0.2 else { return }
            lastSample = Date()
            parent.onVerticalPosition(lastCommittedVisualIndex, center)
        }

        // MARK: - UICollectionViewDataSourcePrefetching

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            guard let engine = parent.engine, !parent.displayGroups.isEmpty else { return }
            let crop = parent.autoCrop
            let scale = max(collectionView.traitCollection.displayScale, 2.0)
            let targetWidthPx = max(1200, max(collectionView.bounds.width, 390) * scale)

            var pagesToPrefetch: [VirtualComicPage] = []
            for ip in indexPaths where parent.displayGroups.indices.contains(ip.item) {
                pagesToPrefetch.append(contentsOf: parent.displayGroups[ip.item])
            }
            engine.requestPrefetch(for: pagesToPrefetch, autoCrop: crop, targetWidthPixels: targetWidthPx)
        }

        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            guard let engine = parent.engine, !parent.displayGroups.isEmpty else { return }
            let crop = parent.autoCrop
            var pagesToCancel: [VirtualComicPage] = []
            for ip in indexPaths where parent.displayGroups.indices.contains(ip.item) {
                pagesToCancel.append(contentsOf: parent.displayGroups[ip.item])
            }
            engine.cancelPrefetch(for: pagesToCancel, autoCrop: crop)
        }

        // MARK: - UIScrollViewDelegate (Zero per-frame SwiftUI updates in paged mode)

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isApplyingProgrammaticScroll, pendingScrollTarget == nil,
                  scrollView.isDragging || scrollView.isDecelerating,
                  parent.transition == .continuous,
                  let cv = scrollView as? UICollectionView else {
                return
            }
            if let centerIdx = resolveCenterVisualIndex(in: cv), centerIdx != lastCommittedVisualIndex {
                lastCommittedVisualIndex = centerIdx
                parent.onVisualPageChanged(centerIdx)
            }
            recordPosition(in: cv, settled: false)
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            commitSettledPage(in: scrollView)
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            commitSettledPage(in: scrollView)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                commitSettledPage(in: scrollView)
            }
        }

        private func commitSettledPage(in scrollView: UIScrollView) {
            guard !isApplyingProgrammaticScroll,
                  let cv = scrollView as? UICollectionView,
                  !parent.displayGroups.isEmpty else {
                return
            }

            let settledIdx: Int?
            if parent.transition == .paged {
                let stride = (parent.scrollDirection == .horizontal) ? cv.bounds.width : cv.bounds.height
                let offset = (parent.scrollDirection == .horizontal) ? cv.contentOffset.x : cv.contentOffset.y
                if stride > 1 {
                    let raw = Int(round(offset / stride))
                    settledIdx = max(0, min(raw, parent.displayGroups.count - 1))
                } else {
                    settledIdx = nil
                }
            } else {
                settledIdx = resolveCenterVisualIndex(in: cv)
            }

            if let settledIdx, settledIdx != lastCommittedVisualIndex {
                lastCommittedVisualIndex = settledIdx
                parent.onVisualPageChanged(settledIdx)
            }
            recordPosition(in: cv, settled: true)
        }

        private func resolveCenterVisualIndex(in collectionView: UICollectionView) -> Int? {
            let center = CGPoint(x: collectionView.bounds.midX, y: collectionView.bounds.midY)
            if let direct = collectionView.indexPathForItem(at: center) {
                return direct.item
            }
            let visible = collectionView.indexPathsForVisibleItems
            guard !visible.isEmpty else { return nil }
            var bestItem: Int?
            var bestDistance = CGFloat.greatestFiniteMagnitude
            for ip in visible {
                guard let attrs = collectionView.layoutAttributesForItem(at: ip) else { continue }
                let dx = attrs.center.x - center.x
                let dy = attrs.center.y - center.y
                let dist = dx * dx + dy * dy
                if dist < bestDistance {
                    bestDistance = dist
                    bestItem = ip.item
                }
            }
            return bestItem
        }
    }
}

final class ComicCollectionContainerView: UIView {
    weak var coordinator: ComicCollectionCanvasView.Coordinator?

    let flowLayout = UICollectionViewFlowLayout()
    let collectionView: UICollectionView

    private var currentTransition: ComicPageTransition = .paged
    private var currentScrollDirection: ComicScrollDirection = .horizontal
    private var currentWebtoonZeroGap: Bool = true
    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        clipsToBounds = true
        backgroundColor = .clear

        flowLayout.minimumInteritemSpacing = 0
        flowLayout.sectionInset = .zero

        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.isPrefetchingEnabled = true
        collectionView.decelerationRate = .fast
        addSubview(collectionView)

        applyLayoutMode(transition: .paged, scrollDirection: .horizontal, webtoonZeroGap: true)
    }

    func applyLayoutMode(transition: ComicPageTransition, scrollDirection: ComicScrollDirection, webtoonZeroGap: Bool) {
        currentTransition = transition
        currentScrollDirection = scrollDirection
        currentWebtoonZeroGap = webtoonZeroGap

        flowLayout.scrollDirection = (scrollDirection == .horizontal) ? .horizontal : .vertical
        flowLayout.minimumLineSpacing = (transition == .paged) ? 0 : (webtoonZeroGap ? 0 : 8)
        flowLayout.minimumInteritemSpacing = 0

        collectionView.isPagingEnabled = (transition == .paged)
        collectionView.alwaysBounceHorizontal = (transition == .continuous && scrollDirection == .horizontal)
        collectionView.alwaysBounceVertical = (transition == .continuous && scrollDirection == .vertical)
        collectionView.decelerationRate = (transition == .paged) ? .fast : .normal

        updateCollectionFrame()
        flowLayout.invalidateLayout()
    }

    func applyWebtoonZeroGap(_ zeroGap: Bool) {
        currentWebtoonZeroGap = zeroGap
        let targetSpacing: CGFloat = (currentTransition == .paged) ? 0 : (zeroGap ? 0 : 8)
        if flowLayout.minimumLineSpacing != targetSpacing {
            flowLayout.minimumLineSpacing = targetSpacing
            flowLayout.invalidateLayout()
        }
    }

    private func updateCollectionFrame() {
        guard bounds.width > 10, bounds.height > 10 else { return }
        let targetFrame: CGRect
        if currentTransition == .paged {
            if currentScrollDirection == .horizontal {
                targetFrame = CGRect(x: -8, y: 0, width: bounds.width + 16, height: bounds.height)
            } else {
                targetFrame = CGRect(x: 0, y: -8, width: bounds.width, height: bounds.height + 16)
            }
        } else {
            targetFrame = bounds
        }

        if collectionView.frame != targetFrame {
            collectionView.frame = targetFrame
            flowLayout.invalidateLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 10, bounds.height > 10 else { return }

        let sizeChanged = abs(bounds.size.width - lastBoundsSize.width) > 1
            || abs(bounds.size.height - lastBoundsSize.height) > 1
        updateCollectionFrame()

        if sizeChanged {
            lastBoundsSize = bounds.size
            if let coordinator {
                if coordinator.pendingScrollTarget == nil {
                    let keepIndex = coordinator.lastCommittedVisualIndex >= 0
                        ? coordinator.lastCommittedVisualIndex
                        : coordinator.parent.navigationTarget.visualIndex
                    coordinator.pendingScrollTarget = (keepIndex, false, coordinator.lastCenter)
                }
                coordinator.applyPendingScrollIfReady(in: self)
            }
        } else {
            coordinator?.applyPendingScrollIfReady(in: self)
        }
    }
}

private final class ComicCollectionPageCell: UICollectionViewCell {
    static let reuseID = "ComicCollectionPageCell"

    private let contentContainerView = UIView()
    private let zoomView = ComicZoomContainerView()
    private let primarySpinner = UIActivityIndicatorView(style: .medium)
    private let secondarySpinner = UIActivityIndicatorView(style: .medium)
    private let errorOverlayView = UIView()
    private let errorTitleLabel = UILabel()
    private let errorDetailLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let skipButton = UIButton(type: .system)
    private let backButton = UIButton(type: .system)

    private var representedVisualIndex: Int = -1
    private var representedPageIds: [String] = []
    private var representedPages: [VirtualComicPage] = []
    private weak var currentEngine: ComicImageEngine?
    private var currentContentInsets: UIEdgeInsets = .zero
    private var isDoubleSpread: Bool = false
    private var currentFitMode: ComicFitMode = .fitScreen
    private var currentAutoCrop: Bool = false
    private var currentTapZonesEnabled: Bool = true
    private var loadedSegments: [[UIImage]] = []
    private var failedSlots: [Bool] = []
    private var onSkipPageAction: (() -> Void)?
    private var onCloseReaderAction: (() -> Void)?
    private var onAspectRatioResolvedAction: ((Int, String, CGFloat) -> Void)?
    private var configureGeneration: Int = 0
    nonisolated(unsafe) private var loadTasks: [Task<Void, Never>] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        loadTasks.forEach { $0.cancel() }
        loadTasks.removeAll()
    }

    private func setup() {
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        contentContainerView.backgroundColor = .clear
        contentContainerView.clipsToBounds = true
        contentView.addSubview(contentContainerView)

        contentContainerView.addSubview(zoomView)

        primarySpinner.color = .white
        primarySpinner.hidesWhenStopped = true
        primarySpinner.isUserInteractionEnabled = false
        contentContainerView.addSubview(primarySpinner)

        secondarySpinner.color = .white
        secondarySpinner.hidesWhenStopped = true
        secondarySpinner.isUserInteractionEnabled = false
        contentContainerView.addSubview(secondarySpinner)

        setupErrorOverlay()
    }

    private func setupErrorOverlay() {
        errorOverlayView.backgroundColor = UIColor.black.withAlphaComponent(0.76)
        errorOverlayView.layer.cornerRadius = 18
        errorOverlayView.layer.cornerCurve = .continuous
        errorOverlayView.isHidden = true

        let icon = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill"))
        icon.tintColor = .systemOrange
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false

        errorTitleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        errorTitleLabel.textColor = .white
        errorTitleLabel.textAlignment = .center
        errorTitleLabel.numberOfLines = 2

        errorDetailLabel.font = .systemFont(ofSize: 13)
        errorDetailLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        errorDetailLabel.textAlignment = .center
        errorDetailLabel.numberOfLines = 2
        errorDetailLabel.text = "图片数据可能已损坏或校验失败"

        var retryConfig = UIButton.Configuration.filled()
        retryConfig.title = "重试"
        retryConfig.cornerStyle = .capsule
        retryButton.configuration = retryConfig
        retryButton.addTarget(self, action: #selector(handleRetryTapped), for: .touchUpInside)

        var skipConfig = UIButton.Configuration.tinted()
        skipConfig.title = "跳过本页"
        skipConfig.baseForegroundColor = .white
        skipConfig.cornerStyle = .capsule
        skipButton.configuration = skipConfig
        skipButton.addTarget(self, action: #selector(handleSkipTapped), for: .touchUpInside)

        var backConfig = UIButton.Configuration.plain()
        backConfig.title = "返回"
        backConfig.baseForegroundColor = UIColor.white.withAlphaComponent(0.88)
        backButton.configuration = backConfig
        backButton.addTarget(self, action: #selector(handleBackTapped), for: .touchUpInside)

        let buttonRow = UIStackView(arrangedSubviews: [retryButton, skipButton, backButton])
        buttonRow.axis = .horizontal
        buttonRow.spacing = 10
        buttonRow.alignment = .center

        let stack = UIStackView(arrangedSubviews: [icon, errorTitleLabel, errorDetailLabel, buttonRow])
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false

        errorOverlayView.addSubview(stack)
        contentContainerView.addSubview(errorOverlayView)

        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalToConstant: 32),
            stack.topAnchor.constraint(equalTo: errorOverlayView.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: errorOverlayView.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: errorOverlayView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: errorOverlayView.trailingAnchor, constant: -20)
        ])
    }

    @objc private func handleRetryTapped() {
        guard let engine = currentEngine, !representedPages.isEmpty else { return }
        startLoadingSlots(
            visualIndex: representedVisualIndex,
            orderedPages: representedPages,
            engine: engine,
            autoCrop: currentAutoCrop,
            onAspectRatioResolved: onAspectRatioResolvedAction
        )
    }

    @objc private func handleSkipTapped() {
        onSkipPageAction?()
    }

    @objc private func handleBackTapped() {
        onCloseReaderAction?()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTasks.forEach { $0.cancel() }
        loadTasks.removeAll()
        configureGeneration &+= 1
        representedVisualIndex = -1
        representedPageIds = []
        representedPages = []
        currentEngine = nil
        isDoubleSpread = false
        loadedSegments = []
        failedSlots = []
        onSkipPageAction = nil
        onCloseReaderAction = nil
        onAspectRatioResolvedAction = nil
        errorOverlayView.isHidden = true
        zoomView.resetForReuse()
        primarySpinner.stopAnimating()
        secondarySpinner.stopAnimating()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let insetRect = contentView.bounds.inset(by: currentContentInsets)
        contentContainerView.frame = insetRect
        zoomView.frame = contentContainerView.bounds

        let w = contentContainerView.bounds.width
        let h = contentContainerView.bounds.height
        if isDoubleSpread {
            primarySpinner.center = CGPoint(x: w * 0.25, y: h * 0.5)
            secondarySpinner.center = CGPoint(x: w * 0.75, y: h * 0.5)
        } else {
            primarySpinner.center = CGPoint(x: w * 0.5, y: h * 0.5)
            secondarySpinner.center = CGPoint(x: w * 0.5, y: h * 0.5)
        }

        let overlayW = min(max(240, w - 48), 320)
        let overlayH: CGFloat = 176
        errorOverlayView.frame = CGRect(
            x: (w - overlayW) * 0.5,
            y: (h - overlayH) * 0.5,
            width: overlayW,
            height: overlayH
        )
    }

    func configure(
        visualIndex: Int,
        orderedPages: [VirtualComicPage],
        engine: ComicImageEngine?,
        fitMode: ComicFitMode,
        autoCrop: Bool,
        tapZonesEnabled: Bool,
        contentInsets: UIEdgeInsets,
        onTapLeftEdge: @escaping () -> Void,
        onTapRightEdge: @escaping () -> Void,
        onTapCenter: @escaping () -> Void,
        onSkipPage: @escaping () -> Void,
        onCloseReader: @escaping () -> Void,
        onLoupeChanged: @escaping (UIImage, (CGPoint, CGPoint)?) -> Void,
        onAspectRatioResolved: @escaping (Int, String, CGFloat) -> Void
    ) {
        representedVisualIndex = visualIndex
        representedPageIds = orderedPages.map(\.id)
        representedPages = orderedPages
        currentEngine = engine
        currentContentInsets = contentInsets
        isDoubleSpread = orderedPages.count == 2
        currentFitMode = fitMode
        currentAutoCrop = autoCrop
        currentTapZonesEnabled = tapZonesEnabled
        onSkipPageAction = onSkipPage
        onCloseReaderAction = onCloseReader
        onAspectRatioResolvedAction = onAspectRatioResolved

        zoomView.onTapLeftEdge = onTapLeftEdge
        zoomView.onTapRightEdge = onTapRightEdge
        zoomView.onTapCenter = onTapCenter
        zoomView.onLoupeChanged = onLoupeChanged
        if !isDoubleSpread, let singlePage = orderedPages.first, let engine {
            zoomView.onRequestDetailCrop = { [weak engine] normalizedRect in
                guard let engine else { return nil }
                return await engine.loadDetailCrop(
                    for: singlePage,
                    normalizedRect: normalizedRect,
                    autoCrop: autoCrop
                )
            }
        } else {
            zoomView.onRequestDetailCrop = nil
        }

        setNeedsLayout()
        layoutIfNeeded()

        startLoadingSlots(
            visualIndex: visualIndex,
            orderedPages: orderedPages,
            engine: engine,
            autoCrop: autoCrop,
            onAspectRatioResolved: onAspectRatioResolved
        )
    }

    private func startLoadingSlots(
        visualIndex: Int,
        orderedPages: [VirtualComicPage],
        engine: ComicImageEngine?,
        autoCrop: Bool,
        onAspectRatioResolved: ((Int, String, CGFloat) -> Void)?
    ) {
        loadTasks.forEach { $0.cancel() }
        loadTasks.removeAll()
        configureGeneration &+= 1
        let generation = configureGeneration

        let slotCount = isDoubleSpread ? 2 : 1
        loadedSegments = Array(repeating: [], count: slotCount)
        failedSlots = Array(repeating: false, count: slotCount)
        errorOverlayView.isHidden = true

        let spinners = isDoubleSpread ? [primarySpinner, secondarySpinner] : [primarySpinner]
        if !isDoubleSpread {
            secondarySpinner.stopAnimating()
        }

        var pendingSlots: [(slotIndex: Int, page: VirtualComicPage, spinner: UIActivityIndicatorView)] = []

        for slotIndex in 0..<slotCount {
            let spinner = spinners[slotIndex]
            guard orderedPages.indices.contains(slotIndex) else {
                spinner.stopAnimating()
                continue
            }
            let vPage = orderedPages[slotIndex]

            if let cached = engine?.cachedSegments(for: vPage, autoCrop: autoCrop), !cached.isEmpty {
                spinner.stopAnimating()
                loadedSegments[slotIndex] = cached
                let totalW = cached.map(\.size.width).max() ?? 0
                let totalH = cached.reduce(CGFloat(0)) { $0 + $1.size.height }
                if totalW > 0, totalH > 0 {
                    onAspectRatioResolved?(visualIndex, vPage.id, totalH / totalW)
                }
            } else if engine != nil {
                spinner.startAnimating()
                pendingSlots.append((slotIndex, vPage, spinner))
            } else {
                spinner.stopAnimating()
            }
        }

        zoomView.configure(
            segmentsBySlot: loadedSegments,
            isDoubleSpread: isDoubleSpread,
            fitMode: currentFitMode,
            tapZonesEnabled: currentTapZonesEnabled
        )

        guard let engine else { return }
        let scale = max(traitCollection.displayScale, 2.0)
        let targetWidthPx = max(1200, max(contentContainerView.bounds.width, 390) * scale)

        for pending in pendingSlots {
            let slotIndex = pending.slotIndex
            let vPage = pending.page
            let spinner = pending.spinner
            let task = Task { [weak self, weak spinner] in
                let loaded = await engine.loadPageSegments(
                    for: vPage,
                    autoCrop: autoCrop,
                    targetWidthPixels: targetWidthPx
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self,
                          let spinner,
                          !Task.isCancelled,
                          self.configureGeneration == generation,
                          self.representedVisualIndex == visualIndex,
                          self.representedPageIds.indices.contains(slotIndex),
                          self.representedPageIds[slotIndex] == vPage.id,
                          self.loadedSegments.indices.contains(slotIndex) else {
                        return
                    }
                    spinner.stopAnimating()
                    if let loaded, !loaded.isEmpty {
                        self.loadedSegments[slotIndex] = loaded
                        self.failedSlots[slotIndex] = false
                        self.errorOverlayView.isHidden = true
                        self.zoomView.configure(
                            segmentsBySlot: self.loadedSegments,
                            isDoubleSpread: self.isDoubleSpread,
                            fitMode: self.currentFitMode,
                            tapZonesEnabled: self.currentTapZonesEnabled
                        )
                        let totalW = loaded.map(\.size.width).max() ?? 0
                        let totalH = loaded.reduce(CGFloat(0)) { $0 + $1.size.height }
                        if totalW > 0, totalH > 0 {
                            onAspectRatioResolved?(visualIndex, vPage.id, totalH / totalW)
                        }
                    } else {
                        self.failedSlots[slotIndex] = true
                        let allDoneAndFailed = self.failedSlots.enumerated().allSatisfy { idx, didFail in
                            !self.representedPages.indices.contains(idx) || didFail
                        }
                        if allDoneAndFailed {
                            self.errorTitleLabel.text = "第 \(vPage.physicalPageIndex + 1) 页解码失败"
                            self.errorOverlayView.isHidden = false
                            self.contentContainerView.bringSubviewToFront(self.errorOverlayView)
                        }
                    }
                }
            }
            loadTasks.append(task)
        }
    }
}
