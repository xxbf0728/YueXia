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

    @Namespace private var thumbNS

    @State private var dragOffset: CGFloat = 0
    @State private var isDraggingHandle: Bool = false
    @State private var didCrossThresholdInDrag: Bool = false
    @State private var currentThumbFrame: CGRect = .zero
    @State private var visibleThumbIndices: Set<Int> = []
    @State private var lastExitedSide: CurrentThumbPinEdge = .none
    @State private var expandedScrollId: Int? = nil

    private let expandSpring = Animation.spring(response: 0.38, dampingFraction: 0.84)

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

    private var liveBottomHeight: CGFloat {
        let base = isExpanded ? bottomExpandedHeight : bottomCollapsedHeight
        // Dragging up gives negative translation.height, increasing height
        return min(bottomExpandedHeight, max(bottomCollapsedHeight, base - dragOffset))
    }

    private var sideExpandedWidth: CGFloat {
        max(sideCollapsedWidth, safeContainerWidth - 20)
    }

    private func liveSideWidth(isRight: Bool) -> CGFloat {
        let base = isExpanded ? sideExpandedWidth : sideCollapsedWidth
        let raw = isRight ? (base - dragOffset) : (base + dragOffset)
        return min(sideExpandedWidth, max(sideCollapsedWidth, raw))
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
        .onChange(of: dockPosition) { _, _ in
            resetTrackingState()
        }
        .onChange(of: isExpanded) { _, newExpanded in
            currentThumbFrame = .zero
            visibleThumbIndices.removeAll()
            lastExitedSide = .none
            if newExpanded {
                expandedScrollId = currentPhysicalPage
            }
        }
    }

    private func resetTrackingState() {
        dragOffset = 0
        isDraggingHandle = false
        didCrossThresholdInDrag = false
        currentThumbFrame = .zero
        visibleThumbIndices.removeAll()
        lastExitedSide = .none
    }

    // MARK: - Bottom Mode

    private var bottomDockView: some View {
        VStack(spacing: 0) {
            bottomHandleBar

            if let engine, engine.physicalPageCount > 0 {
                ZStack {
                    if isExpanded {
                        bottomExpandedGrid(engine: engine)
                            .transition(.identity)
                    } else {
                        bottomCollapsedStrip(engine: engine)
                            .transition(.identity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(width: safeContainerWidth, height: liveBottomHeight, alignment: .top)
        .panelsLiquidGlassSurface(in: dockShape)
    }

    private var bottomHandleBar: some View {
        Capsule()
            .fill(Color.white.opacity(0.78))
            .frame(width: 44, height: 4)
            .frame(maxWidth: .infinity)
            .frame(height: bottomHandleHeight)
            .contentShape(Rectangle())
            .gesture(handleDragGesture(for: .bottom))
    }

    private func bottomCollapsedStrip(engine: ComicImageEngine) -> some View {
        GeometryReader { stripGeo in
            let viewportWidth = stripGeo.size.width
            let leftLimit = -(104.0 - 38.0)
            let rightLimit = viewportWidth - 38.0
            let stickySide = computedStickySide(
                viewportSpan: viewportWidth,
                leadingLimit: leftLimit,
                trailingLimit: rightLimit
            )

            ScrollViewReader { proxy in
                ZStack(alignment: .topLeading) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .bottom, spacing: 10) {
                            ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                                let isCurrent = currentPhysicalPage == physIdx
                                let cellSize = isCurrent ? CGSize(width: 104, height: 154) : CGSize(width: 76, height: 112)
                                Button {
                                    triggerLightHaptic()
                                    jumpToPhysicalPage(physIdx)
                                } label: {
                                    VStack(spacing: 0) {
                                        ComicThumbCell(
                                            engine: engine,
                                            physicalIndex: physIdx,
                                            isCurrent: isCurrent,
                                            cellSize: cellSize,
                                            showCurrentBorder: false,
                                            prominentShadow: isCurrent
                                        )
                                        .matchedGeometryEffect(id: "thumb_card_\(physIdx)", in: thumbNS, properties: .frame)
                                        .background {
                                            if isCurrent {
                                                GeometryReader { itemGeo in
                                                    Color.clear.preference(
                                                        key: CurrentThumbFrameKey.self,
                                                        value: itemGeo.frame(in: .named("dockViewport"))
                                                    )
                                                }
                                            }
                                        }

                                        if !isCurrent {
                                            pageNumberBadge(physIdx: physIdx, isCurrent: false, isExpanded: false)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .opacity(isCurrent && stickySide != .none ? 0 : 1)
                                .id(physIdx)
                                .onAppear {
                                    visibleThumbIndices.insert(physIdx)
                                }
                                .onDisappear {
                                    visibleThumbIndices.remove(physIdx)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                    }
                    .coordinateSpace(name: "dockViewport")
                    .onPreferenceChange(CurrentThumbFrameKey.self) { newFrame in
                        if newFrame != currentThumbFrame {
                            currentThumbFrame = newFrame
                        }
                        if newFrame != .zero {
                            if newFrame.minX <= leftLimit {
                                lastExitedSide = .leading
                            } else if newFrame.minX >= rightLimit {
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

                    if !isExpanded && stickySide != .none {
                        let stickyX = (stickySide == .leading) ? leftLimit : rightLimit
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
                                cellSize: CGSize(width: 104, height: 154),
                                showCurrentBorder: false,
                                prominentShadow: true
                            )
                        }
                        .buttonStyle(.plain)
                        .offset(x: stickyX, y: 8)
                    }
                }
                .frame(width: stripGeo.size.width, height: stripGeo.size.height, alignment: .topLeading)
            }
        }
    }

    private func bottomExpandedGrid(engine: ComicImageEngine) -> some View {
        GeometryReader { gridGeo in
            let grabberReserve: CGFloat = 24
            let rowSpacing: CGFloat = 10
            let badgeHeight: CGFloat = 22
            let availableGridH = bottomExpandedHeight - grabberReserve - 16
            let maxThumbH = floor((availableGridH - 2 * rowSpacing) / 3.0 - badgeHeight)
            let colWidth = floor(max(60, gridGeo.size.width - 32 - 24) / 3.0)
            let thumbH = min(colWidth * 1.48, max(maxThumbH, 90))
            let thumbW = min(colWidth, floor(thumbH / 1.48))

            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
                    spacing: rowSpacing
                ) {
                    ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                        let isCurrent = currentPhysicalPage == physIdx
                        Button {
                            triggerLightHaptic()
                            jumpToPhysicalPage(physIdx)
                            withAnimation(expandSpring) {
                                isExpanded = false
                                dragOffset = 0
                                isDraggingHandle = false
                                didCrossThresholdInDrag = false
                            }
                        } label: {
                            VStack(spacing: 2) {
                                ComicThumbCell(
                                    engine: engine,
                                    physicalIndex: physIdx,
                                    isCurrent: isCurrent,
                                    cellSize: CGSize(width: thumbW, height: thumbH),
                                    showCurrentBorder: true,
                                    prominentShadow: isCurrent
                                )
                                .matchedGeometryEffect(id: "thumb_card_\(physIdx)", in: thumbNS, properties: .frame)

                                pageNumberBadge(physIdx: physIdx, isCurrent: isCurrent, isExpanded: true)
                            }
                        }
                        .buttonStyle(.plain)
                        .id(physIdx)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .scrollPosition(id: $expandedScrollId, anchor: .center)
            .mask(
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 28)
                }
            )
            .onAppear {
                expandedScrollId = currentPhysicalPage
            }
        }
    }

    // MARK: - Left & Right Side Modes

    private func sideDockView(isRight: Bool) -> some View {
        let width = liveSideWidth(isRight: isRight)

        return Group {
            if let engine, engine.physicalPageCount > 0 {
                ZStack {
                    if isExpanded {
                        sideExpandedGrid(engine: engine, isRight: isRight)
                            .transition(.identity)
                    } else {
                        sideCollapsedColumn(engine: engine, isRight: isRight)
                            .transition(.identity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else {
                Color.clear
            }
        }
        .frame(width: width, height: safeContainerHeight)
        .overlay(alignment: isRight ? .leading : .trailing) {
            sideHandleBar(isRight: isRight)
        }
        .panelsLiquidGlassSurface(in: dockShape)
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
        .gesture(handleDragGesture(for: isRight ? .right : .left))
    }

    private func sideCollapsedColumn(engine: ComicImageEngine, isRight: Bool) -> some View {
        GeometryReader { colGeo in
            let viewportHeight = colGeo.size.height
            let topLimit = -(162.0 - 38.0)
            let bottomLimit = viewportHeight - 38.0
            let stickySide = computedStickySide(
                viewportSpan: viewportHeight,
                leadingLimit: topLimit,
                trailingLimit: bottomLimit
            )
            let leadingPad: CGFloat = isRight ? 24 : 14
            let trailingPad: CGFloat = isRight ? 14 : 24

            ScrollViewReader { proxy in
                ZStack(alignment: .top) {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 12) {
                            ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                                let isCurrent = currentPhysicalPage == physIdx
                                let cellSize = isCurrent ? CGSize(width: 110, height: 162) : CGSize(width: 82, height: 122)
                                Button {
                                    triggerLightHaptic()
                                    jumpToPhysicalPage(physIdx)
                                } label: {
                                    VStack(spacing: 0) {
                                        ComicThumbCell(
                                            engine: engine,
                                            physicalIndex: physIdx,
                                            isCurrent: isCurrent,
                                            cellSize: cellSize,
                                            showCurrentBorder: false,
                                            prominentShadow: isCurrent
                                        )
                                        .matchedGeometryEffect(id: "thumb_card_\(physIdx)", in: thumbNS, properties: .frame)
                                        .background {
                                            if isCurrent {
                                                GeometryReader { itemGeo in
                                                    Color.clear.preference(
                                                        key: CurrentThumbFrameKey.self,
                                                        value: itemGeo.frame(in: .named("dockViewport"))
                                                    )
                                                }
                                            }
                                        }

                                        if !isCurrent {
                                            pageNumberBadge(physIdx: physIdx, isCurrent: false, isExpanded: false)
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                                .opacity(isCurrent && stickySide != .none ? 0 : 1)
                                .id(physIdx)
                                .onAppear {
                                    visibleThumbIndices.insert(physIdx)
                                }
                                .onDisappear {
                                    visibleThumbIndices.remove(physIdx)
                                }
                            }
                        }
                        .padding(.leading, leadingPad)
                        .padding(.trailing, trailingPad)
                        .padding(.vertical, 12)
                    }
                    .coordinateSpace(name: "dockViewport")
                    .onPreferenceChange(CurrentThumbFrameKey.self) { newFrame in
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

                    if !isExpanded && stickySide != .none {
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
                            .padding(.leading, leadingPad)
                            .padding(.trailing, trailingPad)
                        }
                        .buttonStyle(.plain)
                        .offset(y: stickyY)
                    }
                }
                .frame(width: colGeo.size.width, height: colGeo.size.height, alignment: .top)
            }
        }
    }

    private func sideExpandedGrid(engine: ComicImageEngine, isRight: Bool) -> some View {
        let leadingPad: CGFloat = isRight ? 28 : 14
        let trailingPad: CGFloat = isRight ? 14 : 28

        return GeometryReader { gridGeo in
            let grabberReserve: CGFloat = 8
            let rowSpacing: CGFloat = 10
            let badgeHeight: CGFloat = 22
            let availableGridH = safeContainerHeight - grabberReserve - 16
            let maxThumbH = floor((availableGridH - 2 * rowSpacing) / 3.0 - badgeHeight)
            let colWidth = floor(max(60, gridGeo.size.width - leadingPad - trailingPad - 24) / 3.0)
            let thumbH = min(colWidth * 1.48, max(maxThumbH, 90))
            let thumbW = min(colWidth, floor(thumbH / 1.48))

            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
                    spacing: rowSpacing
                ) {
                    ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                        let isCurrent = currentPhysicalPage == physIdx
                        Button {
                            triggerLightHaptic()
                            jumpToPhysicalPage(physIdx)
                            withAnimation(expandSpring) {
                                isExpanded = false
                                dragOffset = 0
                                isDraggingHandle = false
                                didCrossThresholdInDrag = false
                            }
                        } label: {
                            VStack(spacing: 2) {
                                ComicThumbCell(
                                    engine: engine,
                                    physicalIndex: physIdx,
                                    isCurrent: isCurrent,
                                    cellSize: CGSize(width: thumbW, height: thumbH),
                                    showCurrentBorder: true,
                                    prominentShadow: isCurrent
                                )
                                .matchedGeometryEffect(id: "thumb_card_\(physIdx)", in: thumbNS, properties: .frame)

                                pageNumberBadge(physIdx: physIdx, isCurrent: isCurrent, isExpanded: true)
                            }
                        }
                        .buttonStyle(.plain)
                        .id(physIdx)
                    }
                }
                .scrollTargetLayout()
                .padding(.leading, leadingPad)
                .padding(.trailing, trailingPad)
                .padding(.vertical, 8)
            }
            .scrollPosition(id: $expandedScrollId, anchor: .center)
            .onAppear {
                expandedScrollId = currentPhysicalPage
            }
        }
    }

    // MARK: - Handle Drag Gesture (Never Attached to ScrollView)

    private func handleDragGesture(for position: ComicDockPosition) -> some Gesture {
        let span: CGFloat = (position == .bottom)
            ? max(1, bottomExpandedHeight - bottomCollapsedHeight)
            : max(1, sideExpandedWidth - sideCollapsedWidth)

        return DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                let distance = hypot(value.translation.width, value.translation.height)
                guard isDraggingHandle || distance > 4 else { return }
                isDraggingHandle = true
                if didCrossThresholdInDrag {
                    return
                }
                let rawOffset: CGFloat
                let deltaTowardToggle: CGFloat
                switch position {
                case .bottom:
                    rawOffset = value.translation.height
                    deltaTowardToggle = isExpanded ? value.translation.height : -value.translation.height
                case .left:
                    rawOffset = value.translation.width
                    deltaTowardToggle = isExpanded ? -value.translation.width : value.translation.width
                case .right:
                    rawOffset = value.translation.width
                    deltaTowardToggle = isExpanded ? value.translation.width : -value.translation.width
                }

                if deltaTowardToggle >= span * 0.40 {
                    didCrossThresholdInDrag = true
                    triggerLightHaptic()
                    let targetExpanded = !isExpanded
                    if targetExpanded {
                        expandedScrollId = currentPhysicalPage
                    }
                    withAnimation(expandSpring) {
                        isExpanded = targetExpanded
                        dragOffset = 0
                    }
                } else {
                    dragOffset = rawOffset
                }
            }
            .onEnded { value in
                let distance = hypot(value.translation.width, value.translation.height)
                if !isDraggingHandle && distance <= 6 {
                    triggerLightHaptic()
                    let targetExpanded = !isExpanded
                    if targetExpanded {
                        expandedScrollId = currentPhysicalPage
                    }
                    withAnimation(expandSpring) {
                        isExpanded = targetExpanded
                        dragOffset = 0
                        isDraggingHandle = false
                        didCrossThresholdInDrag = false
                    }
                    return
                }

                if didCrossThresholdInDrag {
                    withAnimation(expandSpring) {
                        dragOffset = 0
                        isDraggingHandle = false
                        didCrossThresholdInDrag = false
                    }
                    return
                }

                let delta: CGFloat
                let predictedDelta: CGFloat
                switch position {
                case .bottom:
                    delta = -value.translation.height
                    predictedDelta = -value.predictedEndTranslation.height
                case .left:
                    delta = value.translation.width
                    predictedDelta = value.predictedEndTranslation.width
                case .right:
                    delta = -value.translation.width
                    predictedDelta = -value.predictedEndTranslation.width
                }

                let shouldExpand: Bool
                if !isExpanded {
                    shouldExpand = (delta > 60) || (predictedDelta > 60)
                } else {
                    shouldExpand = !((-delta > 60) || (-predictedDelta > 60))
                }

                if shouldExpand != isExpanded {
                    triggerLightHaptic()
                    if shouldExpand {
                        expandedScrollId = currentPhysicalPage
                    }
                }
                withAnimation(expandSpring) {
                    isExpanded = shouldExpand
                    dragOffset = 0
                    isDraggingHandle = false
                    didCrossThresholdInDrag = false
                }
            }
    }

    // MARK: - Smart Sticky Edge (Collapsed Only)

    private func computedStickySide(
        viewportSpan: CGFloat,
        leadingLimit: CGFloat,
        trailingLimit: CGFloat
    ) -> CurrentThumbPinEdge {
        guard !isExpanded, viewportSpan > 20 else { return .none }

        if visibleThumbIndices.contains(currentPhysicalPage), currentThumbFrame != .zero {
            let coord = (dockPosition == .bottom) ? currentThumbFrame.minX : currentThumbFrame.minY
            if coord <= leadingLimit {
                return .leading
            }
            if coord >= trailingLimit {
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
    private func pageNumberBadge(physIdx: Int, isCurrent: Bool, isExpanded: Bool) -> some View {
        if isCurrent && isExpanded {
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
                .frame(height: isExpanded ? 20 : 18)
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

struct ComicThumbCell: View {
    let engine: ComicImageEngine
    let physicalIndex: Int
    let isCurrent: Bool
    var cellSize: CGSize = CGSize(width: 82, height: 122)
    var showCurrentBorder: Bool = false
    var prominentShadow: Bool = false
    @State private var thumb: UIImage?

    var body: some View {
        let displayedThumb = thumb ?? engine.cachedThumbnail(physicalIndex: physicalIndex)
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
                if thumb == nil {
                    if let cached = engine.cachedThumbnail(physicalIndex: physicalIndex) {
                        thumb = cached
                    } else {
                        let loaded = await engine.loadThumbnail(physicalIndex: physicalIndex)
                        guard !Task.isCancelled else { return }
                        thumb = loaded
                    }
                }
            }
    }
}

private extension View {
    @ViewBuilder
    func panelsLiquidGlassSurface(in shape: UnevenRoundedRectangle) -> some View {
        let base = self
            .background {
                shape.fill(.ultraThinMaterial).opacity(0.48)
            }
            .overlay(
                shape.stroke(Color.white.opacity(0.28), lineWidth: 0.6)
            )

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            base
                .glassEffect(.clear, in: shape)
                .clipShape(shape)
                .contentShape(shape)
        } else {
            base
                .clipShape(shape)
                .contentShape(shape)
        }
        #else
        base
            .clipShape(shape)
            .contentShape(shape)
        #endif
    }
}
