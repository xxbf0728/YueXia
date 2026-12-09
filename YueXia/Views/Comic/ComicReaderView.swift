import SwiftUI
import UIKit

struct ComicReaderView: View {
    @Environment(LibraryStore.self) private var store

    let book: BookItem
    let initialPageIndex: Int?
    let focusAnnotationId: UUID?
    let onSwitchToPDFDocument: (() -> Void)?
    let onOpenNextVolume: (BookItem) -> Void
    let onClose: () -> Void

    @State private var engine: ComicImageEngine?
    @State private var virtualPages: [VirtualComicPage] = []
    @State private var currentVirtualIndex: Int = 0
    fileprivate struct CollectionScrollTarget: Equatable {
        let token = UUID()
        let visualIndex: Int
        let animated: Bool
    }

    private struct ComicConfigSnapshot {
        let pageTransition: ComicPageTransition
        let scrollDirection: ComicScrollDirection
        let direction: ComicReadingDirection
        let lastHorizontalDirection: ComicReadingDirection
        let pageCountMode: ComicPageCountMode
        let splitDoublePage: Bool
        let fitMode: ComicFitMode
        let backgroundHex: String
        let dockPosition: ComicDockPosition
    }

    @State private var collectionNavTarget = CollectionScrollTarget(visualIndex: 0, animated: false)
    @State private var isReaderReady = false
    @State private var loadError: String?

    @State private var direction: ComicReadingDirection = .rightToLeft
    @State private var lastHorizontalDirection: ComicReadingDirection = .rightToLeft
    @State private var fitMode: ComicFitMode = .fitScreen
    @State private var autoCrop: Bool = false
    @State private var splitDoublePage: Bool = false
    @State private var pageTransition: ComicPageTransition = .paged
    @State private var scrollDirection: ComicScrollDirection = .horizontal
    @State private var pageCountMode: ComicPageCountMode = .auto
    @State private var dockPosition: ComicDockPosition = .bottom
    @State private var imageFilter: ComicImageFilter = .none

    @State private var showControls = false
    @State private var isThumbGridExpanded = false
    @State private var loupeState: (image: UIImage, normalized: CGPoint, screen: CGPoint)?

    @State private var showingConfigSheet = false
    @State private var configSnapshot: ComicConfigSnapshot?
    @State private var bookForMetadata: BookItem?

    @State private var toastMessage: String? = nil
    @State private var toastDismissTask: Task<Void, Never>? = nil

    @State private var currentIsPortrait: Bool = true
    @State private var neighborPreloadTask: Task<Void, Never>? = nil
    @State private var isScrubbingProgress: Bool = false
    @State private var lastScrubbedIndex: Int = -1

    private var currentVirtualPage: VirtualComicPage? {
        guard currentVirtualIndex >= 0 && currentVirtualIndex < virtualPages.count else { return nil }
        return virtualPages[currentVirtualIndex]
    }

    private var currentPhysicalPageIndex: Int {
        currentVirtualPage?.physicalPageIndex ?? 0
    }

    private var isCurrentPageBookmarked: Bool {
        store.annotations(for: book.id).contains {
            $0.kind == .bookmark && $0.pageIndex == currentPhysicalPageIndex
        }
    }

    private var isEffectiveRTL: Bool {
        (scrollDirection == .vertical || direction == .verticalWebtoon)
            ? (lastHorizontalDirection == .rightToLeft)
            : (direction == .rightToLeft)
    }

    private var nextVolume: BookItem? {
        store.nextVolume(after: book)
    }

    private var isLastPage: Bool {
        !virtualPages.isEmpty && currentVirtualIndex >= virtualPages.count - 1
    }

