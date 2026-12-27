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
        private var prefetchTasks: [String: Task<Void, Never>] = [:]

        init(parent: ComicCollectionCanvasView) {
            self.parent = parent
        }

        func cancelAllPrefetchTasks() {
            prefetchTasks.values.forEach { $0.cancel() }
            prefetchTasks.removeAll()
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
                pendingScrollTarget = (
                    newParent.navigationTarget.visualIndex,
                    navChanged ? newParent.navigationTarget.animated : false,
                    newParent.navigationTarget.center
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
            if let cachedImg = parent.engine?.cachedImage(for: page, autoCrop: parent.autoCrop),
               cachedImg.size.width > 0 {
                let computed = cachedImg.size.height / cachedImg.size.width
                cachedAspectRatios[page.id] = computed
                return computed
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
                  let cv = containerView?.collectionView,
                  parent.displayGroups.indices.contains(visualIndex) else {
                return
            }

            guard parent.displayGroups.indices.contains(lastCommittedVisualIndex) else { return }
            let path = IndexPath(item: lastCommittedVisualIndex, section: 0)
            let oldTop = cv.layoutAttributesForItem(at: path)?.frame.minY
            let wasApplying = isApplyingProgrammaticScroll
            isApplyingProgrammaticScroll = true
            defer { isApplyingProgrammaticScroll = wasApplying }
            cv.collectionViewLayout.invalidateLayout()
            cv.layoutIfNeeded()
            guard let frame = cv.layoutAttributesForItem(at: path)?.frame else { return }
            if let center = lastCenter {
                restore(center, frame: frame, in: cv)
            } else if let oldTop {
                cv.contentOffset.y = max(0, cv.contentOffset.y + frame.minY - oldTop)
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

            var targetIndices = Set<Int>()
            for ip in indexPaths {
                let lo = max(0, ip.item - 3)
                let hi = min(parent.displayGroups.count - 1, ip.item + 3)
                for idx in lo...hi {
                    targetIndices.insert(idx)
                }
            }

            for idx in targetIndices {
                for vPage in parent.displayGroups[idx] {
                    if engine.cachedImage(for: vPage, autoCrop: crop) != nil { continue }
                    let taskKey = "\(vPage.id)_\(crop)"
                    if prefetchTasks[taskKey] != nil { continue }
                    prefetchTasks[taskKey] = Task(priority: .utility) { [weak self] in
                        defer {
                            Task { @MainActor [weak self] in
                                self?.prefetchTasks.removeValue(forKey: taskKey)
                            }
                        }
                        guard !Task.isCancelled else { return }
                        let img = await engine.loadImage(for: vPage, autoCrop: crop)
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            if let img, img.size.width > 0 {
                                self?.cachedAspectRatios[vPage.id] = img.size.height / img.size.width
                            }
                        }
                    }
                }
            }
        }

        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            let crop = parent.autoCrop
            var protectedIndices = Set<Int>()
            for ip in collectionView.indexPathsForVisibleItems {
                let lo = max(0, ip.item - 3)
                let hi = min(parent.displayGroups.count - 1, ip.item + 3)
                if lo <= hi {
                    for idx in lo...hi {
                        protectedIndices.insert(idx)
                    }
                }
            }

            for ip in indexPaths where parent.displayGroups.indices.contains(ip.item) && !protectedIndices.contains(ip.item) {
                for vPage in parent.displayGroups[ip.item] {
                    let taskKey = "\(vPage.id)_\(crop)"
                    prefetchTasks[taskKey]?.cancel()
                    prefetchTasks.removeValue(forKey: taskKey)
                }
            }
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

    private var representedVisualIndex: Int = -1
    private var representedPageIds: [String] = []
    private var currentContentInsets: UIEdgeInsets = .zero
    private var isDoubleSpread: Bool = false
    private var currentFitMode: ComicFitMode = .fitScreen
    private var currentTapZonesEnabled: Bool = true
    private var loadedImages: [UIImage?] = []
    private var configureGeneration: Int = 0
    private var loadTasks: [Task<Void, Never>] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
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
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTasks.forEach { $0.cancel() }
        loadTasks.removeAll()
        configureGeneration &+= 1
        representedVisualIndex = -1
        representedPageIds = []
        isDoubleSpread = false
        loadedImages = []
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
        onLoupeChanged: @escaping (UIImage, (CGPoint, CGPoint)?) -> Void,
        onAspectRatioResolved: @escaping (Int, String, CGFloat) -> Void
    ) {
        loadTasks.forEach { $0.cancel() }
        loadTasks.removeAll()
        configureGeneration &+= 1
        let generation = configureGeneration

        representedVisualIndex = visualIndex
        representedPageIds = orderedPages.map(\.id)
        currentContentInsets = contentInsets
        isDoubleSpread = orderedPages.count == 2
        currentFitMode = fitMode
        currentTapZonesEnabled = tapZonesEnabled

        let slotCount = isDoubleSpread ? 2 : 1
        loadedImages = Array(repeating: nil, count: slotCount)

        zoomView.onTapLeftEdge = onTapLeftEdge
        zoomView.onTapRightEdge = onTapRightEdge
        zoomView.onTapCenter = onTapCenter
        zoomView.onLoupeChanged = onLoupeChanged

        setNeedsLayout()
        layoutIfNeeded()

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

            if let cached = engine?.cachedImage(for: vPage, autoCrop: autoCrop) {
                spinner.stopAnimating()
                loadedImages[slotIndex] = cached
                if cached.size.width > 0 {
                    onAspectRatioResolved(visualIndex, vPage.id, cached.size.height / cached.size.width)
                }
            } else if engine != nil {
                spinner.startAnimating()
                pendingSlots.append((slotIndex, vPage, spinner))
            } else {
                spinner.stopAnimating()
            }
        }

        zoomView.configure(
            images: loadedImages,
            isDoubleSpread: isDoubleSpread,
            fitMode: fitMode,
            tapZonesEnabled: tapZonesEnabled
        )

        guard let engine else { return }

        for pending in pendingSlots {
            let slotIndex = pending.slotIndex
            let vPage = pending.page
            let spinner = pending.spinner
            let task = Task { [weak self, weak spinner] in
                let loaded = await engine.loadImage(for: vPage, autoCrop: autoCrop)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self,
                          let spinner,
                          !Task.isCancelled,
                          self.configureGeneration == generation,
                          self.representedVisualIndex == visualIndex,
                          self.representedPageIds.indices.contains(slotIndex),
                          self.representedPageIds[slotIndex] == vPage.id,
                          self.loadedImages.indices.contains(slotIndex) else {
                        return
                    }
                    spinner.stopAnimating()
                    if let loaded {
                        self.loadedImages[slotIndex] = loaded
                        self.zoomView.configure(
                            images: self.loadedImages,
                            isDoubleSpread: self.isDoubleSpread,
                            fitMode: self.currentFitMode,
                            tapZonesEnabled: self.currentTapZonesEnabled
                        )
                        if loaded.size.width > 0 {
                            onAspectRatioResolved(visualIndex, vPage.id, loaded.size.height / loaded.size.width)
                        }
                    }
                }
            }
            loadTasks.append(task)
        }
    }
}
