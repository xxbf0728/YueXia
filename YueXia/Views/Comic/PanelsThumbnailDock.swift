import SwiftUI
import UIKit

private enum CurrentThumbPinEdge: Equatable {
    case none
    case leading
    case trailing
}

private struct CurrentThumbFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}

struct PanelsThumbnailDock: View {
    let engine: ComicImageEngine?
    let virtualPages: [VirtualComicPage]
    let currentVirtualIndex: Int
    @Binding var isExpanded: Bool
    var dockPosition: ComicDockPosition = .bottom
    var hapticsEnabled: Bool = true
    let containerSize: CGSize
    let onSelectVirtualPage: (Int) -> Void

    @State private var dragDelta: CGFloat = 0
    @State private var isGridLayout: Bool = false
    @State private var currentThumbFrame: CGRect = .zero
    @State private var visibleThumbIndices: Set<Int> = []
    @State private var lastExitedSide: CurrentThumbPinEdge = .none

    private let expandSpring = Animation.spring(response: 0.34, dampingFraction: 0.84)
    private let gridReflowSpring = Animation.spring(response: 0.32, dampingFraction: 0.86)

    // MARK: - Dimensions

    private let bottomCollapsedHeight: CGFloat = 200
    private let bottomHandleHeight: CGFloat = 32

    private let sideCollapsedWidth: CGFloat = 150
    private let sideHandleHitWidth: CGFloat = 32

    private var safeContainerWidth: CGFloat {
        max(180, containerSize.width)
    }

    private var safeContainerHeight: CGFloat {
        max(220, containerSize.height)
    }

    private var bottomExpandedHeight: CGFloat {
        min(safeContainerHeight, max(safeContainerHeight - 10, 480))
    }

    private var sideExpandedWidth: CGFloat {
        max(sideCollapsedWidth, safeContainerWidth - 20)
    }

    private func liveLength(
        collapsed: CGFloat,
        expanded: CGFloat,
        isInvertedAxis: Bool,
        delta: CGFloat? = nil
    ) -> CGFloat {
        let base = isExpanded ? expanded : collapsed
        let activeDelta = delta ?? dragDelta
        let signed = isInvertedAxis ? -activeDelta : activeDelta
        let raw = base + signed
        // 区间内 1:1 线性跟手，超出边界轻微阻尼回弹
        if raw < collapsed {
            return max(44, collapsed - (collapsed - raw) * 0.18)
        } else if raw > expanded {
            return expanded + (raw - expanded) * 0.18
        }
        return raw
    }