    var body: some View {
        GeometryReader { geo in
            let isPortrait = geo.size.height >= geo.size.width

            ZStack {
                ColorHexHelper.color(from: store.preferences.comicBackgroundHex)
                    .ignoresSafeArea()

                if let loadError {
                    ContentUnavailableView {
                        Label("无法打开漫画", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("返回", action: onClose)
                            .buttonStyle(.borderedProminent)
                    }
                } else if !isReaderReady || virtualPages.isEmpty {
                    ProgressView("正在解析漫画页面...")
                        .tint(.white)
                        .foregroundStyle(.white)
                } else {
                    applyImageFilter(comicCanvas(size: geo.size))

                    if let loupeState {
                        ComicLoupeView(
                            image: loupeState.image,
                            normalizedPoint: loupeState.normalized,
                            screenPoint: loupeState.screen,
                            containerSize: geo.size,
                            magnification: CGFloat(store.preferences.comicLoupeMagnification)
                        )

                        loupeMagnificationBar
                    }

                    if isLastPage, let nextVolume, !showControls, loupeState == nil {
                        VStack {
                            Spacer()
                            Button {
                                onOpenNextVolume(nextVolume)
                            } label: {
                                Label("继续阅读下一话：\(nextVolume.title)", systemImage: "arrow.right.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 11)
                                    .background(Color.accentColor, in: Capsule())
                                    .foregroundStyle(.white)
                                    .shadow(radius: 8)
                            }
                            .padding(.bottom, 34)
                        }
                    }

                    if showControls && loupeState == nil && !showingConfigSheet {
                        panelsControlsOverlay(containerSize: geo.size)
                    }

                    if let toastMessage {
                        VStack {
                            Text(toastMessage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .liquidGlassCapsule(interactive: false)
                                .padding(.top, showControls ? 64 : 20)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
            .onChange(of: isPortrait) { _, newPortrait in
                currentIsPortrait = newPortrait
                splitDoublePage = effectiveSplitDoublePage(for: pageCountMode, isPortrait: newPortrait)
                Task {
                    await rebuildVirtualPages(isPortrait: newPortrait)
                }
            }
            .task {
                currentIsPortrait = isPortrait
                await initializeReader(isPortrait: isPortrait)
            }
        }
        .statusBarHidden(!showControls)
        .keepScreenAwake(store.preferences.keepScreenAwakeWhileReading)
        .onDisappear {
            toastDismissTask?.cancel()
            neighborPreloadTask?.cancel()
            engine?.clearCaches()
        }
        .sheet(isPresented: $showingConfigSheet, onDismiss: {
            if configSnapshot != nil {
                cancelConfigSheet()
            }
        }) {
            panelsConfigSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.hidden)
                .presentationBackgroundInteraction(.enabled)
        }
        .sheet(item: $bookForMetadata) { b in
            BookMetadataEditorSheet(book: b)
        }
    }

    // MARK: - Canvas

    private var isDoubleSpreadActive: Bool {
        scrollDirection == .horizontal && (pageCountMode == .double || (pageCountMode == .auto && !currentIsPortrait))
    }

    private var spreadGroups: [[VirtualComicPage]] {
        guard !virtualPages.isEmpty else { return [] }
        if !isDoubleSpreadActive {
            return virtualPages.map { [$0] }
        }
        var groups: [[VirtualComicPage]] = []
        var idx = 0
        while idx < virtualPages.count {
            if idx + 1 < virtualPages.count {
                groups.append([virtualPages[idx], virtualPages[idx + 1]])
                idx += 2
            } else {
                groups.append([virtualPages[idx]])
                idx += 1
            }
        }
        return groups
    }

    private var activeSpreadIndex: Int {
        guard let cur = currentVirtualPage else { return 0 }
        return spreadGroups.firstIndex(where: { group in
            group.contains(where: { $0.id == cur.id })
        }) ?? 0
    }

    private func spreadGroupId(forVirtualIndex index: Int, in groups: [[VirtualComicPage]]) -> String? {
        guard virtualPages.indices.contains(index) else { return nil }
        let pageId = virtualPages[index].id
        return groups.first(where: { group in
            group.contains(where: { $0.id == pageId })
        })?.first?.id
    }

    @ViewBuilder
    private func applyImageFilter<V: View>(_ content: V) -> some View {
        switch imageFilter {
        case .none:
            content
        case .grayscale:
            content.saturation(0)
        case .highContrast:
            content.contrast(1.25)
        case .invert:
            content.colorInvert()
        case .warmPaper:
            content.colorMultiply(Color(red: 1.0, green: 0.94, blue: 0.84))
        }
    }

    @ViewBuilder
    private func comicCanvas(size: CGSize) -> some View {
        let groups = spreadGroups
        let isRTL = (scrollDirection == .horizontal && direction == .rightToLeft)
        let displayGroups = isRTL ? Array(groups.reversed()) : groups
        let selectedGroupId = groups.indices.contains(activeSpreadIndex) ? (groups[activeSpreadIndex].first?.id ?? "") : ""
        let visualIndex = displayGroups.firstIndex(where: { $0.first?.id == selectedGroupId }) ?? 0

        if displayGroups.isEmpty {
            ProgressView()
                .tint(.white)
                .frame(width: size.width, height: size.height)
        } else if pageTransition == .pageCurl {
            ComicPageCurlView(
                itemCount: displayGroups.count,
                currentIndex: visualIndex,
                navigationOrientation: scrollDirection == .vertical ? .vertical : .horizontal,
                onPageChanged: { newVisualIdx in
                    commitVisualPageChange(newVisualIdx, in: displayGroups)
                },
                pageBuilder: { visualIdx in
                    guard displayGroups.indices.contains(visualIdx) else {
                        return AnyView(Color.clear.frame(width: size.width, height: size.height))
                    }
                    let group = displayGroups[visualIdx]
                    return AnyView(
                        spreadView(for: group, size: size)
                            .background(ColorHexHelper.color(from: store.preferences.comicBackgroundHex))
                    )
                }
            )
            .id(scrollDirection)
        } else {
            ComicCollectionCanvasView(
                engine: engine,
                displayGroups: displayGroups,
                transition: pageTransition,
                scrollDirection: scrollDirection,
                fitMode: fitMode,
                autoCrop: autoCrop,
                tapZonesEnabled: store.preferences.comicTapZonesEnabled,
                isRTL: isRTL,
                navigationTarget: collectionNavTarget,
                onVisualPageChanged: { newVisualIdx in
                    commitVisualPageChange(newVisualIdx, in: displayGroups)
                },
                onTapLeftEdge: {
                    if isRTL { goNextPage() } else { goPreviousPage() }
                },
                onTapRightEdge: {
                    if isRTL { goPreviousPage() } else { goNextPage() }
                },
                onTapCenter: {
                    toggleControls()
                },
                onLoupeChanged: { img, info in
                    if let info {
                        loupeState = (img, info.0, info.1)
                    } else {
                        loupeState = nil
                    }
                }
            )
        }
    }

    @ViewBuilder
    private func spreadView(for group: [VirtualComicPage], size: CGSize) -> some View {
        if group.count == 2 {
            let ordered = (direction == .rightToLeft) ? [group[1], group[0]] : [group[0], group[1]]
            let halfSize = CGSize(width: size.width / 2, height: size.height)
            HStack(spacing: 0) {
                ForEach(ordered) { vPage in
                    pagedComicPageView(for: vPage, size: halfSize)
                        .frame(width: halfSize.width, height: halfSize.height)
                }
            }
            .frame(width: size.width, height: size.height)
        } else if let single = group.first {
            pagedComicPageView(for: single, size: size)
                .frame(width: size.width, height: size.height)
        } else {
            Color.clear
                .frame(width: size.width, height: size.height)
        }
    }

    @ViewBuilder
    private func pagedComicPageView(for vPage: VirtualComicPage, size: CGSize) -> some View {
        let isRTL = (scrollDirection == .horizontal && direction == .rightToLeft)
        ComicPageSlotView(
            engine: engine,
            vPage: vPage,
            autoCrop: autoCrop,
            fitMode: fitMode,
            tapZonesEnabled: store.preferences.comicTapZonesEnabled,
            size: size,
            onTapLeftEdge: {
                if isRTL { goNextPage() } else { goPreviousPage() }
            },
            onTapRightEdge: {
                if isRTL { goPreviousPage() } else { goNextPage() }
            },
            onTapCenter: { toggleControls() },
            onLoupeChanged: { img, info in
                if let info {
                    loupeState = (img, info.0, info.1)
                } else {
                    loupeState = nil
                }
            }
        )
    }

    // MARK: - Live Loupe Magnification Bar

    private var loupeMagnificationBar: some View {
        VStack {
            Spacer()
            VStack(spacing: 8) {
                HStack {
                    Text("放大镜倍率")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f×", store.preferences.comicLoupeMagnification))
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                }

                HStack(spacing: 8) {
                    ForEach([1.5, 2.5, 3.5, 5.0], id: \.self) { preset in
                        let isSelected = abs(store.preferences.comicLoupeMagnification - preset) < 0.15
                        Button {
                            store.preferences.comicLoupeMagnification = preset
                            store.saveDatabase()
                        } label: {
                            Text(preset == 5.0 ? "5×" : String(format: "%.1f×", preset))
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .foregroundStyle(isSelected ? Color.accentColor : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Slider(
                    value: Binding(
                        get: { store.preferences.comicLoupeMagnification },
                        set: { val in
                            store.preferences.comicLoupeMagnification = val
                            store.saveDatabase()
                        }
                    ),
                    in: 1.5...5.0,
                    step: 0.1
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .liquidGlassCard(cornerRadius: 26)
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - Panels-Style Controls Overlay

    private var dockOverlayAlignment: Alignment {
        switch dockPosition {
        case .bottom:
            return .bottom
        case .left:
            return .leading
        case .right:
            return .trailing
        }
    }

    private func panelsControlsOverlay(containerSize: CGSize) -> some View {
        VStack(spacing: 0) {
            panelsTopBar

            GeometryReader { dockGeo in
                ZStack(alignment: dockOverlayAlignment) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { toggleControls() }

                    PanelsThumbnailDock(
                        engine: engine,
                        virtualPages: virtualPages,
                        currentVirtualIndex: currentVirtualIndex,
                        isExpanded: $isThumbGridExpanded,
                        dockPosition: dockPosition,
                        hapticsEnabled: store.preferences.enableHapticFeedback,
                        containerSize: dockGeo.size,
                        onSelectVirtualPage: { idx in
                            selectVirtualPage(idx)
                        }
                    )
                }
                .frame(width: dockGeo.size.width, height: dockGeo.size.height)
            }

            panelsBottomProgressBar
        }
        .environment(\.colorScheme, .dark)
        .transition(.opacity)
    }

    private var panelsBottomProgressBar: some View {
        let total = max(1, virtualPages.count)
        let denominator = max(1, total - 1)
        let ratio = total <= 1 ? 1.0 : CGFloat(currentVirtualIndex) / CGFloat(denominator)
        let physicalCount = max(1, engine?.physicalPageCount ?? virtualPages.count)
        let halfSuffix = currentVirtualPage?.half.badgeText.map { " · \($0)" } ?? ""

        return VStack(spacing: 6) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let fillWidth = max(6, min(width, width * ratio))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: isScrubbingProgress ? 6 : 4)

                    Capsule()
                        .fill(Color.white)
                        .frame(width: fillWidth, height: isScrubbingProgress ? 6 : 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isScrubbingProgress {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    isScrubbingProgress = true
                                }
                                lastScrubbedIndex = currentVirtualIndex
                            }
                            let progress = max(0, min(1, value.location.x / width))
                            let targetIdx = total <= 1 ? 0 : Int(round(progress * CGFloat(denominator)))
                            if targetIdx != lastScrubbedIndex {
                                lastScrubbedIndex = targetIdx
                                UISelectionFeedbackGenerator().selectionChanged()
                                selectVirtualPage(targetIdx)
                            }
                        }
                        .onEnded { _ in
                            withAnimation(.easeOut(duration: 0.16)) {
                                isScrubbingProgress = false
                            }
                            lastScrubbedIndex = -1
                        }
                )
            }
            .frame(height: 26)
            .padding(.horizontal, 16)

            HStack {
                Spacer()
                Text("页码：\(currentPhysicalPageIndex + 1) of \(physicalCount)\(halfSuffix)")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))
            }
            .padding(.horizontal, 18)
        }
        .padding(.top, 4)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
        }
        .background {
            Color.black.opacity(0.94)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private var panelsTopBar: some View {
        LiquidGlassGroup {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .liquidGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 6)

                Button {
                    bookForMetadata = store.books.first(where: { $0.id == book.id }) ?? book
                } label: {
                    HStack(spacing: 6) {
                        Text(book.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Image(systemName: "chevron.down.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 6)

                Menu {
                    Button {
                        toggleCurrentPageBookmark()
                    } label: {
                        Label(
                            isCurrentPageBookmarked ? "取消收藏本页" : "收藏本页",
                            systemImage: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark"
                        )
                    }

                    Button {
                        reverseReadingDirection()
                    } label: {
                        Label(
                            isEffectiveRTL ? "日漫（右→左）" : "美漫（左→右）",
                            systemImage: isEffectiveRTL ? "arrow.left" : "arrow.right"
                        )
                    }

                    Button {
                        openConfigSheet()
                    } label: {
                        Label("阅读配置", systemImage: "slider.horizontal.3")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .liquidGlassCircle(interactive: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(
            LinearGradient(
                colors: [.black.opacity(0.76), .black.opacity(0.32), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    // MARK: - Panels Half-Screen Live-Preview Config Sheet

    private var displayedPageCountMode: ComicPageCountMode {
        if pageCountMode == .auto {
            return isDoubleSpreadActive ? .double : .single
        }
        return pageCountMode
    }

    private func openConfigSheet() {
        configSnapshot = ComicConfigSnapshot(
            pageTransition: pageTransition,
            scrollDirection: scrollDirection,
            direction: direction,
            lastHorizontalDirection: lastHorizontalDirection,
            pageCountMode: pageCountMode,
            splitDoublePage: splitDoublePage,
            fitMode: fitMode,
            backgroundHex: store.preferences.comicBackgroundHex,
            dockPosition: dockPosition
        )
        showingConfigSheet = true
    }

    private func cancelConfigSheet() {
        if let snap = configSnapshot {
            let needsRebuild = (snap.splitDoublePage != splitDoublePage || snap.direction != direction)
            pageTransition = snap.pageTransition
            scrollDirection = snap.scrollDirection
            direction = snap.direction
            lastHorizontalDirection = snap.lastHorizontalDirection
            pageCountMode = snap.pageCountMode
            splitDoublePage = snap.splitDoublePage
            fitMode = snap.fitMode
            store.preferences.comicBackgroundHex = snap.backgroundHex
            dockPosition = snap.dockPosition
            isThumbGridExpanded = false
            if needsRebuild {
                Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
            } else {
                syncCollectionTargetToCurrentPage(animated: false)
            }
        }
        configSnapshot = nil
        showingConfigSheet = false
    }

    private func saveAndCloseConfigSheet() {
        store.preferences.comicPageTransition = pageTransition
        store.preferences.comicScrollDirection = scrollDirection
        store.preferences.comicPageCountMode = pageCountMode
        store.preferences.comicDockPosition = dockPosition
        store.saveDatabase()
        persistBookComicPrefs()
        configSnapshot = nil
        showingConfigSheet = false
    }

    private var panelsConfigSheet: some View {
        VStack(spacing: 0) {
            HStack {
                configCloseButton
                Spacer()
                configConfirmButton
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 8)

            List {
                Section {
                    panelsConfigMenuRow(
                        title: "页面过渡",
                        currentTitle: pageTransition.title
                    ) {
                        Section("页面过渡") {
                            Picker("页面过渡", selection: Binding(
                                get: { pageTransition },
                                set: { newVal in
                                    pageTransition = newVal
                                    syncCollectionTargetToCurrentPage(animated: false)
                                }
                            )) {
                                ForEach(ComicPageTransition.allCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    panelsConfigMenuRow(
                        title: "滚动方向",
                        currentTitle: scrollDirection.title
                    ) {
                        Section("滚动方向") {
                            Picker("滚动方向", selection: Binding(
                                get: { scrollDirection },
                                set: { newDir in
                                    scrollDirection = newDir
                                    if newDir == .horizontal && direction == .verticalWebtoon {
                                        direction = lastHorizontalDirection
                                    }
                                    splitDoublePage = effectiveSplitDoublePage(for: pageCountMode, isPortrait: currentIsPortrait)
                                    Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
                                }
                            )) {
                                ForEach(ComicScrollDirection.allCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    panelsConfigMenuRow(
                        title: "页数",
                        currentTitle: displayedPageCountMode.title
                    ) {
                        Section("页数") {
                            Picker("页数", selection: Binding(
                                get: { displayedPageCountMode },
                                set: { newMode in
                                    pageCountMode = newMode
                                    splitDoublePage = effectiveSplitDoublePage(for: newMode, isPortrait: currentIsPortrait)
                                    Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
                                }
                            )) {
                                ForEach(ComicPageCountMode.panelsCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    panelsConfigMenuRow(
                        title: "页面装配",
                        currentTitle: fitMode.panelsTitle
                    ) {
                        Section("页面装配") {
                            Picker("页面装配", selection: $fitMode) {
                                ForEach(ComicFitMode.allCases) { item in
                                    Label(item.panelsTitle, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    panelsConfigMenuRow(
                        title: "背景颜色",
                        currentTitle: ComicBackgroundPreset.from(hex: store.preferences.comicBackgroundHex).title
                    ) {
                        Section("背景颜色") {
                            Picker("背景颜色", selection: Binding(
                                get: { ComicBackgroundPreset.from(hex: store.preferences.comicBackgroundHex) },
                                set: { preset in
                                    store.preferences.comicBackgroundHex = preset.rawValue
                                }
                            )) {
                                ForEach(ComicBackgroundPreset.allCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    panelsConfigMenuRow(
                        title: "进度条位置",
                        currentTitle: dockPosition.title
                    ) {
                        Section("进度条位置") {
                            Picker("进度条位置", selection: Binding(
                                get: { dockPosition },
                                set: { newPos in
                                    isThumbGridExpanded = false
                                    dockPosition = newPos
                                }
                            )) {
                                ForEach(ComicDockPosition.panelsCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    @ViewBuilder
    private var configCloseButton: some View {
        let icon = Image(systemName: "xmark")
            .font(.system(size: 15, weight: .semibold))
            .frame(width: 24, height: 24)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Button(action: cancelConfigSheet) {
                icon
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
        } else {
            Button(action: cancelConfigSheet) {
                icon
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
        }
        #else
        Button(action: cancelConfigSheet) {
            icon
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        #endif
    }

    @ViewBuilder
    private var configConfirmButton: some View {
        let icon = Image(systemName: "checkmark")
            .font(.system(size: 15, weight: .bold))
            .frame(width: 24, height: 24)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Button(action: saveAndCloseConfigSheet) {
                icon
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(.blue)
        } else {
            Button(action: saveAndCloseConfigSheet) {
                icon
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.blue, in: Circle())
            }
            .buttonStyle(.plain)
        }
        #else
        Button(action: saveAndCloseConfigSheet) {
            icon
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Color.blue, in: Circle())
        }
        .buttonStyle(.plain)
        #endif
    }

    private func panelsConfigMenuRow<MenuContent: View>(
        title: String,
        currentTitle: String,
        @ViewBuilder menuContent: @escaping () -> MenuContent
    ) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
            Menu {
                menuContent()
            } label: {
                HStack(spacing: 4) {
                    Text(currentTitle)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(.blue)
            }
        }
        .frame(minHeight: 28)
        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
    }

    // MARK: - Engine & State Helpers

    private func reverseReadingDirection() {
        if direction == .verticalWebtoon {
            let nextDir: ComicReadingDirection = (lastHorizontalDirection == .rightToLeft) ? .leftToRight : .rightToLeft
            direction = nextDir
            lastHorizontalDirection = nextDir
        } else {
            let nextDir: ComicReadingDirection = (direction == .rightToLeft) ? .leftToRight : .rightToLeft
            direction = nextDir
            lastHorizontalDirection = nextDir
        }
        splitDoublePage = effectiveSplitDoublePage(for: pageCountMode, isPortrait: currentIsPortrait)
        persistBookComicPrefs()
        Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
    }

    private func effectiveSplitDoublePage(for mode: ComicPageCountMode, isPortrait: Bool) -> Bool {
        switch mode {
        case .auto:
            return isPortrait
        case .single:
            return true
        case .double:
            return false
        }
    }

    private func showToast(_ message: String) {
        toastDismissTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.0))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                toastMessage = nil
            }
        }
    }

    private func initializeReader(isPortrait: Bool) async {
        isReaderReady = false
        direction = book.comicDirection ?? store.preferences.defaultComicDirection
        lastHorizontalDirection = (direction == .verticalWebtoon) ? .rightToLeft : direction
        scrollDirection = (direction == .verticalWebtoon) ? .vertical : store.preferences.comicScrollDirection
        fitMode = book.comicFitMode ?? store.preferences.defaultComicFitMode
        autoCrop = book.comicAutoCrop ?? store.preferences.comicAutoCropMargins
        pageTransition = store.preferences.comicPageTransition
        pageCountMode = store.preferences.comicPageCountMode
        dockPosition = store.preferences.comicDockPosition
        imageFilter = store.preferences.comicImageFilter
        splitDoublePage = book.comicSplitDoublePage ?? effectiveSplitDoublePage(for: pageCountMode, isPortrait: isPortrait)

        do {
            let created = try ComicImageEngine(book: book, fileURL: store.fileURL(for: book))
            let pages = await created.buildVirtualPages(
                splitDoublePages: splitDoublePage,
                direction: direction,
                isPortrait: isPortrait
            )

            var targetPhysical = initialPageIndex ?? book.currentPageIndex
            if let focusAnnotationId,
               let targetAnn = store.annotations(for: book.id).first(where: { $0.id == focusAnnotationId }),
               let phys = targetAnn.pageIndex {
                targetPhysical = phys
            }

            let resolvedIndex = pages.firstIndex(where: { $0.physicalPageIndex == targetPhysical }) ?? 0

            self.engine = created
            self.currentVirtualIndex = resolvedIndex
            self.virtualPages = pages

            if pages.indices.contains(resolvedIndex) {
                let vPage = pages[resolvedIndex]
                _ = await created.loadImage(for: vPage, autoCrop: autoCrop)
                if isDoubleSpreadActive {
                    let groups = spreadGroups
                    if let group = groups.first(where: { $0.contains(where: { $0.id == vPage.id }) }) {
                        for p in group where p.id != vPage.id {
                            _ = await created.loadImage(for: p, autoCrop: autoCrop)
                        }
                    }
                }
            }

            syncCollectionTargetToCurrentPage(animated: false)
            self.isReaderReady = true

            if pages.indices.contains(resolvedIndex) {
                preloadNeighborhood(around: resolvedIndex)
                created.prefetchAround(virtualIndex: resolvedIndex, in: pages, autoCrop: autoCrop)
                saveComicProgress(virtualIndex: resolvedIndex)
            }
        } catch {
            self.loadError = error.localizedDescription
        }
    }

    private func rebuildVirtualPages(isPortrait: Bool) async {
        guard let engine else { return }
        let prevPhysical = currentVirtualPage?.physicalPageIndex ?? book.currentPageIndex
        let pages = await engine.buildVirtualPages(
            splitDoublePages: splitDoublePage,
            direction: direction,
            isPortrait: isPortrait
        )
        self.virtualPages = pages
        if let match = pages.firstIndex(where: { $0.physicalPageIndex == prevPhysical }) {
            currentVirtualIndex = match
        } else {
            currentVirtualIndex = 0
        }
        syncCollectionTargetToCurrentPage(animated: false)
        preloadNeighborhood(around: currentVirtualIndex)
        engine.prefetchAround(virtualIndex: currentVirtualIndex, in: pages, autoCrop: autoCrop)
    }

    private func visualIndex(forVirtualIndex index: Int) -> Int {
        let groups = spreadGroups
        guard !groups.isEmpty else { return 0 }
        let isRTL = (scrollDirection == .horizontal && direction == .rightToLeft)
        let displayGroups = isRTL ? Array(groups.reversed()) : groups
        guard let selectedGroupId = spreadGroupId(forVirtualIndex: index, in: groups) else { return 0 }
        return displayGroups.firstIndex(where: { $0.first?.id == selectedGroupId }) ?? 0
    }

    private func syncCollectionTargetToCurrentPage(animated: Bool) {
        let targetVisual = visualIndex(forVirtualIndex: currentVirtualIndex)
        collectionNavTarget = CollectionScrollTarget(visualIndex: targetVisual, animated: animated)
    }

    private func selectVirtualPage(_ index: Int, animated: Bool = true) {
        guard !virtualPages.isEmpty else { return }
        let clamped = max(0, min(index, virtualPages.count - 1))
        currentVirtualIndex = clamped
        syncCollectionTargetToCurrentPage(animated: animated)
        preloadNeighborhood(around: clamped)
        engine?.prefetchAround(virtualIndex: clamped, in: virtualPages, autoCrop: autoCrop)
        saveComicProgress(virtualIndex: clamped)
    }

    private func commitVisualPageChange(_ visualIdx: Int, in displayGroups: [[VirtualComicPage]]) {
        guard displayGroups.indices.contains(visualIdx),
              let target = displayGroups[visualIdx].first,
              target.index != currentVirtualIndex else {
            return
        }
        currentVirtualIndex = target.index
        preloadNeighborhood(around: target.index)
        engine?.prefetchAround(virtualIndex: target.index, in: virtualPages, autoCrop: autoCrop)
        saveComicProgress(virtualIndex: target.index)
    }

    private func preloadNeighborhood(around centerIndex: Int) {
        guard let engine, !virtualPages.isEmpty else { return }
        let lower = max(0, centerIndex - 3)
        let upper = min(virtualPages.count - 1, centerIndex + 3)
        let targets = Array(virtualPages[lower...upper])
        let crop = autoCrop

        neighborPreloadTask?.cancel()
        neighborPreloadTask = Task(priority: .utility) {
            for target in targets {
                guard !Task.isCancelled else { return }
                if engine.cachedImage(for: target, autoCrop: crop) == nil {
                    _ = await engine.loadImage(for: target, autoCrop: crop)
                }
            }
        }
    }

    private func saveComicProgress(virtualIndex: Int) {
        guard let engine, virtualIndex < virtualPages.count else { return }
        let phys = virtualPages[virtualIndex].physicalPageIndex
        let total = max(1, virtualPages.count)
        let pct = Double(virtualIndex + 1) / Double(total)
        store.updateProgress(
            bookId: book.id,
            progress: pct,
            pageIndex: phys,
            totalUnits: engine.physicalPageCount
        )
    }

    private func persistBookComicPrefs() {
        var updated = store.books.first(where: { $0.id == book.id }) ?? book
        updated.comicDirection = direction
        updated.comicFitMode = fitMode
        updated.comicAutoCrop = autoCrop
        updated.comicSplitDoublePage = splitDoublePage
        store.updateBook(updated)
    }

    private func goNextPage() {
        if currentVirtualIndex + 1 < virtualPages.count {
            selectVirtualPage(currentVirtualIndex + 1)
        }
    }

    private func goPreviousPage() {
        if currentVirtualIndex > 0 {
            selectVirtualPage(currentVirtualIndex - 1)
        }
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
            if !showControls {
                isThumbGridExpanded = false
            }
        }
    }

    private func toggleCurrentPageBookmark() {
        let phys = currentPhysicalPageIndex
        if let existing = store.annotations(for: book.id).first(where: {
            $0.kind == .bookmark && $0.pageIndex == phys
        }) {
            store.deleteAnnotation(existing.id)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast("已取消第 \(phys + 1) 页书签")
        } else {
            let item = AnnotationItem(
                bookId: book.id,
                kind: .bookmark,
                color: .sky,
                pageIndex: phys
            )
            store.upsertAnnotation(item)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast("已收藏第 \(phys + 1) 页到笔记")
        }
    }
}

private struct ComicCollectionCanvasView: UIViewRepresentable {
    let engine: ComicImageEngine?
    let displayGroups: [[VirtualComicPage]]
    let transition: ComicPageTransition
    let scrollDirection: ComicScrollDirection
    let fitMode: ComicFitMode
    let autoCrop: Bool
    let tapZonesEnabled: Bool
    let isRTL: Bool
    let navigationTarget: ComicReaderView.CollectionScrollTarget
    let onVisualPageChanged: (Int) -> Void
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
        private var lastHandledNavToken: UUID?

        var pendingScrollTarget: (visualIndex: Int, animated: Bool)?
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

            if dataChanged || cropChanged {
                prefetchTasks.values.forEach { $0.cancel() }
                prefetchTasks.removeAll()
                if cropChanged {
                    cachedAspectRatios.removeAll()
                }
            }

            if layoutModeChanged {
                container.applyLayoutMode(
                    transition: newParent.transition,
                    scrollDirection: newParent.scrollDirection
                )
            }

            if dataChanged || layoutModeChanged || cellConfigChanged {
                container.collectionView.reloadData()
            }

            if navChanged || dataChanged || layoutModeChanged {
                lastHandledNavToken = newParent.navigationTarget.token
                pendingScrollTarget = (
                    newParent.navigationTarget.visualIndex,
                    navChanged ? newParent.navigationTarget.animated : false
                )
                applyPendingScrollIfReady(in: container)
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
            cv.scrollToItem(at: indexPath, at: scrollPosition, animated: target.animated)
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
                if let page = group.first {
                    let ratio: CGFloat
                    if let cachedRatio = cachedAspectRatios[page.id] {
                        ratio = cachedRatio
                    } else if let cachedImg = parent.engine?.cachedImage(for: page, autoCrop: parent.autoCrop),
                              cachedImg.size.width > 0 {
                        let computed = cachedImg.size.height / cachedImg.size.width
                        cachedAspectRatios[page.id] = computed
                        ratio = computed
                    } else {
                        ratio = 1.42
                    }
                    return CGSize(width: boundsSize.width, height: max(200, boundsSize.width * ratio))
                }
            }

            return boundsSize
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

            let indexPath = IndexPath(item: visualIndex, section: 0)
            let oldFrame = cv.layoutAttributesForItem(at: indexPath)?.frame
            let viewportMidY = cv.contentOffset.y + cv.bounds.height * 0.5
            let wasAboveViewportCenter = oldFrame.map { $0.midY < viewportMidY } ?? false

            cv.collectionViewLayout.invalidateLayout()
            cv.layoutIfNeeded()

            if wasAboveViewportCenter, let oldFrame {
                let newHeight = max(200, cv.bounds.width * aspectRatio)
                let delta = newHeight - oldFrame.height
                if abs(delta) > 0.5 {
                    isApplyingProgrammaticScroll = true
                    cv.contentOffset.y = max(0, cv.contentOffset.y + delta)
                    isApplyingProgrammaticScroll = false
                }
            }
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
                        let img = await engine.loadImage(for: vPage, autoCrop: crop)
                        await MainActor.run {
                            self?.prefetchTasks.removeValue(forKey: taskKey)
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
            guard !isApplyingProgrammaticScroll,
                  parent.transition == .continuous,
                  let cv = scrollView as? UICollectionView else {
                return
            }
            if let centerIdx = resolveCenterVisualIndex(in: cv), centerIdx != lastCommittedVisualIndex {
                lastCommittedVisualIndex = centerIdx
                parent.onVisualPageChanged(centerIdx)
            }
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

private final class ComicCollectionContainerView: UIView {
    weak var coordinator: ComicCollectionCanvasView.Coordinator?

    let flowLayout = UICollectionViewFlowLayout()
    let collectionView: UICollectionView

    private var currentTransition: ComicPageTransition = .paged
    private var currentScrollDirection: ComicScrollDirection = .horizontal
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

        applyLayoutMode(transition: .paged, scrollDirection: .horizontal)
    }

    func applyLayoutMode(transition: ComicPageTransition, scrollDirection: ComicScrollDirection) {
        currentTransition = transition
        currentScrollDirection = scrollDirection

        flowLayout.scrollDirection = (scrollDirection == .horizontal) ? .horizontal : .vertical
        flowLayout.minimumLineSpacing = (transition == .paged) ? 0 : 8
        flowLayout.minimumInteritemSpacing = 0

        collectionView.isPagingEnabled = (transition == .paged)
        collectionView.alwaysBounceHorizontal = (transition == .continuous && scrollDirection == .horizontal)
        collectionView.alwaysBounceVertical = (transition == .continuous && scrollDirection == .vertical)
        collectionView.decelerationRate = (transition == .paged) ? .fast : .normal

        updateCollectionFrame()
        flowLayout.invalidateLayout()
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
                    coordinator.pendingScrollTarget = (keepIndex, false)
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
    private let primaryZoomView = ComicZoomContainerView()
    private let secondaryZoomView = ComicZoomContainerView()
    private let primarySpinner = UIActivityIndicatorView(style: .medium)
    private let secondarySpinner = UIActivityIndicatorView(style: .medium)

    private var representedVisualIndex: Int = -1
    private var representedPageIds: [String] = []
    private var currentContentInsets: UIEdgeInsets = .zero
    private var isDoubleSpread: Bool = false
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

        contentContainerView.addSubview(primaryZoomView)
        contentContainerView.addSubview(secondaryZoomView)
        secondaryZoomView.isHidden = true

        primarySpinner.color = .white
        primarySpinner.hidesWhenStopped = true
        primaryZoomView.addSubview(primarySpinner)

        secondarySpinner.color = .white
        secondarySpinner.hidesWhenStopped = true
        secondaryZoomView.addSubview(secondarySpinner)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTasks.forEach { $0.cancel() }
        loadTasks.removeAll()
        representedVisualIndex = -1
        representedPageIds = []
        primaryZoomView.resetForReuse()
        secondaryZoomView.resetForReuse()
        secondaryZoomView.isHidden = true
        primarySpinner.stopAnimating()
        secondarySpinner.stopAnimating()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let insetRect = contentView.bounds.inset(by: currentContentInsets)
        contentContainerView.frame = insetRect

        let w = insetRect.width
        let h = insetRect.height
        if isDoubleSpread {
            let halfW = w * 0.5
            primaryZoomView.frame = CGRect(x: 0, y: 0, width: halfW, height: h)
            secondaryZoomView.frame = CGRect(x: halfW, y: 0, width: w - halfW, height: h)
        } else {
            primaryZoomView.frame = CGRect(x: 0, y: 0, width: w, height: h)
            secondaryZoomView.frame = .zero
        }

        primarySpinner.center = CGPoint(x: primaryZoomView.bounds.midX, y: primaryZoomView.bounds.midY)
        secondarySpinner.center = CGPoint(x: secondaryZoomView.bounds.midX, y: secondaryZoomView.bounds.midY)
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

        representedVisualIndex = visualIndex
        representedPageIds = orderedPages.map(\.id)
        currentContentInsets = contentInsets
        isDoubleSpread = orderedPages.count == 2
        secondaryZoomView.isHidden = !isDoubleSpread

        setNeedsLayout()
        layoutIfNeeded()

        let zoomViews = isDoubleSpread ? [primaryZoomView, secondaryZoomView] : [primaryZoomView]
        let spinners = isDoubleSpread ? [primarySpinner, secondarySpinner] : [primarySpinner]

        if !isDoubleSpread {
            secondaryZoomView.resetForReuse()
            secondarySpinner.stopAnimating()
        }

        for (slotIndex, zoomView) in zoomViews.enumerated() {
            zoomView.onTapLeftEdge = onTapLeftEdge
            zoomView.onTapRightEdge = onTapRightEdge
            zoomView.onTapCenter = onTapCenter
            zoomView.onLoupeChanged = onLoupeChanged

            guard orderedPages.indices.contains(slotIndex) else { continue }
            let vPage = orderedPages[slotIndex]
            let spinner = spinners[slotIndex]

            if let cached = engine?.cachedImage(for: vPage, autoCrop: autoCrop) {
                spinner.stopAnimating()
                zoomView.configure(image: cached, fitMode: fitMode, tapZonesEnabled: tapZonesEnabled)
                if cached.size.width > 0 {
                    onAspectRatioResolved(visualIndex, vPage.id, cached.size.height / cached.size.width)
                }
            } else {
                zoomView.configure(image: nil, fitMode: fitMode, tapZonesEnabled: tapZonesEnabled)
                spinner.startAnimating()
                guard let engine else { continue }
                let task = Task { [weak self] in
                    let loaded = await engine.loadImage(for: vPage, autoCrop: autoCrop)
                    await MainActor.run {
                        guard let self,
                              !Task.isCancelled,
                              self.representedVisualIndex == visualIndex,
                              self.representedPageIds.indices.contains(slotIndex),
                              self.representedPageIds[slotIndex] == vPage.id else {
                            return
                        }
                        spinner.stopAnimating()
                        if let loaded {
                            zoomView.configure(image: loaded, fitMode: fitMode, tapZonesEnabled: tapZonesEnabled)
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
}

private struct ComicPageCurlView: UIViewControllerRepresentable {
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

private struct ComicPageSlotView: View {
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

private extension ComicFitMode {
    var panelsTitle: String {
        switch self {
        case .fitScreen: return "适应屏幕"
        case .fitWidth: return "适应宽度"
        case .fitHeight: return "适应高度"
        }
    }

    var symbolName: String {
        switch self {
        case .fitScreen: return "arrow.up.left.and.arrow.down.right"
        case .fitWidth: return "arrow.left.and.right"
        case .fitHeight: return "arrow.up.and.down"
        }
    }
}
