import SwiftUI
import UIKit

struct PanelsThumbnailDock: View {
    let engine: ComicImageEngine?
    let virtualPages: [VirtualComicPage]
    let currentVirtualIndex: Int
    @Binding var isExpanded: Bool
    var dockPosition: ComicDockPosition = .bottom
    let formattedTimer: String
    let showReadingTimer: Bool
    let containerHeight: CGFloat
    let onSelectVirtualPage: (Int) -> Void

    @State private var dragDelta: CGFloat = 0
    @State private var isScrubbing: Bool = false
    @State private var lastScrubbedIndex: Int = -1

    private let collapsedHeight: CGFloat = 148

    private var expandedHeight: CGFloat {
        max(320, min(containerHeight * 0.64, containerHeight - 200))
    }

    private var liveHeight: CGFloat {
        let base = isExpanded ? expandedHeight : collapsedHeight
        // Dragging up gives negative translation.height, increasing height
        let raw = base - dragDelta
        if raw < collapsedHeight {
            return collapsedHeight - (collapsedHeight - raw) * 0.18
        } else if raw > expandedHeight {
            return expandedHeight + (raw - expandedHeight) * 0.18
        }
        return raw
    }

    private var expansionProgress: CGFloat {
        let span = max(1, expandedHeight - collapsedHeight)
        return max(0, min(1, (liveHeight - collapsedHeight) / span))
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
        let t = expansionProgress
        let collapsedOpacity = max(0.0, min(1.0, 1.0 - t * 2.2))
        let expandedOpacity = max(0.0, min(1.0, (t - 0.22) / 0.78))

        return VStack(spacing: 0) {
            // Layer 1: Stretchable Liquid Glass Thumbnail Card
            if let engine, engine.physicalPageCount > 0 {
                VStack(spacing: 0) {
                    grabberHeader

                    ZStack(alignment: .top) {
                        // Single-Row Horizontal Thumbnail Strip
                        collapsedStrip(engine: engine)
                            .opacity(collapsedOpacity)
                            .scaleEffect(1.0 - t * 0.04, anchor: .top)
                            .allowsHitTesting(t < 0.35)

                        // Expanded 3-Column Thumbnail Grid (kept alive once t > 0.04 for seamless morph)
                        if isExpanded || t > 0.04 {
                            expandedGrid(engine: engine)
                                .opacity(expandedOpacity)
                                .scaleEffect(0.96 + t * 0.04, anchor: .top)
                                .allowsHitTesting(t >= 0.35)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .frame(height: liveHeight, alignment: .top)
                .clipped()
                .liquidGlassDarkCard(cornerRadius: 24)
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }

            // Layer 2: Bottom Pure-Dark Footer Bar extending into Bottom Safe Area
            bottomFooterBar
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

            bottomFooterBar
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
                                        .foregroundStyle(.white.opacity(0.68))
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
                DispatchQueue.main.async {
                    proxy.scrollTo(currentPhysicalPage, anchor: .center)
                }
            }
            .onChange(of: currentPhysicalPage) { _, newPhys in
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo(newPhys, anchor: .center)
                }
            }
        }
        .frame(width: 86)
        .frame(maxHeight: max(220, min(containerHeight * 0.62, containerHeight - 170)))
        .liquidGlassDarkCard(cornerRadius: 22)
    }

    // MARK: - Grabber Handle (Single DragGesture distinguishing Tap vs Drag)

    private var grabberHeader: some View {
        Capsule()
            .fill(Color.white.opacity(0.65))
            .frame(width: 38, height: 4.5)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        let distance = hypot(value.translation.width, value.translation.height)
                        if distance > 6 {
                            dragDelta = value.translation.height
                        }
                    }
                    .onEnded { value in
                        let distance = hypot(value.translation.width, value.translation.height)
                        if distance <= 6 {
                            triggerLightHaptic()
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                                isExpanded.toggle()
                                dragDelta = 0
                            }
                        } else {
                            let base = isExpanded ? expandedHeight : collapsedHeight
                            let predictedHeight = base - value.predictedEndTranslation.height
                            let threshold = (collapsedHeight + expandedHeight) * 0.45
                            let shouldExpand = predictedHeight > threshold
                            if shouldExpand != isExpanded {
                                triggerLightHaptic()
                            }
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                                isExpanded = shouldExpand
                                dragDelta = 0
                            }
                        }
                    }
            )
    }

    // MARK: - Collapsed Strip

    private func collapsedStrip(engine: ComicImageEngine) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: 10) {
                    ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                        let isCurrent = currentPhysicalPage == physIdx
                        Button {
                            jumpToPhysicalPage(physIdx)
                        } label: {
                            VStack(spacing: 5) {
                                ComicThumbCell(
                                    engine: engine,
                                    physicalIndex: physIdx,
                                    isCurrent: isCurrent,
                                    cellSize: isCurrent ? CGSize(width: 68, height: 96) : CGSize(width: 54, height: 78)
                                )
                                Text("\(physIdx + 1)")
                                    .font(.system(size: 11, weight: isCurrent ? .bold : .regular))
                                    .monospacedDigit()
                                    .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.68))
                            }
                        }
                        .buttonStyle(.plain)
                        .id(physIdx)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .global)
                    .onChanged { value in
                        guard !isExpanded else { return }
                        let t = value.translation
                        if abs(t.height) > abs(t.width) * 1.35 && t.height < 0 {
                            dragDelta = t.height
                        }
                    }
                    .onEnded { value in
                        guard dragDelta != 0 else { return }
                        let predictedHeight = collapsedHeight - value.predictedEndTranslation.height
                        let threshold = (collapsedHeight + expandedHeight) * 0.45
                        let shouldExpand = predictedHeight > threshold
                        if shouldExpand != isExpanded {
                            triggerLightHaptic()
                        }
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                            isExpanded = shouldExpand
                            dragDelta = 0
                        }
                    }
            )
            .onAppear {
                DispatchQueue.main.async {
                    proxy.scrollTo(currentPhysicalPage, anchor: .center)
                }
            }
            .onChange(of: currentPhysicalPage) { _, newPhys in
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo(newPhys, anchor: .center)
                }
            }
        }
    }

    // MARK: - Expanded 3-Column Grid

    private func expandedGrid(engine: ComicImageEngine) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3),
                    spacing: 16
                ) {
                    ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                        let isCurrent = currentPhysicalPage == physIdx
                        Button {
                            jumpToPhysicalPage(physIdx)
                            triggerLightHaptic()
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                                isExpanded = false
                                dragDelta = 0
                            }
                        } label: {
                            VStack(spacing: 6) {
                                ComicGridThumbCell(
                                    engine: engine,
                                    physicalIndex: physIdx,
                                    isCurrent: isCurrent
                                )

                                if isCurrent {
                                    Text("\(physIdx + 1)")
                                        .font(.system(size: 11, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(.black)
                                        .frame(width: 22, height: 22)
                                        .background(Color.white, in: Circle())
                                } else {
                                    Text("\(physIdx + 1)")
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(.white.opacity(0.62))
                                        .frame(height: 22)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .id(physIdx)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 2)
                .padding(.bottom, 16)
            }
            .onAppear {
                DispatchQueue.main.async {
                    proxy.scrollTo(currentPhysicalPage, anchor: .center)
                }
            }
            .onChange(of: isExpanded) { _, expanded in
                if expanded {
                    DispatchQueue.main.async {
                        proxy.scrollTo(currentPhysicalPage, anchor: .center)
                    }
                }
            }
        }
    }

    // MARK: - Bottom Pure-Dark Footer Bar + Slim Scrubber

    private var bottomFooterBar: some View {
        VStack(spacing: 6) {
            slimProgressScrubber
                .padding(.horizontal, 14)
                .padding(.top, 4)

            HStack {
                if showReadingTimer {
                    Text("阅读时间: \(formattedTimer)")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.80))
                }
                Spacer()
                let halfSuffix = currentVirtualPage?.half.badgeText.map { " · \($0)" } ?? ""
                Text("页码：\(currentPhysicalPage + 1) of \(physicalCount)\(halfSuffix)")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.88))
            }
            .padding(.horizontal, 18)
        }
        .padding(.top, 4)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .background(
            Color.black.opacity(0.92)
                .ignoresSafeArea(edges: .bottom)
        )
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
        .frame(height: 28)
    }

    // MARK: - Helpers

    private func jumpToPhysicalPage(_ physIdx: Int) {
        if let targetIdx = virtualPages.firstIndex(where: { $0.physicalPageIndex == physIdx }) {
            onSelectVirtualPage(targetIdx)
        }
    }

    private func triggerLightHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

