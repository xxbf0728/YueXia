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
    @State private var currentThumbFrame: CGRect = .zero
    @State private var visibleThumbIndices: Set<Int> = []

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
        max(bottomCollapsedHeight, min(safeContainerHeight - 16, safeContainerHeight * 0.82))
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
        .onChange(of: isExpanded) { _, _ in
            currentThumbFrame = .zero
            visibleThumbIndices.removeAll()
        }
    }

    private func resetTrackingState() {
        dragOffset = 0
        isDraggingHandle = false
        currentThumbFrame = .zero
        visibleThumbIndices.removeAll()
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
            let pinEdge = computedPinEdge(viewportSize: stripGeo.size)

            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .bottom, spacing: 10) {
                            ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                                let isCurrent = currentPhysicalPage == physIdx
                                let cellSize = isCurrent ? CGSize(width: 90, height: 134) : CGSize(width: 82, height: 122)
                                Button {
                                    triggerLightHaptic()
                                    jumpToPhysicalPage(physIdx)
                                } label: {
                                    VStack(spacing: 6) {
                                        ComicThumbCell(
                                            engine: engine,
                                            physicalIndex: physIdx,
                                            isCurrent: isCurrent,
                                            cellSize: cellSize
                                        )
                                        .matchedGeometryEffect(id: "thumb_\(physIdx)", in: thumbNS)

                                        pageNumberBadge(physIdx: physIdx, isCurrent: isCurrent)
                                    }
                                }
                                .buttonStyle(.plain)
                                .id(physIdx)
                                .onAppear {
                                    visibleThumbIndices.insert(physIdx)
                                }
                                .onDisappear {
                                    visibleThumbIndices.remove(physIdx)
                                }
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
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                    }
                    .coordinateSpace(name: "dockViewport")
                    .onPreferenceChange(CurrentThumbFrameKey.self) { newFrame in
                        if abs(newFrame.minX - currentThumbFrame.minX) > 1 ||
                            abs(newFrame.maxX - currentThumbFrame.maxX) > 1 {
                            currentThumbFrame = newFrame
                        }
                    }
                    .onAppear {
                        proxy.scrollTo(currentPhysicalPage, anchor: .center)
                    }
                    .onChange(of: currentPhysicalPage) { _, newPhys in
                        currentThumbFrame = .zero
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo(newPhys, anchor: .center)
                        }
                    }

                    if pinEdge != .none {
                        HStack(spacing: 0) {
                            if pinEdge == .trailing {
                                Spacer(minLength: 0)
                            }

                            edgePreviewButton(
                                engine: engine,
                                pinEdge: pinEdge,
                                horizontalMode: true
                            ) {
                                triggerLightHaptic()
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                    proxy.scrollTo(currentPhysicalPage, anchor: .center)
                                }
                            }

                            if pinEdge == .leading {
                                Spacer(minLength: 0)
                            }
                        }
                        .padding(.bottom, 30)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: pinEdge)
            }
        }
    }

    private func bottomExpandedGrid(engine: ComicImageEngine) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
                    spacing: 12
                ) {
                    ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                        let isCurrent = currentPhysicalPage == physIdx
                        Button {
                            triggerLightHaptic()
                            jumpToPhysicalPage(physIdx)
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                isExpanded = false
                                dragOffset = 0
                                isDraggingHandle = false
                            }
                        } label: {
                            VStack(spacing: 5) {
                                ComicThumbCell(
                                    engine: engine,
                                    physicalIndex: physIdx,
                                    isCurrent: isCurrent,
                                    aspectFitGrid: true
                                )
                                .matchedGeometryEffect(id: "thumb_\(physIdx)", in: thumbNS)

                                pageNumberBadge(physIdx: physIdx, isCurrent: isCurrent)
                            }
                        }
                        .buttonStyle(.plain)
                        .id(physIdx)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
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
                proxy.scrollTo(currentPhysicalPage, anchor: .center)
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
            let pinEdge = computedPinEdge(viewportSize: colGeo.size)
            let leadingPad: CGFloat = isRight ? 24 : 14
            let trailingPad: CGFloat = isRight ? 14 : 24

            ScrollViewReader { proxy in
                ZStack {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 14) {
                            ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                                let isCurrent = currentPhysicalPage == physIdx
                                let cellSize = isCurrent ? CGSize(width: 106, height: 156) : CGSize(width: 98, height: 144)
                                Button {
                                    triggerLightHaptic()
                                    jumpToPhysicalPage(physIdx)
                                } label: {
                                    VStack(spacing: 5) {
                                        ComicThumbCell(
                                            engine: engine,
                                            physicalIndex: physIdx,
                                            isCurrent: isCurrent,
                                            cellSize: cellSize
                                        )
                                        .matchedGeometryEffect(id: "thumb_\(physIdx)", in: thumbNS)

                                        pageNumberBadge(physIdx: physIdx, isCurrent: isCurrent)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                                .id(physIdx)
                                .onAppear {
                                    visibleThumbIndices.insert(physIdx)
                                }
                                .onDisappear {
                                    visibleThumbIndices.remove(physIdx)
                                }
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
                            }
                        }
                        .padding(.leading, leadingPad)
                        .padding(.trailing, trailingPad)
                        .padding(.vertical, 12)
                    }
                    .coordinateSpace(name: "dockViewport")
                    .onPreferenceChange(CurrentThumbFrameKey.self) { newFrame in
                        if abs(newFrame.minY - currentThumbFrame.minY) > 1 ||
                            abs(newFrame.maxY - currentThumbFrame.maxY) > 1 {
                            currentThumbFrame = newFrame
                        }
                    }
                    .onAppear {
                        proxy.scrollTo(currentPhysicalPage, anchor: .center)
                    }
                    .onChange(of: currentPhysicalPage) { _, newPhys in
                        currentThumbFrame = .zero
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo(newPhys, anchor: .center)
                        }
                    }

                    if pinEdge != .none {
                        VStack(spacing: 0) {
                            if pinEdge == .trailing {
                                Spacer(minLength: 0)
                            }

                            edgePreviewButton(
                                engine: engine,
                                pinEdge: pinEdge,
                                horizontalMode: false
                            ) {
                                triggerLightHaptic()
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                    proxy.scrollTo(currentPhysicalPage, anchor: .center)
                                }
                            }
                            .padding(.leading, leadingPad)
                            .padding(.trailing, trailingPad)

                            if pinEdge == .leading {
                                Spacer(minLength: 0)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: pinEdge)
            }
        }
    }

    private func sideExpandedGrid(engine: ComicImageEngine, isRight: Bool) -> some View {
        let leadingPad: CGFloat = isRight ? 28 : 14
        let trailingPad: CGFloat = isRight ? 14 : 28

        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
                    spacing: 14
                ) {
                    ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                        let isCurrent = currentPhysicalPage == physIdx
                        Button {
                            triggerLightHaptic()
                            jumpToPhysicalPage(physIdx)
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                isExpanded = false
                                dragOffset = 0
                                isDraggingHandle = false
                            }
                        } label: {
                            VStack(spacing: 5) {
                                ComicThumbCell(
                                    engine: engine,
                                    physicalIndex: physIdx,
                                    isCurrent: isCurrent,
                                    aspectFitGrid: true
                                )
                                .matchedGeometryEffect(id: "thumb_\(physIdx)", in: thumbNS)

                                pageNumberBadge(physIdx: physIdx, isCurrent: isCurrent)
                            }
                        }
                        .buttonStyle(.plain)
                        .id(physIdx)
                    }
                }
                .padding(.leading, leadingPad)
                .padding(.trailing, trailingPad)
                .padding(.vertical, 12)
            }
            .onAppear {
                proxy.scrollTo(currentPhysicalPage, anchor: .center)
            }
        }
    }

    // MARK: - Handle Drag Gesture (Never Attached to ScrollView)

    private func handleDragGesture(for position: ComicDockPosition) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                let distance = hypot(value.translation.width, value.translation.height)
                guard isDraggingHandle || distance > 4 else { return }
                isDraggingHandle = true
                switch position {
                case .bottom:
                    dragOffset = value.translation.height
                case .left, .right:
                    dragOffset = value.translation.width
                }
            }
            .onEnded { value in
                let distance = hypot(value.translation.width, value.translation.height)
                if !isDraggingHandle && distance <= 6 {
                    triggerLightHaptic()
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        isExpanded.toggle()
                        dragOffset = 0
                        isDraggingHandle = false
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
                }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    isExpanded = shouldExpand
                    dragOffset = 0
                    isDraggingHandle = false
                }
            }
    }

    // MARK: - Smart Edge Preview Strip (Collapsed Only)

    private func computedPinEdge(viewportSize: CGSize) -> CurrentThumbPinEdge {
        guard !isExpanded else { return .none }
        let span = (dockPosition == .bottom) ? viewportSize.width : viewportSize.height
        guard span > 20 else { return .none }

        if visibleThumbIndices.contains(currentPhysicalPage), currentThumbFrame != .zero {
            if dockPosition == .bottom {
                if currentThumbFrame.maxX < 8 {
                    return .leading
                }
                if currentThumbFrame.minX > viewportSize.width - 8 {
                    return .trailing
                }
                return .none
            } else {
                if currentThumbFrame.maxY < 8 {
                    return .leading
                }
                if currentThumbFrame.minY > viewportSize.height - 8 {
                    return .trailing
                }
                return .none
            }
        } else if !visibleThumbIndices.contains(currentPhysicalPage) {
            if let minVis = visibleThumbIndices.min(), currentPhysicalPage < minVis {
                return .leading
            }
            if let maxVis = visibleThumbIndices.max(), currentPhysicalPage > maxVis {
                return .trailing
            }
        }
        return .none
    }

    private func edgePreviewButton(
        engine: ComicImageEngine,
        pinEdge: CurrentThumbPinEdge,
        horizontalMode: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let isLeading = (pinEdge == .leading)
        let edgeShape: UnevenRoundedRectangle
        if horizontalMode {
            edgeShape = UnevenRoundedRectangle(
                topLeadingRadius: isLeading ? 0 : 8,
                bottomLeadingRadius: isLeading ? 0 : 8,
                bottomTrailingRadius: isLeading ? 8 : 0,
                topTrailingRadius: isLeading ? 8 : 0,
                style: .continuous
            )
        } else {
            edgeShape = UnevenRoundedRectangle(
                topLeadingRadius: isLeading ? 0 : 8,
                bottomLeadingRadius: isLeading ? 8 : 0,
                bottomTrailingRadius: isLeading ? 8 : 0,
                topTrailingRadius: isLeading ? 0 : 8,
                style: .continuous
            )
        }

        let previewSize = horizontalMode ? CGSize(width: 38, height: 134) : CGSize(width: 106, height: 38)
        let shadowX: CGFloat = horizontalMode ? (isLeading ? 3 : -3) : 0
        let shadowY: CGFloat = horizontalMode ? 2 : (isLeading ? 3 : -3)

        return Button(action: action) {
            EdgePeekThumb(
                engine: engine,
                physicalIndex: currentPhysicalPage,
                edgeShape: edgeShape
            )
            .frame(width: previewSize.width, height: previewSize.height)
            .shadow(color: .black.opacity(0.45), radius: 8, x: shadowX, y: shadowY)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    @ViewBuilder
    private func pageNumberBadge(physIdx: Int, isCurrent: Bool) -> some View {
        if isCurrent {
            Text("\(physIdx + 1)")
                .font(.system(size: 11, weight: .bold))
                .monospacedDigit()
                .minimumScaleFactor(0.75)
                .lineLimit(1)
                .foregroundStyle(.black)
                .frame(width: 20, height: 20)
                .background(Color.white, in: Circle())
        } else {
            Text("\(physIdx + 1)")
                .font(.system(size: 11, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(height: 20)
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
    var aspectFitGrid: Bool = false
    @State private var thumb: UIImage?

    var body: some View {
        let displayedThumb = thumb ?? engine.cachedThumbnail(physicalIndex: physicalIndex)
        let cardShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        Group {
            if aspectFitGrid {
                Color.white.opacity(0.10)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        if let displayedThumb {
                            Image(uiImage: displayedThumb)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                    .clipped()
            } else {
                Color.white.opacity(0.12)
                    .frame(width: cellSize.width, height: cellSize.height)
                    .overlay {
                        if let displayedThumb {
                            Image(uiImage: displayedThumb)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                    .clipped()
            }
        }
        .clipShape(cardShape)
        .overlay(
            cardShape.stroke(
                isCurrent ? Color.white : Color.white.opacity(0.14),
                lineWidth: isCurrent ? 1.5 : 0.5
            )
        )
        .shadow(color: .black.opacity(0.32), radius: 4, x: 0, y: 2)
        .task(id: physicalIndex) {
            if thumb == nil {
                if let cached = engine.cachedThumbnail(physicalIndex: physicalIndex) {
                    thumb = cached
                } else {
                    thumb = await engine.loadThumbnail(physicalIndex: physicalIndex)
                }
            }
        }
    }
}

private struct EdgePeekThumb: View {
    let engine: ComicImageEngine
    let physicalIndex: Int
    let edgeShape: UnevenRoundedRectangle
    @State private var thumb: UIImage?

    var body: some View {
        let displayedThumb = thumb ?? engine.cachedThumbnail(physicalIndex: physicalIndex)

        Color.white.opacity(0.16)
            .overlay {
                if let displayedThumb {
                    Image(uiImage: displayedThumb)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipShape(edgeShape)
            .overlay(
                edgeShape.stroke(Color.white.opacity(0.90), lineWidth: 1.5)
            )
            .task(id: physicalIndex) {
                if thumb == nil {
                    if let cached = engine.cachedThumbnail(physicalIndex: physicalIndex) {
                        thumb = cached
                    } else {
                        thumb = await engine.loadThumbnail(physicalIndex: physicalIndex)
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
