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
    let readingStartDate: Date
    let showReadingTimer: Bool
    var hapticsEnabled: Bool = true
    let containerHeight: CGFloat
    let onSelectVirtualPage: (Int) -> Void

    @Namespace private var thumbNamespace

    @State private var dragDelta: CGFloat = 0
    @State private var dragStartHeight: CGFloat? = nil
    @State private var isScrubbing: Bool = false
    @State private var lastScrubbedIndex: Int = -1
    @State private var currentThumbFrame: CGRect = .zero
    @State private var visibleThumbIndices: Set<Int> = []

    private let grabberHeight: CGFloat = 26
    private let collapsedThumbnailAreaHeight: CGFloat = 124

    private var expandedThumbnailAreaHeight: CGFloat {
        max(360, min(containerHeight * 0.80, containerHeight - 168))
    }

    private var gridThumbHeight: CGFloat {
        max(108, min(168, floor((expandedThumbnailAreaHeight - 102) / 3)))
    }

    private var currentBaseThumbnailHeight: CGFloat {
        isExpanded ? expandedThumbnailAreaHeight : collapsedThumbnailAreaHeight
    }

    private var liveThumbnailAreaHeight: CGFloat {
        let base = dragStartHeight ?? currentBaseThumbnailHeight
        // Dragging up gives negative translation.height, increasing height
        let raw = base - dragDelta
        if raw < collapsedThumbnailAreaHeight {
            return collapsedThumbnailAreaHeight - (collapsedThumbnailAreaHeight - raw) * 0.18
        } else if raw > expandedThumbnailAreaHeight {
            return expandedThumbnailAreaHeight + (raw - expandedThumbnailAreaHeight) * 0.18
        }
        return raw
    }

    private var expansionProgress: CGFloat {
        let span = max(1, expandedThumbnailAreaHeight - collapsedThumbnailAreaHeight)
        return max(0, min(1, (liveThumbnailAreaHeight - collapsedThumbnailAreaHeight) / span))
    }

    private var currentVirtualPage: VirtualComicPage? {
        guard currentVirtualIndex >= 0 && currentVirtualIndex < virtualPages.count else { return nil }
        return virtualPages[currentVirtualIndex]
    }

    private var currentPhysicalPage: Int {
        currentVirtualPage?.physicalPageIndex ?? 0
    }

    private var physicalCount: Int {
        max(1, engine?.physicalPageCount ?? virtualPages.count)
    }

    private var dockShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 28,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 28,
            style: .continuous
        )
    }

    var body: some View {
        Group {
            if dockPosition == .right {
                rightDockLayout
            } else {
                bottomDockLayout
            }
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Bottom Mode Layout

    private var bottomDockLayout: some View {
        VStack(spacing: 0) {
            if let engine, engine.physicalPageCount > 0 {
                grabberHeader

                Group {
                    if isExpanded {
                        expandedGrid(engine: engine)
                    } else {
                        collapsedStrip(engine: engine)
                    }
                }
                .frame(height: liveThumbnailAreaHeight, alignment: .top)
                .clipped()
            }

            bottomFooterContent
                .background(
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.18), .black.opacity(0.30)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .bottom)
                )
        }
        .frame(maxWidth: .infinity)
        .background {
            Rectangle()
                .fill(.clear)
                .panelsFrostedGlassSurface(in: dockShape)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: - Right Mode Layout

    private var rightDockLayout: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)

            if let engine, engine.physicalPageCount > 0 {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    rightVerticalDock(engine: engine)
                        .padding(.trailing, 8)
                }
            }

            bottomFooterContent
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.18), .black.opacity(0.30)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .bottom)
                )
                .background {
                    Rectangle()
                        .fill(.clear)
                        .panelsFrostedGlassSurface(in: dockShape)
                        .ignoresSafeArea(edges: .bottom)
                }
        }
    }

    private func rightVerticalDock(engine: ComicImageEngine) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 12) {
                    ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                        let isCurrent = currentPhysicalPage == physIdx
                        Button {
                            triggerLightHaptic()
                            jumpToPhysicalPage(physIdx)
                        } label: {
                            VStack(spacing: 4) {
                                ComicThumbCell(
                                    engine: engine,
                                    physicalIndex: physIdx,
                                    isCurrent: isCurrent,
                                    cellSize: isCurrent ? CGSize(width: 60, height: 86) : CGSize(width: 50, height: 72)
                                )

                                if isCurrent {
                                    Text("\(physIdx + 1)")
                                        .font(.system(size: 11, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 7)
                                        .frame(height: 18)
                                        .background(Color.white, in: Capsule())
                                } else {
                                    Text("\(physIdx + 1)")
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(.white.opacity(0.76))
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .id(physIdx)
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 10)
            }
            .onAppear {
                proxy.scrollTo(currentPhysicalPage, anchor: .center)
            }
            .onChange(of: currentPhysicalPage) { _, newPhys in
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo(newPhys, anchor: .center)
                }
            }
        }
        .frame(width: 86)
        .frame(maxHeight: max(220, min(containerHeight * 0.62, containerHeight - 170)))
        .panelsFrostedGlassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Grabber Handle (Single DragGesture distinguishing Tap vs Drag)

    private var grabberHeader: some View {
        Capsule()
            .fill(Color.white.opacity(0.68))
            .frame(width: 36, height: 4.5)
            .frame(maxWidth: .infinity)
            .frame(height: grabberHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        let distance = hypot(value.translation.width, value.translation.height)
                        guard distance > 6 else { return }
                        if dragStartHeight == nil {
                            dragStartHeight = currentBaseThumbnailHeight
                        }
                        dragDelta = value.translation.height
                    }
                    .onEnded { value in
                        let distance = hypot(value.translation.width, value.translation.height)
                        if distance <= 6 && dragStartHeight == nil {
                            triggerLightHaptic()
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
                                isExpanded.toggle()
                                dragDelta = 0
                                dragStartHeight = nil
                            }
                        } else {
                            let base = dragStartHeight ?? currentBaseThumbnailHeight
                            let shouldExpand = resolveExpandedStateOnEnd(
                                baseHeight: base,
                                translationY: value.translation.height,
                                predictedTranslationY: value.predictedEndTranslation.height
                            )
                            if shouldExpand != isExpanded {
                                triggerLightHaptic()
                            }
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
                                isExpanded = shouldExpand
                                dragDelta = 0
                                dragStartHeight = nil
                            }
                        }
                    }
            )
    }

    // MARK: - Collapsed Strip with Edge-Pinning

    private func collapsedStrip(engine: ComicImageEngine) -> some View {
        GeometryReader { stripGeo in
            let stripWidth = stripGeo.size.width
            let pinEdge = computedPinEdge(stripWidth: stripWidth)

            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .bottom, spacing: 10) {
                            ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                                let isCurrent = currentPhysicalPage == physIdx
                                Button {
                                    jumpToPhysicalPage(physIdx)
                                } label: {
                                    VStack(spacing: 6) {
                                        ComicThumbCell(
                                            engine: engine,
                                            physicalIndex: physIdx,
                                            isCurrent: isCurrent,
                                            cellSize: isCurrent ? CGSize(width: 60, height: 86) : CGSize(width: 50, height: 72)
                                        )
                                        .matchedGeometryEffect(id: physIdx, in: thumbNamespace)

                                        Text("\(physIdx + 1)")
                                            .font(.system(size: 11, weight: isCurrent ? .bold : .regular))
                                            .monospacedDigit()
                                            .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.72))
                                            .frame(height: 16)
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
                                                value: itemGeo.frame(in: .named("collapsedStripSpace"))
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                    }
                    .coordinateSpace(name: "collapsedStripSpace")
                    .onPreferenceChange(CurrentThumbFrameKey.self) { newFrame in
                        if abs(newFrame.minX - currentThumbFrame.minX) > 1 ||
                            abs(newFrame.width - currentThumbFrame.width) > 1 {
                            currentThumbFrame = newFrame
                        }
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12, coordinateSpace: .global)
                            .onChanged { value in
                                guard !isExpanded else { return }
                                let t = value.translation
                                if dragStartHeight != nil || (abs(t.height) > abs(t.width) * 1.35 && t.height < 0) {
                                    if dragStartHeight == nil {
                                        dragStartHeight = collapsedThumbnailAreaHeight
                                    }
                                    dragDelta = t.height
                                }
                            }
                            .onEnded { value in
                                guard dragStartHeight != nil || dragDelta != 0 else { return }
                                let base = dragStartHeight ?? collapsedThumbnailAreaHeight
                                let shouldExpand = resolveExpandedStateOnEnd(
                                    baseHeight: base,
                                    translationY: value.translation.height,
                                    predictedTranslationY: value.predictedEndTranslation.height
                                )
                                if shouldExpand != isExpanded {
                                    triggerLightHaptic()
                                }
                                withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
                                    isExpanded = shouldExpand
                                    dragDelta = 0
                                    dragStartHeight = nil
                                }
                            }
                    )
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
                        HStack {
                            if pinEdge == .trailing {
                                Spacer(minLength: 0)
                            }

                            edgePinnedCurrentThumbButton(engine: engine) {
                                triggerLightHaptic()
                                jumpToPhysicalPage(currentPhysicalPage)
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                    proxy.scrollTo(currentPhysicalPage, anchor: .center)
                                }
                            }

                            if pinEdge == .leading {
                                Spacer(minLength: 0)
                            }
                        }
                        .padding(pinEdge == .leading ? .leading : .trailing, 10)
                        .padding(.bottom, 6)
                        .frame(maxWidth: .infinity, alignment: .bottom)
                        .transition(.scale(scale: 0.86).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.82), value: pinEdge)
            }
        }
    }

    private func computedPinEdge(stripWidth: CGFloat) -> CurrentThumbPinEdge {
        guard stripWidth > 20 else { return .none }
        if visibleThumbIndices.contains(currentPhysicalPage), currentThumbFrame.width > 0 {
            if currentThumbFrame.minX < 10 {
                return .leading
            }
            if currentThumbFrame.maxX > stripWidth - 10 {
                return .trailing
            }
            return .none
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

    private func edgePinnedCurrentThumbButton(
        engine: ComicImageEngine,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ComicThumbCell(
                    engine: engine,
                    physicalIndex: currentPhysicalPage,
                    isCurrent: true,
                    cellSize: CGSize(width: 64, height: 92)
                )
                .shadow(color: .black.opacity(0.55), radius: 12, x: 0, y: 4)

                Text("\(currentPhysicalPage + 1)")
                    .font(.system(size: 11, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .frame(height: 17)
                    .background(Color.white, in: Capsule())
                    .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Expanded 3-Column Grid

    private func expandedGrid(engine: ComicImageEngine) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                    spacing: 10
                ) {
                    ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                        let isCurrent = currentPhysicalPage == physIdx
                        Button {
                            jumpToPhysicalPage(physIdx)
                            triggerLightHaptic()
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
                                isExpanded = false
                                dragDelta = 0
                                dragStartHeight = nil
                            }
                        } label: {
                            VStack(spacing: 4) {
                                ComicGridThumbCell(
                                    engine: engine,
                                    physicalIndex: physIdx,
                                    isCurrent: isCurrent,
                                    thumbHeight: gridThumbHeight
                                )
                                .matchedGeometryEffect(id: physIdx, in: thumbNamespace)

                                if isCurrent {
                                    Text("\(physIdx + 1)")
                                        .font(.system(size: 11, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(.black)
                                        .frame(width: 20, height: 18)
                                        .background(Color.white, in: Circle())
                                } else {
                                    Text("\(physIdx + 1)")
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(.white.opacity(0.72))
                                        .frame(height: 18)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .id(physIdx)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 14)
            }
            .mask(
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 16)
                }
            )
            .onAppear {
                proxy.scrollTo(currentPhysicalPage, anchor: .center)
            }
        }
    }

    // MARK: - Unified Footer Scrubber & Status Row

    private var bottomFooterContent: some View {
        VStack(spacing: 6) {
            slimProgressScrubber
                .padding(.horizontal, 16)

            HStack {
                if showReadingTimer {
                    ComicTimerLabel(startDate: readingStartDate)
                }
                Spacer()
                let halfSuffix = currentVirtualPage?.half.badgeText.map { " · \($0)" } ?? ""
                Text("页码：\(currentPhysicalPage + 1) of \(physicalCount)\(halfSuffix)")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))
            }
            .padding(.horizontal, 18)
        }
        .padding(.top, 2)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }

    private var slimProgressScrubber: some View {
        let total = max(1, virtualPages.count)
        let denominator = max(1, total - 1)
        let ratio = total <= 1 ? 1.0 : CGFloat(currentVirtualIndex) / CGFloat(denominator)

        return GeometryReader { geo in
            let width = max(1, geo.size.width)
            let fillWidth = max(6, min(width, width * ratio))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(height: isScrubbing ? 6 : 4)

                Capsule()
                    .fill(Color.white)
                    .frame(width: fillWidth, height: isScrubbing ? 6 : 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isScrubbing {
                            withAnimation(.easeOut(duration: 0.12)) {
                                isScrubbing = true
                            }
                            lastScrubbedIndex = currentVirtualIndex
                        }
                        let progress = max(0, min(1, value.location.x / width))
                        let targetIdx = total <= 1 ? 0 : Int(round(progress * CGFloat(denominator)))
                        if targetIdx != lastScrubbedIndex {
                            lastScrubbedIndex = targetIdx
                            UISelectionFeedbackGenerator().selectionChanged()
                            onSelectVirtualPage(targetIdx)
                        }
                    }
                    .onEnded { _ in
                        withAnimation(.easeOut(duration: 0.16)) {
                            isScrubbing = false
                        }
                        lastScrubbedIndex = -1
                    }
            )
        }
        .frame(height: 26)
    }

    // MARK: - Helpers

    private func jumpToPhysicalPage(_ physIdx: Int) {
        if let targetIdx = virtualPages.firstIndex(where: { $0.physicalPageIndex == physIdx }) {
            onSelectVirtualPage(targetIdx)
        }
    }

    private func resolveExpandedStateOnEnd(
        baseHeight: CGFloat,
        translationY: CGFloat,
        predictedTranslationY: CGFloat
    ) -> Bool {
        let span = max(1, expandedThumbnailAreaHeight - collapsedThumbnailAreaHeight)
        let currentProgress = ((baseHeight - translationY) - collapsedThumbnailAreaHeight) / span
        let predictedProgress = ((baseHeight - predictedTranslationY) - collapsedThumbnailAreaHeight) / span
        if !isExpanded {
            return currentProgress > 0.45 || predictedProgress > 0.55
        } else {
            return !(currentProgress < 0.25 || predictedProgress < 0.25)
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
    var cellSize: CGSize = CGSize(width: 50, height: 72)
    @State private var thumb: UIImage?

    var body: some View {
        let displayedThumb = thumb ?? engine.cachedThumbnail(physicalIndex: physicalIndex)

        Group {
            if let displayedThumb {
                Image(uiImage: displayedThumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: cellSize.width, height: cellSize.height)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: cellSize.width, height: cellSize.height)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isCurrent ? Color.white : Color.white.opacity(0.24), lineWidth: isCurrent ? 2.5 : 1)
        )
        .shadow(color: isCurrent ? Color.white.opacity(0.20) : .clear, radius: 4, y: 1)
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

private struct ComicTimerLabel: View {
    let startDate: Date

    var body: some View {
        TimelineView(.periodic(from: startDate, by: 1)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince(startDate)))
            let m = elapsed / 60
            let s = elapsed % 60
            Text(String(format: "阅读时间: %02d:%02d", m, s))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.84))
        }
    }
}