struct ComicThumbCell: View {
    let engine: ComicImageEngine
    let physicalIndex: Int
    let isCurrent: Bool
    var cellSize: CGSize = CGSize(width: 54, height: 78)
    @State private var thumb: UIImage?

    var body: some View {
        Group {
            if let thumb {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: cellSize.width, height: cellSize.height)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: cellSize.width, height: cellSize.height)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isCurrent ? Color.white : Color.white.opacity(0.22), lineWidth: isCurrent ? 2.5 : 1)
        )
        .shadow(color: isCurrent ? Color.white.opacity(0.18) : .clear, radius: 4, y: 1)
        .task(id: physicalIndex) {
            if thumb == nil {
                thumb = await engine.loadThumbnail(physicalIndex: physicalIndex)
            }
        }
    }
}

private struct ComicGridThumbCell: View {
    let engine: ComicImageEngine
    let physicalIndex: Int
    let isCurrent: Bool
    @State private var thumb: UIImage?

    var body: some View {
        Color.white.opacity(0.10)
            .aspectRatio(0.68, contentMode: .fit)
            .overlay {
                if let thumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isCurrent ? Color.white : Color.white.opacity(0.20), lineWidth: isCurrent ? 2.5 : 1)
            )
            .task(id: physicalIndex) {
                if thumb == nil {
                    thumb = await engine.loadThumbnail(physicalIndex: physicalIndex)
                }
            }
    }
}
