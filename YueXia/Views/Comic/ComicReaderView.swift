import SwiftUI
import UIKit

struct ComicReaderView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let book: BookItem
    let initialPageIndex: Int?
    let focusAnnotationId: UUID?
    let onSwitchToPDFDocument: (() -> Void)?
    let onOpenNextVolume: (BookItem) -> Void
    let onClose: () -> Void

    @State private var engine: ComicImageEngine?
    @State private var virtualPages: [VirtualComicPage] = []
    @State private var currentVirtualIndex: Int = 0

    @State private var collectionNavTarget = ComicCollectionScrollTarget(visualIndex: 0, animated: false)
    @State private var isReaderReady = false
    @State private var loadError: String?

    @State private var direction: ComicReadingDirection = .rightToLeft
    @State private var lastHorizontalDirection: ComicReadingDirection = .rightToLeft
    @State private var fitMode: ComicFitMode = .fitScreen
    @State private var autoCrop: Bool = false
    @State private var splitDoublePage: Bool = false
    @State private var pageTransition: ComicPageTransition = .paged
    @State private var scrollDirection: ComicScrollDirection = .horizontal
    @State private var pageCountMode: ComicPageCountMode = .single
    @State private var dockPosition: ComicDockPosition = .bottom
    @State private var imageFilter: ComicImageFilter = .none

    @State private var showControls = false
    @State private var isThumbGridExpanded = false
    @State private var loupeState: (image: UIImage, normalized: CGPoint, screen: CGPoint)?

    @State private var showingConfigSheet = false
    @State private var configSheetDetent: PresentationDetent = .medium
    @State private var bookForMetadata: BookItem?
    @State private var dismissDragOffsetY: CGFloat = 0

    @State private var toastMessage: String? = nil
    @State private var toastDismissTask: Task<Void, Never>? = nil

    @State private var currentIsPortrait: Bool = true
    @State private var neighborPreloadTask: Task<Void, Never>? = nil
    @State private var rebuildTask: Task<Void, Never>? = nil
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
            ($0.kind == .bookmark || $0.kind == .comicFullPage) && $0.pageIndex == currentPhysicalPageIndex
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

    private var readerBackgroundColor: Color {
        ColorHexHelper.color(from: store.preferences.comicBackgroundHex)
    }

    var body: some View {
        ZStack {
            // 最外层隔离背景：平时 100% 不透明，彻底遮挡底层书架彩色封面
            readerBackgroundColor
                .opacity(dismissDragOffsetY > 0 ? max(0.0, 1.0 - Double(dismissDragOffsetY) / 260.0) : 1.0)
                .ignoresSafeArea()

            // 真正跟随下拉位移/缩放的阅读器内容层
            GeometryReader { geo in
                let isPortrait = geo.size.height >= geo.size.width

                ZStack {
                    readerBackgroundColor
                        .ignoresSafeArea()

                if let loadError {
                    ContentUnavailableView {
                        Label("无法打开漫画", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("返回", action: closeReader)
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
                        panelsControlsOverlay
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
                    splitDoublePage = effectiveSplitDoublePage(for: pageCountMode)
                    scheduleRebuildVirtualPages(isPortrait: newPortrait)
                }
                .task {
                    currentIsPortrait = isPortrait
                    await initializeReader(isPortrait: isPortrait)
                }
            }
            .offset(y: dismissDragOffsetY)
            .scaleEffect(dismissDragOffsetY > 0 ? max(0.88, 1.0 - dismissDragOffsetY / 1600.0) : 1.0)
        }
        .background(
            ComicPullToDismissBridge(
                isEnabled: scrollDirection != .vertical
                    && direction != .verticalWebtoon
                    && !showControls
                    && loupeState == nil
                    && !showingConfigSheet
                    && isReaderReady,
                onDragChanged: { translationY in
                    dismissDragOffsetY = max(0, translationY)
                },
                onDragCancelled: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                        dismissDragOffsetY = 0
                    }
                },
                onDismiss: {
                    closeReader()
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .statusBarHidden(!showControls)
        .keepScreenAwake(store.preferences.keepScreenAwakeWhileReading)
        .onDisappear {
            toastDismissTask?.cancel()
            neighborPreloadTask?.cancel()
            rebuildTask?.cancel()
            engine?.clearCaches()
        }
        .sheet(isPresented: $showingConfigSheet, onDismiss: {
            configSheetDetent = .medium
        }) {
            ComicSettingsSheet(
                pageTransition: $pageTransition,
                scrollDirection: $scrollDirection,
                pageCountMode: $pageCountMode,
                fitMode: Binding(
                    get: { fitMode },
                    set: { newFit in
                        fitMode = newFit
                        persistBookComicPrefs()
                    }
                ),
                backgroundHex: Binding(
                    get: { store.preferences.comicBackgroundHex },
                    set: { newHex in
                        store.preferences.comicBackgroundHex = newHex
                        store.saveDatabase()
                    }
                ),
                dockPosition: $dockPosition,
                onPageTransitionChanged: { newVal in
                    store.preferences.comicPageTransition = newVal
                    store.saveDatabase()
                    syncCollectionTargetToCurrentPage(animated: false)
                },
                onScrollDirectionChanged: { newDir in
                    if newDir == .horizontal && direction == .verticalWebtoon {
                        direction = lastHorizontalDirection
                    }
                    splitDoublePage = effectiveSplitDoublePage(for: pageCountMode)
                    store.preferences.comicScrollDirection = newDir
                    store.saveDatabase()
                    persistBookComicPrefs()
                    scheduleRebuildVirtualPages(isPortrait: currentIsPortrait)
                },
                onPageCountModeChanged: { newMode in
                    splitDoublePage = effectiveSplitDoublePage(for: newMode)
                    store.preferences.comicPageCountMode = newMode
                    store.saveDatabase()
                    persistBookComicPrefs()
                    scheduleRebuildVirtualPages(isPortrait: currentIsPortrait)
                },
                onDockPositionChanged: { newPos in
                    isThumbGridExpanded = false
                    store.preferences.comicDockPosition = newPos
                    store.saveDatabase()
                },
                onClose: {
                    showingConfigSheet = false
                }
            )
            .presentationDetents([.medium, .large], selection: $configSheetDetent)
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.scrolls)
        }
        .sheet(item: $bookForMetadata) { b in
            BookMetadataEditorSheet(book: b)
        }
    }

    // MARK: - Canvas

    private var isDoubleSpreadActive: Bool {
        scrollDirection == .horizontal && pageCountMode == .double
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

    private var panelsControlsOverlay: some View {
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
                Button(action: closeReader) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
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
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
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

    // MARK: - Panels Half-Screen Live-Preview Config Sheet Actions

    private func closeReader() {
        dismiss()
        onClose()
    }

    private func openConfigSheet() {
        configSheetDetent = .medium
        showingConfigSheet = true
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
        splitDoublePage = effectiveSplitDoublePage(for: pageCountMode)
        persistBookComicPrefs()
        scheduleRebuildVirtualPages(isPortrait: currentIsPortrait)
    }

    private func effectiveSplitDoublePage(for mode: ComicPageCountMode) -> Bool {
        mode == .single
    }

    private func scheduleRebuildVirtualPages(isPortrait: Bool) {
        rebuildTask?.cancel()
        rebuildTask = Task {
            await rebuildVirtualPages(isPortrait: isPortrait)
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
        splitDoublePage = book.comicSplitDoublePage ?? effectiveSplitDoublePage(for: pageCountMode)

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
        guard !Task.isCancelled else { return }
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
        collectionNavTarget = ComicCollectionScrollTarget(visualIndex: targetVisual, animated: animated)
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
            ($0.kind == .bookmark || $0.kind == .comicFullPage) && $0.pageIndex == phys
        }) {
            store.deleteAnnotation(existing.id)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast("已取消第 \(phys + 1) 页书签")
        } else {
            let newId = UUID()
            let vPage = currentVirtualPage ?? VirtualComicPage(index: phys, physicalPageIndex: phys, half: .full)
            var savedClipName: String? = nil
            if let cached = engine?.cachedImage(for: vPage, autoCrop: autoCrop) {
                savedClipName = store.saveClippedPanelImage(cached, annotationId: newId, bookTitle: book.title, pageIndex: phys)
            }
            let item = AnnotationItem(
                id: newId,
                bookId: book.id,
                kind: .comicFullPage,
                color: .sky,
                pageIndex: phys,
                clippedImageName: savedClipName
            )
            store.upsertAnnotation(item)
            if savedClipName == nil, let engine {
                let crop = autoCrop
                Task { @MainActor in
                    if let loaded = await engine.loadImage(for: vPage, autoCrop: crop),
                       let clipName = store.saveClippedPanelImage(loaded, annotationId: newId, bookTitle: book.title, pageIndex: phys),
                       var current = store.annotations.first(where: { $0.id == newId }) {
                        current.clippedImageName = clipName
                        store.upsertAnnotation(current)
                    }
                }
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast("已收藏第 \(phys + 1) 页到笔记")
        }
    }
}

private struct ComicPullToDismissBridge: UIViewControllerRepresentable {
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
