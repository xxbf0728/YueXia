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
    private struct ContinuousScrollTarget: Equatable {
        let token = UUID()
        let virtualIndex: Int
        let animated: Bool
    }

    private struct ContinuousSpreadGroup: Identifiable {
        let id: String
        let pages: [VirtualComicPage]
    }

    @State private var continuousScrolledGroupId: String?
    @State private var continuousScrollTarget: ContinuousScrollTarget?
    @State private var isReaderReady = false
    @State private var suppressScrollTrackingToken: UUID?
    @State private var loadedImages: [String: UIImage] = [:]
    @State private var loadingPageIds: Set<String> = []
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
    @State private var bookForMetadata: BookItem?

    @State private var toastMessage: String? = nil
    @State private var toastDismissTask: Task<Void, Never>? = nil

    @State private var readingStartDate: Date = .now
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
        .sheet(isPresented: $showingConfigSheet) {
            panelsConfigSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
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
        if scrollDirection == .vertical || direction == .verticalWebtoon {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(virtualPages) { vPage in
                            ComicWebtoonPageCell(
                                vPage: vPage,
                                pageWidth: size.width,
                                image: resolvedImage(for: vPage),
                                onEnsureLoad: {
                                    ensureImageLoaded(for: vPage)
                                },
                                onAppear: {
                                    ensureImageLoaded(for: vPage)
                                    currentVirtualIndex = vPage.index
                                    preloadNeighborhood(around: vPage.index)
                                    engine?.prefetchAround(virtualIndex: vPage.index, in: virtualPages, autoCrop: autoCrop)
                                    saveComicProgress(virtualIndex: vPage.index)
                                },
                                onTapCenter: { toggleControls() },
                                onLoupeChanged: { info in
                                    if let info, let img = resolvedImage(for: vPage) {
                                        loupeState = (img, info.0, info.1)
                                    } else {
                                        loupeState = nil
                                    }
                                }
                            )
                            .id(vPage.index)
                        }
                    }
                }
                .onAppear {
                    proxy.scrollTo(currentVirtualIndex, anchor: .top)
                }
            }
        } else {
            let groups = spreadGroups
            let displayGroups = (direction == .rightToLeft) ? Array(groups.reversed()) : groups
            let selectedGroupId = groups.indices.contains(activeSpreadIndex) ? (groups[activeSpreadIndex].first?.id ?? "") : ""

            if displayGroups.isEmpty {
                ProgressView()
                    .tint(.white)
                    .frame(width: size.width, height: size.height)
            } else {
                switch pageTransition {
                case .continuous:
                    let continuousItems = displayGroups.compactMap { group -> ContinuousSpreadGroup? in
                        guard let firstId = group.first?.id else { return nil }
                        return ContinuousSpreadGroup(id: firstId, pages: group)
                    }

                    ScrollViewReader { proxy in
                        let syncInitialScroll: () -> Void = {
                            guard let initialId = spreadGroupId(forVirtualIndex: currentVirtualIndex, in: groups) else {
                                suppressScrollTrackingToken = nil
                                return
                            }
                            let token = UUID()
                            suppressScrollTrackingToken = token
                            continuousScrolledGroupId = initialId
                            proxy.scrollTo(initialId, anchor: .center)
                            Task { @MainActor in
                                await Task.yield()
                                proxy.scrollTo(initialId, anchor: .center)
                                try? await Task.sleep(for: .milliseconds(80))
                                if suppressScrollTrackingToken == token {
                                    suppressScrollTrackingToken = nil
                                }
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 4) {
                                ForEach(continuousItems) { item in
                                    spreadView(for: item.pages, size: size)
                                        .frame(width: size.width, height: size.height)
                                        .id(item.id)
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .scrollPosition(id: $continuousScrolledGroupId, anchor: .center)
                        .onAppear {
                            syncInitialScroll()
                        }
                        .task(id: displayGroups.count) {
                            syncInitialScroll()
                        }
                        .onDisappear {
                            suppressScrollTrackingToken = nil
                        }
                        .onChange(of: continuousScrolledGroupId) { _, newId in
                            guard suppressScrollTrackingToken == nil,
                                  let newId,
                                  let target = virtualPages.first(where: { $0.id == newId }) else {
                                return
                            }
                            handleContinuousUserScroll(to: target.index)
                        }
                        .onChange(of: continuousScrollTarget) { _, target in
                            guard let target,
                                  let targetId = spreadGroupId(forVirtualIndex: target.virtualIndex, in: groups) else {
                                return
                            }
                            let token = UUID()
                            suppressScrollTrackingToken = token
                            if target.animated {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(targetId, anchor: .center)
                                }
                                Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(300))
                                    if suppressScrollTrackingToken == token {
                                        suppressScrollTrackingToken = nil
                                    }
                                }
                            } else {
                                continuousScrolledGroupId = targetId
                                proxy.scrollTo(targetId, anchor: .center)
                                Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(80))
                                    if suppressScrollTrackingToken == token {
                                        suppressScrollTrackingToken = nil
                                    }
                                }
                            }
                        }
                    }
                case .pageCurl:
                    let visualIndex = displayGroups.firstIndex(where: { $0.first?.id == selectedGroupId }) ?? 0
                    ComicPageCurlView(
                        itemCount: displayGroups.count,
                        currentIndex: visualIndex,
                        onPageChanged: { newVisualIdx in
                            if displayGroups.indices.contains(newVisualIdx),
                               let target = displayGroups[newVisualIdx].first {
                                selectVirtualPage(target.index)
                            }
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
                case .paged:
                    TabView(selection: Binding(
                        get: { selectedGroupId },
                        set: { newId in
                            if let target = virtualPages.first(where: { $0.id == newId }) {
                                selectVirtualPage(target.index)
                            }
                        }
                    )) {
                        ForEach(displayGroups, id: \.first?.id) { group in
                            spreadView(for: group, size: size)
                                .tag(group.first?.id ?? "")
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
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
        ComicPageSlotView(
            engine: engine,
            vPage: vPage,
            autoCrop: autoCrop,
            fitMode: fitMode,
            tapZonesEnabled: store.preferences.comicTapZonesEnabled,
            size: size,
            onTapLeftEdge: {
                if direction == .rightToLeft { goNextPage() } else { goPreviousPage() }
            },
            onTapRightEdge: {
                if direction == .rightToLeft { goPreviousPage() } else { goNextPage() }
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
                if store.preferences.showComicReadingTimer {
                    ComicTimerLabel(startDate: readingStartDate)
                }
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
                        showingConfigSheet = true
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

    private var isMangaPresetActive: Bool {
        scrollDirection == .horizontal && direction == .rightToLeft && pageTransition == .paged && pageCountMode == .single
    }

    private var isWebtoonPresetActive: Bool {
        scrollDirection == .vertical || direction == .verticalWebtoon
    }

    private var isDoublePagePresetActive: Bool {
        scrollDirection == .horizontal && pageCountMode == .double
    }

    private var panelsConfigSheet: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        presetCapsuleButton(
                            title: "日漫分页",
                            systemImage: "book.pages",
                            isActive: isMangaPresetActive
                        ) {
                            applyComicPreset(.manga)
                        }

                        presetCapsuleButton(
                            title: "条漫竖滑",
                            systemImage: "arrow.up.and.down.text.horizontal",
                            isActive: isWebtoonPresetActive
                        ) {
                            applyComicPreset(.webtoon)
                        }

                        presetCapsuleButton(
                            title: "双页跨页",
                            systemImage: "rectangle.split.2x1",
                            isActive: isDoublePagePresetActive
                        ) {
                            applyComicPreset(.doublePage)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section("翻页与布局") {
                    Picker("翻页方式", selection: Binding(
                        get: { pageTransition },
                        set: { newVal in
                            pageTransition = newVal
                            store.preferences.comicPageTransition = newVal
                            store.saveDatabase()
                        }
                    )) {
                        ForEach(ComicPageTransition.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker("阅读方向", selection: Binding(
                        get: { direction },
                        set: { newDir in
                            let wasVertical = (scrollDirection == .vertical || direction == .verticalWebtoon)
                            direction = newDir
                            if newDir == .verticalWebtoon {
                                scrollDirection = .vertical
                                if dockPosition == .bottom {
                                    dockPosition = .right
                                    isThumbGridExpanded = false
                                }
                            } else {
                                scrollDirection = .horizontal
                                lastHorizontalDirection = newDir
                                if wasVertical && dockPosition == .right {
                                    dockPosition = .bottom
                                    isThumbGridExpanded = false
                                }
                            }
                            store.preferences.comicDockPosition = dockPosition
                            store.saveDatabase()
                            splitDoublePage = effectiveSplitDoublePage(for: pageCountMode, isPortrait: currentIsPortrait)
                            persistBookComicPrefs()
                            Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
                        }
                    )) {
                        ForEach(ComicReadingDirection.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker("排版页数", selection: Binding(
                        get: { pageCountMode },
                        set: { newMode in
                            pageCountMode = newMode
                            store.preferences.comicPageCountMode = newMode
                            store.saveDatabase()
                            splitDoublePage = effectiveSplitDoublePage(for: newMode, isPortrait: currentIsPortrait)
                            persistBookComicPrefs()
                            Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
                        }
                    )) {
                        ForEach(ComicPageCountMode.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker("画面适配", selection: Binding(
                        get: { fitMode },
                        set: { newFit in
                            fitMode = newFit
                            persistBookComicPrefs()
                        }
                    )) {
                        ForEach(ComicFitMode.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker("缩略图位置", selection: Binding(
                        get: { dockPosition },
                        set: { newPos in
                            isThumbGridExpanded = false
                            dockPosition = newPos
                            store.preferences.comicDockPosition = newPos
                            store.saveDatabase()
                        }
                    )) {
                        ForEach(ComicDockPosition.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                }

                Section("画面与显示") {
                    Toggle("智能切白边", isOn: Binding(
                        get: { autoCrop },
                        set: { newVal in
                            autoCrop = newVal
                            loadedImages.removeAll()
                            loadingPageIds.removeAll()
                            persistBookComicPrefs()
                            preloadNeighborhood(around: currentVirtualIndex)
                        }
                    ))

                    Toggle("夜间反色", isOn: Binding(
                        get: { imageFilter == .invert },
                        set: { isOn in
                            let nextFilter: ComicImageFilter = isOn ? .invert : .none
                            imageFilter = nextFilter
                            store.preferences.comicImageFilter = nextFilter
                            store.saveDatabase()
                        }
                    ))

                    Picker("背景颜色", selection: Binding(
                        get: { store.preferences.comicBackgroundHex },
                        set: { hex in
                            store.preferences.comicBackgroundHex = hex
                            store.saveDatabase()
                        }
                    )) {
                        Text("黑色").tag("#000000")
                        Text("深灰").tag("#1C1D22")
                        Text("白色").tag("#F5F5F5")
                    }
                    .pickerStyle(.menu)

                    Toggle("点击左右边缘翻页", isOn: Binding(
                        get: { store.preferences.comicTapZonesEnabled },
                        set: { newVal in
                            store.preferences.comicTapZonesEnabled = newVal
                            store.saveDatabase()
                        }
                    ))

                    Toggle("显示阅读时间", isOn: Binding(
                        get: { store.preferences.showComicReadingTimer },
                        set: { newVal in
                            store.preferences.showComicReadingTimer = newVal
                            store.saveDatabase()
                        }
                    ))

                    if let onSwitchToPDFDocument {
                        Button {
                            showingConfigSheet = false
                            onSwitchToPDFDocument()
                        } label: {
                            Label("切换文档模式", systemImage: "doc.text")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .comicConfigSoftTopEdge()
            .navigationTitle("阅读配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        showingConfigSheet = false
                    } label: {
                        Image(systemName: "xmark")
                    }
                }
            }
        }
    }

    private func presetCapsuleButton(
        title: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .padding(.horizontal, 6)
                .background(
                    isActive ? Color.accentColor : Color.secondary.opacity(0.16),
                    in: Capsule()
                )
                .foregroundStyle(isActive ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Engine & State Helpers

    private enum ComicPreset {
        case manga
        case western
        case webtoon
        case doublePage
    }

    private func applyComicPreset(_ preset: ComicPreset) {
        switch preset {
        case .manga:
            direction = .rightToLeft
            lastHorizontalDirection = .rightToLeft
            scrollDirection = .horizontal
            pageTransition = .paged
            pageCountMode = .single
            fitMode = .fitScreen
            dockPosition = .bottom
        case .western:
            direction = .leftToRight
            lastHorizontalDirection = .leftToRight
            scrollDirection = .horizontal
            pageTransition = .paged
            pageCountMode = .single
            fitMode = .fitScreen
            dockPosition = .bottom
        case .webtoon:
            direction = .verticalWebtoon
            scrollDirection = .vertical
            pageTransition = .continuous
            pageCountMode = .single
            fitMode = .fitWidth
            dockPosition = .right
        case .doublePage:
            direction = lastHorizontalDirection
            scrollDirection = .horizontal
            pageTransition = .paged
            pageCountMode = .double
            fitMode = .fitScreen
            dockPosition = .bottom
        }
        splitDoublePage = effectiveSplitDoublePage(for: pageCountMode, isPortrait: currentIsPortrait)
        store.preferences.comicPageTransition = pageTransition
        store.preferences.comicPageCountMode = pageCountMode
        store.preferences.comicDockPosition = dockPosition
        store.saveDatabase()
        persistBookComicPrefs()
        Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
    }

    private func reverseReadingDirection() {
        if scrollDirection == .vertical || direction == .verticalWebtoon {
            let nextDir: ComicReadingDirection = (lastHorizontalDirection == .rightToLeft) ? .leftToRight : .rightToLeft
            direction = nextDir
            lastHorizontalDirection = nextDir
            scrollDirection = .horizontal
            dockPosition = .bottom
            store.preferences.comicDockPosition = .bottom
            store.saveDatabase()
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
        scrollDirection = (direction == .verticalWebtoon) ? .vertical : .horizontal
        fitMode = book.comicFitMode ?? store.preferences.defaultComicFitMode
        autoCrop = book.comicAutoCrop ?? store.preferences.comicAutoCropMargins
        pageTransition = store.preferences.comicPageTransition
        pageCountMode = store.preferences.comicPageCountMode
        dockPosition = (scrollDirection == .vertical && store.preferences.comicDockPosition == .bottom)
            ? .right
            : store.preferences.comicDockPosition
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
                if let img = await created.loadImage(for: vPage, autoCrop: autoCrop) {
                    loadedImages[vPage.id] = img
                }
                if isDoubleSpreadActive {
                    let groups = spreadGroups
                    if let group = groups.first(where: { $0.contains(where: { $0.id == vPage.id }) }) {
                        for p in group where p.id != vPage.id {
                            if let img = await created.loadImage(for: p, autoCrop: autoCrop) {
                                loadedImages[p.id] = img
                            }
                        }
                    }
                }
            }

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
        if pageTransition == .continuous && scrollDirection == .horizontal {
            continuousScrollTarget = ContinuousScrollTarget(virtualIndex: currentVirtualIndex, animated: false)
        }
        preloadNeighborhood(around: currentVirtualIndex)
        engine.prefetchAround(virtualIndex: currentVirtualIndex, in: pages, autoCrop: autoCrop)
    }

    private func selectVirtualPage(_ index: Int, animated: Bool = true) {
        guard !virtualPages.isEmpty else { return }
        let clamped = max(0, min(index, virtualPages.count - 1))
        currentVirtualIndex = clamped
        if pageTransition == .continuous && scrollDirection == .horizontal {
            continuousScrollTarget = ContinuousScrollTarget(virtualIndex: clamped, animated: animated)
        }
        preloadNeighborhood(around: clamped)
        engine?.prefetchAround(virtualIndex: clamped, in: virtualPages, autoCrop: autoCrop)
        saveComicProgress(virtualIndex: clamped)
    }

    private func handleContinuousUserScroll(to index: Int) {
        guard virtualPages.indices.contains(index), index != currentVirtualIndex else { return }
        currentVirtualIndex = index
        preloadNeighborhood(around: index)
        engine?.prefetchAround(virtualIndex: index, in: virtualPages, autoCrop: autoCrop)
        saveComicProgress(virtualIndex: index)
    }

    private func resolvedImage(for vPage: VirtualComicPage) -> UIImage? {
        loadedImages[vPage.id] ?? engine?.cachedImage(for: vPage, autoCrop: autoCrop)
    }

    private func preloadNeighborhood(around centerIndex: Int) {
        guard !virtualPages.isEmpty else { return }
        let isVerticalWebtoon = (scrollDirection == .vertical || direction == .verticalWebtoon)
        if isVerticalWebtoon {
            let lower = max(0, centerIndex - 2)
            let upper = min(virtualPages.count - 1, centerIndex + 4)
            for idx in lower...upper {
                ensureImageLoaded(for: virtualPages[idx])
            }
            if loadedImages.count > 18 {
                let keepLower = max(0, centerIndex - 6)
                let keepUpper = min(virtualPages.count - 1, centerIndex + 8)
                let keepIds = Set(virtualPages[keepLower...keepUpper].map(\.id))
                loadedImages = loadedImages.filter { keepIds.contains($0.key) }
            }
            return
        }

        guard let engine else { return }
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

    private func ensureImageLoaded(for vPage: VirtualComicPage) {
        if loadedImages[vPage.id] != nil { return }
        if let cached = engine?.cachedImage(for: vPage, autoCrop: autoCrop) {
            loadedImages[vPage.id] = cached
            return
        }
        guard !loadingPageIds.contains(vPage.id),
              let engine else { return }
        loadingPageIds.insert(vPage.id)
        Task {
            let img = await engine.loadImage(for: vPage, autoCrop: autoCrop)
            await MainActor.run {
                loadingPageIds.remove(vPage.id)
                if let img {
                    loadedImages[vPage.id] = img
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

private struct ComicWebtoonPageCell: View {
    let vPage: VirtualComicPage
    let pageWidth: CGFloat
    let image: UIImage?
    let onEnsureLoad: () -> Void
    let onAppear: () -> Void
    let onTapCenter: () -> Void
    let onLoupeChanged: ((CGPoint, CGPoint)?) -> Void

    var body: some View {
        Group {
            if let image {
                let aspect = image.size.width / max(1, image.size.height)
                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    WebtoonTouchOverlay(
                        onTapCenter: onTapCenter,
                        onLoupeChanged: onLoupeChanged
                    )
                }
                .aspectRatio(aspect, contentMode: .fit)
            } else {
                Rectangle()
                    .fill(Color.clear)
                    .frame(width: pageWidth, height: max(460, pageWidth * 1.4))
                    .overlay(ProgressView().tint(.white))
            }
        }
        .onAppear(perform: onAppear)
        .task(id: vPage.id) {
            onEnsureLoad()
        }
    }
}

/// UIKit gesture overlay for Webtoon mode so ScrollView vertical scrolling is never blocked
/// by SwiftUI DragGesture(minimumDistance: 0), while supporting 40%x44% tap zone and long-press loupe.
private struct WebtoonTouchOverlay: UIViewRepresentable {
    let onTapCenter: () -> Void
    let onLoupeChanged: ((CGPoint, CGPoint)?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.32
        longPress.cancelsTouchesInView = false
        longPress.delegate = context.coordinator
        view.addGestureRecognizer(longPress)

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: WebtoonTouchOverlay

        init(parent: WebtoonTouchOverlay) {
            self.parent = parent
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            let screenBounds = view.window?.bounds ?? view.bounds
            let ptInWindow = gesture.location(in: view.window)
            let nx = ptInWindow.x / max(1, screenBounds.width)
            let ny = ptInWindow.y / max(1, screenBounds.height)
            if nx >= 0.30 && nx <= 0.70 && ny >= 0.28 && ny <= 0.72 {
                parent.onTapCenter()
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began, .changed:
                let pt = gesture.location(in: view)
                let ptInWin = gesture.location(in: view.window)
                let nx = max(0, min(1, pt.x / max(1, view.bounds.width)))
                let ny = max(0, min(1, pt.y / max(1, view.bounds.height)))
                parent.onLoupeChanged((CGPoint(x: nx, y: ny), ptInWin))
            default:
                parent.onLoupeChanged(nil)
            }
        }
    }
}

private struct ComicPageCurlView: UIViewControllerRepresentable {
    let itemCount: Int
    let currentIndex: Int
    let onPageChanged: (Int) -> Void
    let pageBuilder: (Int) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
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
                if abs(velocity.y) > abs(velocity.x) * 1.15 {
                    return false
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

private extension View {
    @ViewBuilder
    func comicConfigSoftTopEdge() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
                .scrollEdgeEffectStyle(.soft, for: .top)
                .toolbarBackground(.hidden, for: .navigationBar)
        } else {
            self
                .toolbarBackground(.hidden, for: .navigationBar)
        }
        #else
        self
            .toolbarBackground(.hidden, for: .navigationBar)
        #endif
    }
}