    private func dockDragGesture(collapsed: CGFloat, expanded: CGFloat, isVertical: Bool, isInvertedAxis: Bool) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                let delta = isVertical ? value.translation.height : value.translation.width
                dragDelta = delta
                let currentLiveLength = liveLength(
                    collapsed: collapsed,
                    expanded: expanded,
                    isInvertedAxis: isInvertedAxis,
                    delta: delta
                )
                let currentOpenDelta = currentLiveLength - collapsed
                if !isGridLayout && currentOpenDelta > 10 {
                    // 刚拉动超过 10pt 立刻平滑飞排为 3 列网格，后续一路拉起纯揭幕、无跳变
                    withAnimation(gridReflowSpring) {
                        isGridLayout = true
                    }
                } else if isGridLayout && currentOpenDelta <= 8 {
                    // 收拢过程全程保持 3 列网格，直到真正收到最小高度附近（<= 8pt）才切回单行大当前页布局
                    withAnimation(gridReflowSpring) {
                        isGridLayout = false
                    }
                }
            }
            .onEnded { value in
                let predicted = isVertical ? value.predictedEndTranslation.height : value.predictedEndTranslation.width
                let base = isExpanded ? expanded : collapsed
                let finalPos = base + (isInvertedAxis ? -predicted : predicted)
                let mid = (collapsed + expanded) * 0.5
                let targetExpanded = finalPos >= mid
                if targetExpanded != isExpanded {
                    triggerLightHaptic()
                }
                withAnimation(expandSpring) {
                    isExpanded = targetExpanded
                    isGridLayout = targetExpanded
                    dragDelta = 0
                }
            }
    }

    private var currentPhysicalPage: Int {
        guard currentVirtualIndex >= 0 && currentVirtualIndex < virtualPages.count else { return 0 }
        return virtualPages[currentVirtualIndex].physicalPageIndex
    }

    private var dockShape: UnevenRoundedRectangle {
        switch dockPosition {
        case .bottom:
            return UnevenRoundedRectangle(
                topLeadingRadius: 24,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 24,
                style: .continuous
            )
        case .left:
            return UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 24,
                topTrailingRadius: 24,
                style: .continuous
            )
        case .right:
            return UnevenRoundedRectangle(
                topLeadingRadius: 24,
                bottomLeadingRadius: 24,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
        }
    }

    var body: some View {
        Group {
            switch dockPosition {
            case .bottom:
                bottomDockView
            case .left:
                sideDockView(isRight: false)
            case .right:
                sideDockView(isRight: true)
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            isGridLayout = isExpanded
        }
        .onChange(of: dockPosition) { _, _ in
            resetTrackingState()
        }
        .onChange(of: isExpanded) { _, newValue in
            if dragDelta == 0 && isGridLayout != newValue {
                withAnimation(gridReflowSpring) {
                    isGridLayout = newValue
                }
            }
            currentThumbFrame = .zero
            if dockPosition == .bottom {
                visibleThumbIndices.removeAll()
            }
            lastExitedSide = .none
        }
        .onChange(of: isGridLayout) { _, _ in
            currentThumbFrame = .zero
            if dockPosition == .bottom {
                visibleThumbIndices.removeAll()
            }
            lastExitedSide = .none
        }
    }

    private func resetTrackingState() {
        dragDelta = 0
        isGridLayout = isExpanded
        currentThumbFrame = .zero
        visibleThumbIndices.removeAll()
        lastExitedSide = .none
    }

    // MARK: - Bottom Mode (Single UICollectionView)

    private var bottomDockView: some View {
        let currentHeight = liveLength(
            collapsed: bottomCollapsedHeight,
            expanded: bottomExpandedHeight,
            isInvertedAxis: true
        )

        return VStack(spacing: 0) {
            bottomHandleBar

            if let engine, engine.physicalPageCount > 0 {
                PanelsBottomCollectionView(
                    totalPages: engine.physicalPageCount,
                    currentIndex: currentPhysicalPage,
                    isGridLayout: isGridLayout,
                    containerWidth: safeContainerWidth,
                    expandedHeight: bottomExpandedHeight,
                    hapticsEnabled: hapticsEnabled,
                    onSelectPage: { physIdx in
                        triggerLightHaptic()
                        jumpToPhysicalPage(physIdx)
                        if isExpanded || isGridLayout {
                            withAnimation(expandSpring) {
                                isExpanded = false
                                isGridLayout = false
                                dragDelta = 0
                            }
                        }
                    },
                    cachedThumbnail: { physIdx in
                        engine.cachedThumbnail(physicalIndex: physIdx)
                    },
                    loadThumbnail: { physIdx in
                        await engine.loadThumbnail(physicalIndex: physIdx)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(width: safeContainerWidth, height: currentHeight, alignment: .top)
        .liquidGlassClearSurface(in: dockShape)
    }

    private var bottomHandleBar: some View {
        Capsule()
            .fill(Color.white.opacity(0.78))
            .frame(width: 44, height: 4)
            .frame(maxWidth: .infinity)
            .frame(height: bottomHandleHeight)
            .contentShape(Rectangle())
            .onTapGesture {
                triggerLightHaptic()
                let nextExpanded = !isExpanded
                withAnimation(expandSpring) {
                    isExpanded = nextExpanded
                    isGridLayout = nextExpanded
                    dragDelta = 0
                }
            }
            .gesture(
                dockDragGesture(
                    collapsed: bottomCollapsedHeight,
                    expanded: bottomExpandedHeight,
                    isVertical: true,
                    isInvertedAxis: true
                )
            )
    }

    // MARK: - Left & Right Side Modes (Single ScrollView + LazyVGrid)

    private func sideDockView(isRight: Bool) -> some View {
        let width = liveLength(
            collapsed: sideCollapsedWidth,
            expanded: sideExpandedWidth,
            isInvertedAxis: isRight
        )

        return Group {
            if let engine, engine.physicalPageCount > 0 {
                sideContentGrid(engine: engine, isRight: isRight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.clear
            }
        }
        .frame(width: width, height: safeContainerHeight)
        .overlay(alignment: isRight ? .leading : .trailing) {
            sideHandleBar(isRight: isRight)
        }
        .liquidGlassClearSurface(in: dockShape)
    }

    private func sideHandleBar(isRight: Bool) -> some View {
        HStack(spacing: 0) {
            if !isRight {
                Spacer(minLength: 0)
            }

            Capsule()
                .fill(Color.white.opacity(0.78))
                .frame(width: 4, height: 44)
                .padding(isRight ? .leading : .trailing, 8)

            if isRight {
                Spacer(minLength: 0)
            }
        }
        .frame(width: sideHandleHitWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            triggerLightHaptic()
            withAnimation(expandSpring) {
                isExpanded.toggle()
                dragDelta = 0
            }
        }
        .gesture(
            dockDragGesture(
                collapsed: sideCollapsedWidth,
                expanded: sideExpandedWidth,
                isVertical: false,
                isInvertedAxis: isRight
            )
        )
    }

    private func sideContentGrid(engine: ComicImageEngine, isRight: Bool) -> some View {
        let collapsedLeadingPad: CGFloat = isRight ? 24 : 14
        let collapsedTrailingPad: CGFloat = isRight ? 14 : 24
        let expandedLeadingPad: CGFloat = isRight ? 28 : 14
        let expandedTrailingPad: CGFloat = isRight ? 14 : 28
        let leadingPad: CGFloat = isGridLayout ? expandedLeadingPad : collapsedLeadingPad
        let trailingPad: CGFloat = isGridLayout ? expandedTrailingPad : collapsedTrailingPad
        let verticalPad: CGFloat = isGridLayout ? 8 : 12

        return GeometryReader { colGeo in
            let viewportHeight = colGeo.size.height
            let topLimit = -(162.0 - 38.0)
            let bottomLimit = viewportHeight - 38.0
            let stickySide = computedStickySide(
                viewportSpan: viewportHeight,
                leadingLimit: topLimit,
                trailingLimit: bottomLimit
            )

            let grabberReserve: CGFloat = 8
            let expandedRowSpacing: CGFloat = 10
            let badgeHeight: CGFloat = 22
            let availableGridH = safeContainerHeight - grabberReserve - 16
            let maxThumbH = floor((availableGridH - 2 * expandedRowSpacing) / 3.0 - badgeHeight)
            let colWidth = floor(max(60, sideExpandedWidth - expandedLeadingPad - expandedTrailingPad - 20) / 3.0)
            let expandedThumbH = min(colWidth * 1.48, max(maxThumbH, 90))
            let expandedThumbW = min(colWidth, floor(expandedThumbH / 1.48))

            let columns = Array(
                repeating: GridItem(.flexible(), spacing: 10),
                count: isGridLayout ? 3 : 1
            )
            let rowSpacing: CGFloat = isGridLayout ? expandedRowSpacing : 12

            ScrollViewReader { proxy in
                ZStack(alignment: .top) {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVGrid(columns: columns, spacing: rowSpacing) {
                            ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                                let isCurrent = currentPhysicalPage == physIdx
                                let cellSize = isGridLayout
                                    ? CGSize(width: expandedThumbW, height: expandedThumbH)
                                    : (isCurrent ? CGSize(width: 110, height: 162) : CGSize(width: 82, height: 122))

                                Button {
                                    triggerLightHaptic()
                                    jumpToPhysicalPage(physIdx)
                                    if isExpanded || isGridLayout {
                                        withAnimation(expandSpring) {
                                            isExpanded = false
                                            isGridLayout = false
                                            dragDelta = 0
                                        }
                                    }
                                } label: {
                                    VStack(spacing: isGridLayout ? 2 : 0) {
                                        ComicThumbCell(
                                            engine: engine,
                                            physicalIndex: physIdx,
                                            isCurrent: isCurrent,
                                            cellSize: cellSize,
                                            showCurrentBorder: isGridLayout,
                                            prominentShadow: isCurrent
                                        )
                                        .background {
                                            if !isGridLayout && isCurrent {
                                                GeometryReader { itemGeo in
                                                    Color.clear.preference(
                                                        key: CurrentThumbFrameKey.self,
                                                        value: itemGeo.frame(in: .named("dockViewport"))
                                                    )
                                                }
                                            }
                                        }

                                        pageNumberBadge(physIdx: physIdx, isCurrent: isCurrent, isGridLayout: isGridLayout)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                                .opacity(!isGridLayout && isCurrent && stickySide != .none ? 0 : 1)
                                .id(physIdx)
                                .onAppear {
                                    visibleThumbIndices.insert(physIdx)
                                }
                                .onDisappear {
                                    visibleThumbIndices.remove(physIdx)
                                }
                            }
                        }
                        .animation(gridReflowSpring, value: isGridLayout)
                        .padding(.leading, leadingPad)
                        .padding(.trailing, trailingPad)
                        .padding(.vertical, verticalPad)
                    }
                    .frame(width: isGridLayout ? sideExpandedWidth : colGeo.size.width, height: colGeo.size.height)
                    .coordinateSpace(name: "dockViewport")
                    .onPreferenceChange(CurrentThumbFrameKey.self) { newFrame in
                        guard !isGridLayout else { return }
                        if newFrame != currentThumbFrame {
                            currentThumbFrame = newFrame
                        }
                        if newFrame != .zero {
                            if newFrame.minY <= topLimit {
                                lastExitedSide = .leading
                            } else if newFrame.minY >= bottomLimit {
                                lastExitedSide = .trailing
                            } else {
                                lastExitedSide = .none
                            }
                        }
                    }
                    .onAppear {
                        proxy.scrollTo(currentPhysicalPage, anchor: .center)
                    }
                    .onChange(of: currentPhysicalPage) { _, newPhys in
                        currentThumbFrame = .zero
                        lastExitedSide = .none
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo(newPhys, anchor: .center)
                        }
                    }
                    .onChange(of: isGridLayout) { _, _ in
                        withAnimation(gridReflowSpring) {
                            proxy.scrollTo(currentPhysicalPage, anchor: .center)
                        }
                    }

                    if !isGridLayout && stickySide != .none {
                        let stickyY = (stickySide == .leading) ? topLimit : bottomLimit
                        Button {
                            triggerLightHaptic()
                            withAnimation(expandSpring) {
                                proxy.scrollTo(currentPhysicalPage, anchor: .center)
                            }
                        } label: {
                            ComicThumbCell(
                                engine: engine,
                                physicalIndex: currentPhysicalPage,
                                isCurrent: true,
                                cellSize: CGSize(width: 110, height: 162),
                                showCurrentBorder: false,
                                prominentShadow: true
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.leading, collapsedLeadingPad)
                            .padding(.trailing, collapsedTrailingPad)
                        }
                        .buttonStyle(.plain)
                        .offset(y: stickyY)
                    }
                }
                .frame(width: colGeo.size.width, height: colGeo.size.height, alignment: isRight ? .topTrailing : .topLeading)
                .clipped()
            }
        }
    }

    // MARK: - Smart Sticky Edge (Collapsed Only)

    private func computedStickySide(
        viewportSpan: CGFloat,
        leadingLimit: CGFloat,
        trailingLimit: CGFloat
    ) -> CurrentThumbPinEdge {
        guard !isGridLayout, viewportSpan > 20 else { return .none }

        if visibleThumbIndices.contains(currentPhysicalPage), currentThumbFrame != .zero {
            if currentThumbFrame.minY <= leadingLimit {
                return .leading
            }
            if currentThumbFrame.minY >= trailingLimit {
                return .trailing
            }
            return .none
        } else if !visibleThumbIndices.contains(currentPhysicalPage) {
            if lastExitedSide != .none {
                return lastExitedSide
            }
            if let minVis = visibleThumbIndices.min(), currentPhysicalPage < minVis {
                return .leading
            }
            if let maxVis = visibleThumbIndices.max(), currentPhysicalPage > maxVis {
                return .trailing
            }
        }
        return .none
    }

    // MARK: - Helpers

    @ViewBuilder
    private func pageNumberBadge(physIdx: Int, isCurrent: Bool, isGridLayout: Bool) -> some View {
        if isCurrent && isGridLayout {
            Text("\(physIdx + 1)")
                .font(.system(size: 11, weight: .bold))
                .monospacedDigit()
                .minimumScaleFactor(0.75)
                .lineLimit(1)
                .foregroundStyle(.black)
                .frame(width: 20, height: 20)
                .background(Color.white, in: Circle())
        } else if !isCurrent {
            Text("\(physIdx + 1)")
                .font(.system(size: 10, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.5))
                .frame(height: isGridLayout ? 20 : 18)
        }
    }

    private func jumpToPhysicalPage(_ physIdx: Int) {
        if let targetIdx = virtualPages.firstIndex(where: { $0.physicalPageIndex == physIdx }) {
            onSelectVirtualPage(targetIdx)
        }
    }

    private func triggerLightHaptic() {
        guard hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// MARK: - Bottom Native UICollectionView (Single Container, Zero Ghosting)

private struct PanelsBottomCollectionView: UIViewRepresentable {
    let totalPages: Int
    let currentIndex: Int
    let isGridLayout: Bool
    let containerWidth: CGFloat
    let expandedHeight: CGFloat
    let hapticsEnabled: Bool
    let onSelectPage: (Int) -> Void
    let cachedThumbnail: @Sendable (Int) -> UIImage?
    let loadThumbnail: @Sendable (Int) async -> UIImage?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PanelsBottomCollectionContainerView {
        let initialWidth = containerWidth > 0 ? containerWidth : UIScreen.main.bounds.width
        let layout = makeLayout(isGridLayout: isGridLayout, width: initialWidth, expandedHeight: expandedHeight)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .clear
        cv.showsHorizontalScrollIndicator = false
        cv.showsVerticalScrollIndicator = false
        cv.alwaysBounceHorizontal = !isGridLayout
        cv.alwaysBounceVertical = isGridLayout
        cv.dataSource = context.coordinator
        cv.delegate = context.coordinator
        cv.register(PanelsThumbCollectionCell.self, forCellWithReuseIdentifier: PanelsThumbCollectionCell.reuseID)

        let container = PanelsBottomCollectionContainerView(collectionView: cv)
        let coord = context.coordinator
        coord.collectionView = cv
        coord.stickyView = container.stickyButton
        coord.lastGridLayout = isGridLayout
        coord.lastCurrentIndex = currentIndex
        coord.lastTotalPages = totalPages
        coord.lastLayoutWidth = initialWidth

        container.stickyButton.addTarget(coord, action: #selector(Coordinator.handleStickyTap), for: .touchUpInside)
        container.onLayout = { [weak coord] bounds in
            coord?.handleContainerLayout(bounds: bounds)
        }
        return container
    }

    func updateUIView(_ container: PanelsBottomCollectionContainerView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        let cv = container.collectionView
        let width = container.bounds.width > 0 ? container.bounds.width : containerWidth

        if coord.lastTotalPages != totalPages {
            coord.lastTotalPages = totalPages
            cv.reloadData()
        }

        // 仅在内部网格布局状态真正变化时执行原生布局飞移动画（单容器零重影）
        if coord.lastGridLayout != isGridLayout {
            let targetGridLayout = isGridLayout
            coord.lastGridLayout = targetGridLayout
            coord.lastCurrentIndex = currentIndex
            coord.lastLayoutWidth = width
            coord.hideStickyOverlay()

            let nextLayout = makeLayout(isGridLayout: targetGridLayout, width: width, expandedHeight: expandedHeight)
            cv.alwaysBounceHorizontal = !targetGridLayout
            cv.alwaysBounceVertical = targetGridLayout
            cv.setCollectionViewLayout(nextLayout, animated: true) { _ in
                guard coord.lastGridLayout == targetGridLayout else { return }
                coord.scrollToCurrent(animated: true)
                coord.updateStickyOverlay()
            }
            coord.refreshVisibleCellsAppearance()
            coord.refreshStickyThumbnail()
        } else if coord.lastCurrentIndex != currentIndex {
            coord.lastCurrentIndex = currentIndex
            if !isGridLayout {
                cv.collectionViewLayout.invalidateLayout()
                cv.layoutIfNeeded()
            }
            coord.refreshVisibleCellsAppearance()
            coord.refreshStickyThumbnail()
            coord.scrollToCurrent(animated: true)
            coord.updateStickyOverlay()
        } else if isGridLayout && abs(coord.lastLayoutWidth - width) > 1 {
            coord.lastLayoutWidth = width
            if let flow = cv.collectionViewLayout as? UICollectionViewFlowLayout {
                let updated = makeLayout(isGridLayout: true, width: width, expandedHeight: expandedHeight)
                flow.itemSize = updated.itemSize
                flow.invalidateLayout()
            }
        }
    }

    private func makeLayout(isGridLayout: Bool, width: CGFloat, expandedHeight: CGFloat) -> UICollectionViewFlowLayout {
        let layout = UICollectionViewFlowLayout()
        if isGridLayout {
            layout.scrollDirection = .vertical
            layout.minimumInteritemSpacing = 10
            layout.minimumLineSpacing = 12
            layout.sectionInset = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
            let colWidth = floor(max(70, (width - 32 - 20) / 3.0))
            let availableGridH = max(300, expandedHeight - 32 - 16)
            let maxItemH = floor((availableGridH - 24) / 3.0)
            let idealItemH = floor(colWidth * 1.48) + 22
            let itemH = max(104, min(idealItemH, maxItemH))
            layout.itemSize = CGSize(width: colWidth, height: itemH)
        } else {
            layout.scrollDirection = .horizontal
            layout.minimumLineSpacing = 10
            layout.minimumInteritemSpacing = 10
            layout.sectionInset = UIEdgeInsets(top: 6, left: 16, bottom: 6, right: 16)
        }
        return layout
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIScrollViewDelegate {
        var parent: PanelsBottomCollectionView
        weak var collectionView: UICollectionView?
        weak var stickyView: PanelsStickyThumbView?
        var lastGridLayout: Bool = false
        var lastCurrentIndex: Int = -1
        var lastTotalPages: Int = 0
        var lastLayoutWidth: CGFloat = 0
        private var didInitialScroll: Bool = false

        init(parent: PanelsBottomCollectionView) {
            self.parent = parent
        }

        func handleContainerLayout(bounds: CGRect) {
            guard bounds.width > 0, let cv = collectionView else { return }
            if !didInitialScroll && parent.totalPages > 0 {
                didInitialScroll = true
                cv.layoutIfNeeded()
                scrollToCurrent(animated: false)
                refreshStickyThumbnail()
                updateStickyOverlay()
            } else {
                updateStickyOverlay()
            }
        }

        @objc func handleStickyTap() {
            if parent.hapticsEnabled {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            scrollToCurrent(animated: true)
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.totalPages
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: PanelsThumbCollectionCell.reuseID,
                for: indexPath
            ) as! PanelsThumbCollectionCell
            let idx = indexPath.item
            cell.configure(
                pageIndex: idx,
                isCurrent: idx == parent.currentIndex,
                isGridLayout: parent.isGridLayout,
                cachedThumbnail: parent.cachedThumbnail,
                loader: parent.loadThumbnail
            )
            return cell
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            sizeForItemAt indexPath: IndexPath
        ) -> CGSize {
            if parent.isGridLayout, let flow = collectionViewLayout as? UICollectionViewFlowLayout {
                return flow.itemSize
            }
            let maxH = max(80, collectionView.bounds.height - 12)
            // 收起态：当前页放大（104×138 缩略图 + 18pt 槽位），普通页略小（76×112 缩略图 + 18pt 页码）
            return indexPath.item == parent.currentIndex
                ? CGSize(width: 104, height: min(156, maxH))
                : CGSize(width: 76, height: min(130, maxH))
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            parent.onSelectPage(indexPath.item)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            updateStickyOverlay()
        }

        func refreshVisibleCellsAppearance() {
            guard let cv = collectionView else { return }
            for cell in cv.visibleCells {
                guard let thumbCell = cell as? PanelsThumbCollectionCell,
                      let ip = cv.indexPath(for: cell) else { continue }
                thumbCell.updateSelection(isCurrent: ip.item == parent.currentIndex, isGridLayout: parent.isGridLayout)
            }
        }

        func refreshStickyThumbnail() {
            guard let sticky = stickyView,
                  parent.currentIndex >= 0,
                  parent.currentIndex < parent.totalPages else { return }
            sticky.configure(
                pageIndex: parent.currentIndex,
                cachedThumbnail: parent.cachedThumbnail,
                loader: parent.loadThumbnail
            )
        }

        func hideStickyOverlay() {
            stickyView?.isHidden = true
            guard let cv = collectionView else { return }
            for cell in cv.visibleCells {
                cell.alpha = 1
            }
        }

        func updateStickyOverlay() {
            guard !parent.isGridLayout,
                  let cv = collectionView,
                  let sticky = stickyView,
                  cv.bounds.width > 20,
                  parent.currentIndex >= 0,
                  parent.currentIndex < parent.totalPages else {
                hideStickyOverlay()
                return
            }

            let currentIP = IndexPath(item: parent.currentIndex, section: 0)
            guard let attrs = cv.layoutAttributesForItem(at: currentIP) else {
                hideStickyOverlay()
                return
            }

            let itemMinX = attrs.frame.minX - cv.contentOffset.x
            let leftLimit = -(attrs.frame.width - 38.0)
            let rightLimit = cv.bounds.width - 38.0

            let pinnedX: CGFloat?
            if itemMinX <= leftLimit {
                pinnedX = leftLimit
            } else if itemMinX >= rightLimit {
                pinnedX = rightLimit
            } else {
                pinnedX = nil
            }

            if let pinnedX {
                sticky.frame = CGRect(
                    x: pinnedX,
                    y: attrs.frame.minY,
                    width: attrs.frame.width,
                    height: attrs.frame.height
                )
                sticky.isHidden = false
                let currentCell = cv.cellForItem(at: currentIP)
                for cell in cv.visibleCells {
                    cell.alpha = (cell === currentCell) ? 0 : 1
                }
            } else {
                sticky.isHidden = true
                for cell in cv.visibleCells {
                    cell.alpha = 1
                }
            }
        }

        func scrollToCurrent(animated: Bool) {
            guard let cv = collectionView,
                  parent.currentIndex >= 0,
                  parent.currentIndex < parent.totalPages else { return }
            let ip = IndexPath(item: parent.currentIndex, section: 0)
            let pos: UICollectionView.ScrollPosition = parent.isGridLayout ? .centeredVertically : .centeredHorizontally
            cv.scrollToItem(at: ip, at: pos, animated: animated)
        }
    }
}

private final class PanelsBottomCollectionContainerView: UIView {
    let collectionView: UICollectionView
    let stickyButton = PanelsStickyThumbView()
    var onLayout: ((CGRect) -> Void)?

    init(collectionView: UICollectionView) {
        self.collectionView = collectionView
        super.init(frame: .zero)
        clipsToBounds = true
        backgroundColor = .clear
        addSubview(collectionView)
        stickyButton.isHidden = true
        addSubview(stickyButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        collectionView.frame = bounds
        onLayout?(bounds)
    }
}

private final class PanelsStickyThumbView: UIControl {
    private let cardContainer = UIView()
    private let imageView = UIImageView()
    private var representedPageIndex: Int = -1
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        cardContainer.isUserInteractionEnabled = false
        cardContainer.layer.shadowColor = UIColor.black.cgColor
        cardContainer.layer.shadowOpacity = 0.48
        cardContainer.layer.shadowRadius = 8
        cardContainer.layer.shadowOffset = CGSize(width: 0, height: 4)
        addSubview(cardContainer)

        imageView.isUserInteractionEnabled = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 6
        imageView.layer.borderWidth = 0.5
        imageView.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        imageView.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        cardContainer.addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cardContainer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(20, bounds.height - 18))
        imageView.frame = cardContainer.bounds
    }

    func configure(
        pageIndex: Int,
        cachedThumbnail: (Int) -> UIImage?,
        loader: @escaping @Sendable (Int) async -> UIImage?
    ) {
        if representedPageIndex == pageIndex && imageView.image != nil {
            return
        }
        loadTask?.cancel()
        representedPageIndex = pageIndex

        if let cached = cachedThumbnail(pageIndex) {
            imageView.image = cached
            return
        }

        imageView.image = nil
        loadTask = Task { @MainActor [weak self] in
            let img = await loader(pageIndex)
            guard let self, !Task.isCancelled, self.representedPageIndex == pageIndex else { return }
            self.imageView.image = img
        }
    }
}

private final class PanelsThumbCollectionCell: UICollectionViewCell {
    static let reuseID = "PanelsThumbCollectionCell"

    private let cardContainer = UIView()
    private let imageView = UIImageView()
    private let pageLabel = UILabel()
    private var representedPageIndex: Int = -1
    private var loadTask: Task<Void, Never>?
    private var isCurrentPage: Bool = false
    private var isExpandedLayout: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)

        cardContainer.layer.shadowColor = UIColor.black.cgColor
        contentView.addSubview(cardContainer)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 6
        imageView.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        cardContainer.addSubview(imageView)

        pageLabel.textAlignment = .center
        pageLabel.numberOfLines = 1
        pageLabel.adjustsFontSizeToFitWidth = true
        pageLabel.minimumScaleFactor = 0.75
        contentView.addSubview(pageLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isCurrentPage && !isExpandedLayout {
            let imgH = max(20, bounds.height - 18)
            cardContainer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: imgH)
            imageView.frame = cardContainer.bounds
            pageLabel.frame = .zero
            return
        }

        let labelSlotH: CGFloat = isExpandedLayout ? 22 : 18
        let maxImgH = max(20, bounds.height - labelSlotH)
        let imgW: CGFloat
        let imgH: CGFloat
        if isExpandedLayout {
            imgW = min(bounds.width, floor(maxImgH / 1.48))
            imgH = min(maxImgH, floor(imgW * 1.48))
        } else {
            imgW = bounds.width
            imgH = maxImgH
        }

        let cardX = floor((bounds.width - imgW) * 0.5)
        cardContainer.frame = CGRect(x: cardX, y: 0, width: imgW, height: imgH)
        imageView.frame = cardContainer.bounds

        if isCurrentPage && isExpandedLayout {
            let badgeSize: CGFloat = 20
            let badgeY = imgH + max(0, floor((labelSlotH - badgeSize) * 0.5))
            pageLabel.frame = CGRect(
                x: floor((bounds.width - badgeSize) * 0.5),
                y: badgeY,
                width: badgeSize,
                height: badgeSize
            )
            pageLabel.layer.cornerRadius = badgeSize * 0.5
        } else {
            pageLabel.frame = CGRect(x: 0, y: imgH, width: bounds.width, height: labelSlotH)
            pageLabel.layer.cornerRadius = 0
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        representedPageIndex = -1
        imageView.image = nil
        alpha = 1
    }

    func configure(
        pageIndex: Int,
        isCurrent: Bool,
        isGridLayout: Bool,
        cachedThumbnail: (Int) -> UIImage?,
        loader: @escaping @Sendable (Int) async -> UIImage?
    ) {
        updateSelection(isCurrent: isCurrent, isGridLayout: isGridLayout)
        pageLabel.text = "\(pageIndex + 1)"

        // 仅当同一页且已有图时跳过重复加载，避免闪烁；换页时必须取消旧任务并清空旧图
        if representedPageIndex == pageIndex && imageView.image != nil {
            return
        }
        loadTask?.cancel()
        representedPageIndex = pageIndex

        if let cached = cachedThumbnail(pageIndex) {
            imageView.image = cached
            return
        }

        imageView.image = nil
        loadTask = Task { @MainActor [weak self] in
            let img = await loader(pageIndex)
            guard let self, !Task.isCancelled, self.representedPageIndex == pageIndex else { return }
            self.imageView.image = img
        }
    }

    func updateSelection(isCurrent: Bool, isGridLayout: Bool) {
        isCurrentPage = isCurrent
        isExpandedLayout = isGridLayout

        let showWhiteBorder = isCurrent && isGridLayout
        imageView.layer.borderWidth = showWhiteBorder ? 1.5 : 0.5
        imageView.layer.borderColor = showWhiteBorder
            ? UIColor.white.cgColor
            : UIColor.white.withAlphaComponent(0.14).cgColor

        cardContainer.layer.shadowOpacity = isCurrent ? 0.48 : 0.28
        cardContainer.layer.shadowRadius = isCurrent ? 8 : 4
        cardContainer.layer.shadowOffset = CGSize(width: 0, height: isCurrent ? 4 : 2)

        if isCurrent && isGridLayout {
            pageLabel.isHidden = false
            pageLabel.font = .systemFont(ofSize: 11, weight: .bold)
            pageLabel.adjustsFontSizeToFitWidth = true
            pageLabel.minimumScaleFactor = 0.75
            pageLabel.textColor = .black
            pageLabel.backgroundColor = .white
            pageLabel.clipsToBounds = true
        } else if isCurrent {
            pageLabel.isHidden = true
            pageLabel.backgroundColor = .clear
        } else {
            pageLabel.isHidden = false
            pageLabel.font = .systemFont(ofSize: 10, weight: .regular)
            pageLabel.adjustsFontSizeToFitWidth = true
            pageLabel.minimumScaleFactor = 0.75
            pageLabel.textColor = UIColor.white.withAlphaComponent(0.5)
            pageLabel.backgroundColor = .clear
            pageLabel.clipsToBounds = false
        }

        setNeedsLayout()
    }
}

struct ComicThumbCell: View {
    let engine: ComicImageEngine
    let physicalIndex: Int
    let isCurrent: Bool
    var cellSize: CGSize = CGSize(width: 82, height: 122)
    var showCurrentBorder: Bool = false
    var prominentShadow: Bool = false

    @State private var thumb: UIImage?
    @State private var loadedPhysicalIndex: Int = -1

    var body: some View {
        let displayedThumb = (loadedPhysicalIndex == physicalIndex ? thumb : nil)
            ?? engine.cachedThumbnail(physicalIndex: physicalIndex)
        let cardShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        Color.white.opacity(0.12)
            .frame(width: cellSize.width, height: cellSize.height)
            .overlay {
                if let displayedThumb {
                    Image(uiImage: displayedThumb)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                }
            }
            .clipped()
            .clipShape(cardShape)
            .overlay(
                cardShape.stroke(
                    (isCurrent && showCurrentBorder) ? Color.white : Color.white.opacity(0.14),
                    lineWidth: (isCurrent && showCurrentBorder) ? 1.5 : 0.5
                )
            )
            .shadow(
                color: .black.opacity(prominentShadow ? 0.48 : 0.28),
                radius: prominentShadow ? 8 : 4,
                x: 0,
                y: prominentShadow ? 4 : 2
            )
            .task(id: physicalIndex) {
                let targetIndex = physicalIndex
                if loadedPhysicalIndex == targetIndex && thumb != nil {
                    return
                }
                if let cached = engine.cachedThumbnail(physicalIndex: targetIndex) {
                    thumb = cached
                    loadedPhysicalIndex = targetIndex
                } else {
                    thumb = nil
                    loadedPhysicalIndex = -1
                    let loaded = await engine.loadThumbnail(physicalIndex: targetIndex)
                    guard !Task.isCancelled, targetIndex == physicalIndex else { return }
                    thumb = loaded
                    loadedPhysicalIndex = targetIndex
                }
            }
    }
}
