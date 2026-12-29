import SwiftUI
import UIKit

struct ComicReaderView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let book: BookItem
    let initialPageIndex: Int?
    let focusAnnotationId: UUID?
    let onOpenNextVolume: (BookItem) -> Void
    let onClose: () -> Void

    @State private var engine: ComicImageEngine?
    @State private var virtualPages: [VirtualComicPage] = []
    @State private var currentVirtualIndex: Int = 0

    @State private var resumeAnchor: ComicAnchor?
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
    @State private var webtoonZeroGap: Bool = true
    @State private var doublePageCoverOffset: Bool = true

    @State private var showControls = false
    @State private var isThumbGridExpanded = false
    @State private var loupeState: (image: UIImage, normalized: CGPoint, screen: CGPoint)?

    @State private var showingConfigSheet = false
    @State private var configSheetDetent: PresentationDetent = .medium
    @State private var bookForMetadata: BookItem?

    @State private var toastMessage: String? = nil
    @State private var toastDismissTask: Task<Void, Never>? = nil

    @State private var currentIsPortrait: Bool = true
    @State private var currentViewportWidth: CGFloat = 430
    @State private var rebuildTask: Task<Void, Never>? = nil
    @State private var backgroundIndexTask: Task<Void, Never>? = nil
    @State private var isScrubbingProgress: Bool = false
    @State private var lastScrubbedIndex: Int = -1
    @State private var hasClosed: Bool = false
    @State private var didMarkOpened: Bool = false
    @State private var hasDecodedAnyPage: Bool = false

    private var liveBookTitle: String {
        store.books.first(where: { $0.id == book.id })?.title ?? book.title
    }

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
        guard !virtualPages.isEmpty else { return false }
        if isDoubleSpreadActive {
            let groups = spreadGroups
            return !groups.isEmpty && activeSpreadIndex >= groups.count - 1
        }
        return currentVirtualIndex >= virtualPages.count - 1
    }

    private var readerBackgroundColor: Color {
        ColorHexHelper.color(from: store.preferences.comicBackgroundHex)
    }

    var body: some View {
        ZStack {
            // 最外层隔离背景：始终 100% 不透明铺满全屏，彻底遮挡底层书架封面
            readerBackgroundColor
                .ignoresSafeArea()

            // 阅读器内容层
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
                        Button("重试") { Task { await initializeReader(isPortrait: isPortrait) } }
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
                    currentViewportWidth = geo.size.width
                    splitDoublePage = effectiveSplitDoublePage(for: pageCountMode)
                    scheduleRebuildVirtualPages(isPortrait: newPortrait)
                }
                .task(id: book.id) {
                    currentIsPortrait = isPortrait
                    currentViewportWidth = geo.size.width
                    await initializeReader(isPortrait: isPortrait)
                }
            }
        }
        .background(
            ComicPullToDismissBridge(
                isEnabled: scrollDirection != .vertical
                    && direction != .verticalWebtoon
                    && !showControls
                    && loupeState == nil
                    && !showingConfigSheet
                    && isReaderReady,
                onDismiss: {
                    closeReader()
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .statusBarHidden(!showControls)
        .keepScreenAwake(store.preferences.keepScreenAwakeWhileReading)
        .onAppear {
            hasClosed = false
            store.activeReadingBookID = book.id
        }
        .onDisappear {
            if !hasClosed && isReaderReady && hasDecodedAnyPage {
                saveComicProgress(virtualIndex: currentVirtualIndex, updateLastReadDate: false)
            }
            store.flushPendingSave()
            if store.activeReadingBookID == book.id {
                store.activeReadingBookID = nil
            }
            toastDismissTask?.cancel()
            rebuildTask?.cancel()
            backgroundIndexTask?.cancel()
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
                        syncCollectionTargetToCurrentPage(animated: false)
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
                webtoonZeroGap: $webtoonZeroGap,
                doublePageCoverOffset: $doublePageCoverOffset,
                onPageTransitionChanged: { newVal in
                    store.preferences.comicPageTransition = newVal
                    store.saveDatabase()
                    syncCollectionTargetToCurrentPage(animated: false)
                },
                onScrollDirectionChanged: { newDir in
                    if newDir == .horizontal && direction == .verticalWebtoon {
                        direction = lastHorizontalDirection
                    }
                    splitDoublePage = effectiveSplitDoublePage(for: pageCountMode, scrollDirection: newDir)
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
                onWebtoonZeroGapChanged: { newVal in
                    store.preferences.comicWebtoonZeroGap = newVal
                    store.saveDatabase()
                },
                onDoublePageCoverOffsetChanged: { newVal in
                    doublePageCoverOffset = newVal
                    store.preferences.comicDoublePageCoverOffset = newVal
                    store.saveDatabase()
                    syncCollectionTargetToCurrentPage(animated: false)
                    syncEngineFocus(around: currentVirtualIndex)
                    saveComicProgress(virtualIndex: currentVirtualIndex)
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
        pageCountMode == .double
    }

    private var spreadGroups: [[VirtualComicPage]] {
        ComicImageEngine.buildSpreadGroups(
            from: virtualPages,
            isDoublePage: isDoubleSpreadActive,
            coverOffset: doublePageCoverOffset
        )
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
        let isHorizontalRTL = (scrollDirection == .horizontal && direction == .rightToLeft)
        let effectiveRTL = isEffectiveRTL
        let displayGroups = isHorizontalRTL ? Array(groups.reversed()) : groups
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
            .id("\(scrollDirection.rawValue)_\(pageCountMode.rawValue)_\(doublePageCoverOffset)_\(effectiveRTL)")
        } else {
            ComicCollectionCanvasView(
                engine: engine,
                displayGroups: displayGroups,
                transition: pageTransition,
                scrollDirection: scrollDirection,
                fitMode: fitMode,
                autoCrop: autoCrop,
                tapZonesEnabled: store.preferences.comicTapZonesEnabled,
                isRTL: effectiveRTL,
                webtoonZeroGap: webtoonZeroGap,
                navigationTarget: collectionNavTarget,
                onVisualPageChanged: { newVisualIdx in
                    commitVisualPageChange(newVisualIdx, in: displayGroups)
                },
                onVerticalPosition: { index, center in
                    guard displayGroups.indices.contains(index),
                          displayGroups[index].contains(where: { $0.index == currentVirtualIndex }) else { return }
                    saveComicProgress(virtualIndex: currentVirtualIndex, center: center)
                },
                onTapLeftEdge: {
                    if isHorizontalRTL { goNextPage() } else { goPreviousPage() }
                },
                onTapRightEdge: {
                    if isHorizontalRTL { goPreviousPage() } else { goNextPage() }
                },
                onTapCenter: {
                    toggleControls()
                },
                onSkipPage: {
                    skipFailedPage()
                },
                onCloseReader: {
                    closeReader()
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
            let ordered = isEffectiveRTL ? [group[1], group[0]] : [group[0], group[1]]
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
            onSkipPage: { skipFailedPage() },
            onCloseReader: { closeReader() },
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
                            store.scheduleDebouncedSave()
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
        let ratio = isLastPage || total <= 1 ? 1.0 : CGFloat(currentVirtualIndex) / CGFloat(denominator)
        let physicalCount = max(1, engine?.physicalPageCount ?? virtualPages.count)
        let halfSuffix = currentVirtualPage?.half.badgeText.map { " · \($0)" } ?? ""
        let pageLabelText: String = {
            if isDoubleSpreadActive {
                let groups = spreadGroups
                if groups.indices.contains(activeSpreadIndex), groups[activeSpreadIndex].count == 2 {
                    let firstPhys = groups[activeSpreadIndex][0].physicalPageIndex
                    let secondPhys = groups[activeSpreadIndex][1].physicalPageIndex
                    if firstPhys != secondPhys {
                        let lo = min(firstPhys, secondPhys) + 1
                        let hi = max(firstPhys, secondPhys) + 1
                        return "页码：\(lo)-\(hi) of \(physicalCount)\(halfSuffix)"
                    }
                }
            }
            return "页码：\(currentPhysicalPageIndex + 1) of \(physicalCount)\(halfSuffix)"
        }()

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
                                if store.preferences.enableHapticFeedback {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                }
                                previewVirtualPageDuringScrub(targetIdx)
                            }
                        }
                        .onEnded { value in
                            let progress = max(0, min(1, value.location.x / width))
                            let finalIdx = total <= 1 ? 0 : Int(round(progress * CGFloat(denominator)))
                            withAnimation(.easeOut(duration: 0.16)) {
                                isScrubbingProgress = false
                            }
                            lastScrubbedIndex = -1
                            if finalIdx != currentVirtualIndex {
                                previewVirtualPageDuringScrub(finalIdx)
                            }
                            if virtualPages.indices.contains(currentVirtualIndex) {
                                hasDecodedAnyPage = true
                                if !didMarkOpened {
                                    didMarkOpened = true
                                    store.markBookOpened(book.id)
                                }
                                syncEngineFocus(around: currentVirtualIndex)
                                saveComicProgress(virtualIndex: currentVirtualIndex)
                            }
                        }
                )
            }
            .frame(height: 26)
            .padding(.horizontal, 16)

            HStack {
                Spacer()
                Text(pageLabelText)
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
                        Text(liveBookTitle)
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
        guard !hasClosed else { return }
        hasClosed = true
        if isReaderReady && hasDecodedAnyPage {
            saveComicProgress(virtualIndex: currentVirtualIndex, updateLastReadDate: false)
        }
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

    private func effectiveSplitDoublePage(
        for mode: ComicPageCountMode,
        scrollDirection targetScrollDirection: ComicScrollDirection? = nil
    ) -> Bool {
        let resolvedScrollDirection = targetScrollDirection ?? scrollDirection
        return mode == .single && resolvedScrollDirection != .vertical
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

    private var currentTargetWidthPixels: CGFloat {
        max(1200, currentViewportWidth * 3.0)
    }

    private func initializeReader(isPortrait: Bool) async {
        backgroundIndexTask?.cancel()
        backgroundIndexTask = nil
        rebuildTask?.cancel()
        rebuildTask = nil
        engine?.clearCaches()
        engine = nil
        virtualPages = []
        currentVirtualIndex = 0
        resumeAnchor = nil
        didMarkOpened = false
        store.activeReadingBookID = book.id

        loadError = nil
        isReaderReady = false
        hasDecodedAnyPage = false
        direction = book.comicDirection ?? store.preferences.defaultComicDirection
        lastHorizontalDirection = (direction == .verticalWebtoon) ? .rightToLeft : direction
        scrollDirection = (direction == .verticalWebtoon) ? .vertical : store.preferences.comicScrollDirection
        fitMode = book.comicFitMode ?? store.preferences.defaultComicFitMode
        autoCrop = book.comicAutoCrop ?? store.preferences.comicAutoCropMargins
        pageTransition = store.preferences.comicPageTransition
        pageCountMode = store.preferences.comicPageCountMode
        dockPosition = store.preferences.comicDockPosition
        imageFilter = store.preferences.comicImageFilter
        webtoonZeroGap = store.preferences.comicWebtoonZeroGap
        doublePageCoverOffset = store.preferences.comicDoublePageCoverOffset
        splitDoublePage = (pageCountMode == .double || scrollDirection == .vertical)
            ? false
            : (book.comicSplitDoublePage ?? effectiveSplitDoublePage(for: pageCountMode))

        do {
            let bookSnapshot = book
            let targetFileURL = store.fileURL(for: book)
            let created = try await Task.detached(priority: .userInitiated) {
                try ComicImageEngine(book: bookSnapshot, fileURL: targetFileURL)
            }.value
            guard !Task.isCancelled else { return }
            var targetPhysical = initialPageIndex ?? book.currentPageIndex
            if let focusAnnotationId,
               let targetAnn = store.annotations(for: book.id).first(where: { $0.id == focusAnnotationId }),
               let phys = targetAnn.pageIndex {
                targetPhysical = phys
            }
            targetPhysical = max(0, min(max(0, created.physicalPageCount - 1), targetPhysical))

            let pages = await created.buildVirtualPages(
                splitDoublePages: splitDoublePage && scrollDirection != .vertical,
                direction: direction,
                isPortrait: isPortrait,
                detectWideSpreads: isDoubleSpreadActive,
                priorityAnchorPage: targetPhysical
            )

            guard !Task.isCancelled else { return }
            guard !pages.isEmpty else { throw ZipArchiveError.invalidArchive }

            resumeAnchor = initialPageIndex == nil && focusAnnotationId == nil && book.comicAnchor?.page == targetPhysical
                ? book.comicAnchor : nil
            let resolvedIndex = resumeAnchor?.index(in: pages) ?? pages.firstIndex(where: { $0.physicalPageIndex == targetPhysical }) ?? 0

            self.engine = created
            self.currentVirtualIndex = resolvedIndex
            self.virtualPages = pages

            var decodedInitial = false
            if pages.indices.contains(resolvedIndex) {
                let vPage = pages[resolvedIndex]
                if await created.loadPageSegments(
                    for: vPage,
                    autoCrop: autoCrop,
                    targetWidthPixels: currentTargetWidthPixels
                ) != nil {
                    decodedInitial = true
                } else if created.physicalPageCount <= 1 {
                    throw ZipArchiveError.invalidArchive
                }
                if decodedInitial && isDoubleSpreadActive {
                    let groups = spreadGroups
                    if let group = groups.first(where: { $0.contains(where: { $0.id == vPage.id }) }) {
                        for p in group where p.id != vPage.id {
                            _ = await created.loadPageSegments(
                                for: p,
                                autoCrop: autoCrop,
                                targetWidthPixels: currentTargetWidthPixels
                            )
                        }
                    }
                }
            }

            syncCollectionTargetToCurrentPage(animated: false)
            guard !Task.isCancelled else { return }
            self.hasDecodedAnyPage = decodedInitial
            self.isReaderReady = true
            if decodedInitial && !didMarkOpened {
                didMarkOpened = true
                store.markBookOpened(book.id)
            }

            if pages.indices.contains(resolvedIndex) {
                syncEngineFocus(around: resolvedIndex)
                if decodedInitial {
                    saveComicProgress(virtualIndex: resolvedIndex)
                }
            }

            if !created.isSizeIndexComplete {
                backgroundIndexTask?.cancel()
                let anchorPage = targetPhysical
                backgroundIndexTask = Task {
                    let discoveredWide = await created.completeSizeIndex(priorityAnchorPage: anchorPage)
                    guard !Task.isCancelled, discoveredWide else { return }
                    let needsLayoutUpdate = (splitDoublePage && scrollDirection != .vertical && currentIsPortrait && direction != .verticalWebtoon) || isDoubleSpreadActive
                    guard needsLayoutUpdate, engine === created, !hasClosed else { return }
                    await rebuildVirtualPages(isPortrait: currentIsPortrait)
                }
            }
        } catch {
            if !Task.isCancelled {
                self.loadError = error.localizedDescription
            }
        }
    }

    private func rebuildVirtualPages(isPortrait: Bool) async {
        guard let engine else { return }
        let pages = await engine.buildVirtualPages(
            splitDoublePages: splitDoublePage && scrollDirection != .vertical,
            direction: direction,
            isPortrait: isPortrait,
            detectWideSpreads: isDoubleSpreadActive,
            priorityAnchorPage: currentPhysicalPageIndex
        )
        guard !Task.isCancelled else { return }
        let anchor = resumeAnchor ?? ComicAnchor(page: currentPhysicalPageIndex, half: currentVirtualPage?.half ?? .full, center: nil)
        self.virtualPages = pages
        currentVirtualIndex = anchor.index(in: pages) ?? 0
        if hasDecodedAnyPage {
            saveComicProgress(virtualIndex: currentVirtualIndex)
        }
        syncCollectionTargetToCurrentPage(animated: false)
        syncEngineFocus(around: currentVirtualIndex)
    }

    private func visualIndex(forVirtualIndex index: Int) -> Int {
        let groups = spreadGroups
        guard !groups.isEmpty else { return 0 }
        let isHorizontalRTL = (scrollDirection == .horizontal && direction == .rightToLeft)
        let displayGroups = isHorizontalRTL ? Array(groups.reversed()) : groups
        guard let selectedGroupId = spreadGroupId(forVirtualIndex: index, in: groups) else { return 0 }
        return displayGroups.firstIndex(where: { $0.first?.id == selectedGroupId }) ?? 0
    }

    private func syncCollectionTargetToCurrentPage(animated: Bool) {
        let targetVisual = visualIndex(forVirtualIndex: currentVirtualIndex)
        collectionNavTarget = ComicCollectionScrollTarget(visualIndex: targetVisual, animated: animated, center: resumeAnchor?.center)
    }

    private func previewVirtualPageDuringScrub(_ index: Int) {
        guard !virtualPages.isEmpty else { return }
        let clamped = max(0, min(index, virtualPages.count - 1))
        resumeAnchor = nil
        currentVirtualIndex = clamped
        syncCollectionTargetToCurrentPage(animated: false)
    }

    private func selectVirtualPage(_ index: Int, animated: Bool = true) {
        guard !virtualPages.isEmpty else { return }
        let clamped = max(0, min(index, virtualPages.count - 1))
        resumeAnchor = nil
        currentVirtualIndex = clamped
        hasDecodedAnyPage = true
        if !didMarkOpened {
            didMarkOpened = true
            store.markBookOpened(book.id)
        }
        syncCollectionTargetToCurrentPage(animated: animated)
        syncEngineFocus(around: clamped)
        saveComicProgress(virtualIndex: clamped)
    }

    private func commitVisualPageChange(_ visualIdx: Int, in displayGroups: [[VirtualComicPage]]) {
        guard displayGroups.indices.contains(visualIdx),
              let target = displayGroups[visualIdx].first,
              !displayGroups[visualIdx].contains(where: { $0.index == currentVirtualIndex }) else {
            return
        }
        currentVirtualIndex = target.index
        hasDecodedAnyPage = true
        if !didMarkOpened {
            didMarkOpened = true
            store.markBookOpened(book.id)
        }
        syncEngineFocus(around: target.index)
        saveComicProgress(virtualIndex: target.index)
    }

    private func syncEngineFocus(around centerIndex: Int) {
        guard let engine, virtualPages.indices.contains(centerIndex) else { return }
        let visiblePages: [VirtualComicPage]
        if isDoubleSpreadActive {
            let groups = spreadGroups
            let pageId = virtualPages[centerIndex].id
            visiblePages = groups.first(where: { $0.contains(where: { $0.id == pageId }) }) ?? [virtualPages[centerIndex]]
        } else {
            visiblePages = [virtualPages[centerIndex]]
        }
        engine.updateReadingFocus(
            virtualIndex: centerIndex,
            in: virtualPages,
            visiblePages: visiblePages,
            autoCrop: autoCrop,
            targetWidthPixels: currentTargetWidthPixels
        )
    }

    private func skipFailedPage() {
        if isDoubleSpreadActive {
            let groups = spreadGroups
            if groups.indices.contains(activeSpreadIndex + 1), let target = groups[activeSpreadIndex + 1].first {
                selectVirtualPage(target.index)
            } else if activeSpreadIndex > 0, groups.indices.contains(activeSpreadIndex - 1), let target = groups[activeSpreadIndex - 1].first {
                selectVirtualPage(target.index)
            }
        } else if currentVirtualIndex + 1 < virtualPages.count {
            selectVirtualPage(currentVirtualIndex + 1)
        } else if currentVirtualIndex > 0 {
            selectVirtualPage(currentVirtualIndex - 1)
        }
    }

    private func saveComicProgress(virtualIndex: Int, center: Double? = nil, updateLastReadDate: Bool = false) {
        guard isReaderReady, let engine, virtualIndex >= 0, virtualIndex < virtualPages.count else { return }
        let page = virtualPages[virtualIndex]
        let phys = page.physicalPageIndex
        let previous = resumeAnchor?.page == phys ? resumeAnchor : nil
        let sameHalfOrFull = page.half == .full || previous?.half == .full || previous?.half == page.half
        let inheritedCenter = sameHalfOrFull ? previous?.center : nil
        let anchor = ComicAnchor(page: phys, half: page.half == .full ? previous?.half ?? .full : page.half,
                                 center: center ?? inheritedCenter)
        if resumeAnchor != anchor { resumeAnchor = anchor }
        let spread = isDoubleSpreadActive ? spreadGroups.first { $0.contains(where: { $0.index == virtualIndex }) } ?? [] : []
        let pct = ComicAnchor.progress(index: virtualIndex, spread: spread, count: virtualPages.count)
        store.updateProgress(
            bookId: book.id,
            progress: pct,
            pageIndex: phys,
            totalUnits: engine.physicalPageCount,
            comicAnchor: anchor,
            updateLastReadDate: updateLastReadDate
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
        if isDoubleSpreadActive {
            let groups = spreadGroups
            let nextSpread = activeSpreadIndex + 1
            if groups.indices.contains(nextSpread), let target = groups[nextSpread].first {
                selectVirtualPage(target.index)
            }
        } else if currentVirtualIndex + 1 < virtualPages.count {
            selectVirtualPage(currentVirtualIndex + 1)
        }
    }

    private func goPreviousPage() {
        if isDoubleSpreadActive {
            let groups = spreadGroups
            let prevSpread = activeSpreadIndex - 1
            if groups.indices.contains(prevSpread), let target = groups[prevSpread].first {
                selectVirtualPage(target.index)
            }
        } else if currentVirtualIndex > 0 {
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
            if store.preferences.enableHapticFeedback {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            showToast("已取消第 \(phys + 1) 页书签")
        } else {
            let newId = UUID()
            let vPage = currentVirtualPage ?? VirtualComicPage(index: phys, physicalPageIndex: phys, half: .full)
            var savedClipName: String? = nil
            if let cached = engine?.cachedImage(for: vPage, autoCrop: autoCrop) {
                savedClipName = store.saveClippedPanelImage(cached, annotationId: newId, bookTitle: liveBookTitle, pageIndex: phys)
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
                let currentTitle = liveBookTitle
                Task { @MainActor in
                    if let loaded = await engine.loadImage(for: vPage, autoCrop: crop),
                       let clipName = store.saveClippedPanelImage(loaded, annotationId: newId, bookTitle: currentTitle, pageIndex: phys),
                       var current = store.annotations.first(where: { $0.id == newId }) {
                        current.clippedImageName = clipName
                        store.upsertAnnotation(current)
                    }
                }
            }
            if store.preferences.enableHapticFeedback {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            showToast("已收藏第 \(phys + 1) 页到笔记")
        }
    }
}