private struct ComicGridThumbCell: View {
    let engine: ComicImageEngine
    let physicalIndex: Int
    let isCurrent: Bool
    let thumbHeight: CGFloat
    @State private var thumb: UIImage?

    var body: some View {
        let displayedThumb = thumb ?? engine.cachedThumbnail(physicalIndex: physicalIndex)

        Color.white.opacity(0.12)
            .frame(maxWidth: .infinity)
            .frame(height: thumbHeight)
            .overlay {
                if let displayedThumb {
                    Image(uiImage: displayedThumb)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isCurrent ? Color.white : Color.white.opacity(0.22), lineWidth: isCurrent ? 2.5 : 1)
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
    func panelsFrostedGlassSurface<S: Shape>(in shape: S) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
                .background {
                    shape.fill(Color.black.opacity(0.32))
                }
                .glassEffect(.regular.tint(.black.opacity(0.28)), in: shape)
        } else {
            self
                .background {
                    ZStack {
                        shape.fill(.regularMaterial)
                        shape.fill(Color.black.opacity(0.36))
                    }
                }
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [.white.opacity(0.24), .white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.6
                    )
                )
        }
        #else
        self
            .background {
                ZStack {
                    shape.fill(.regularMaterial)
                    shape.fill(Color.black.opacity(0.36))
                }
            }
            .overlay(
                shape.stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.24), .white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.6
                )
            )
        #endif
    }
}
