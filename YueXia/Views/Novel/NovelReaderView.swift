import SwiftUI
import UIKit

struct NovelReaderView: View {
    @Environment(LibraryStore.self) private var store
    let book: BookItem
    let initialChapterIndex: Int?
    let initialCharOffset: Int?
    var focusAnnotationId: UUID? = nil
    let onClose: () -> Void

    @State private var fullText: String = ""
    @State private var fullNSText: NSString?
    @State private var chapterCache: [Int: String] = [:]
    @State private var currentChapterText: String = ""
    @State private var chapters: [ChapterItem] = []
    @State private var currentChapterIndex: Int = 0
    @State private var targetCharOffset: Int?
    @State private var targetPageIndex: Int? = nil
    @State private var loadFailed = false
    @State private var isLossyPreview = false
    @State private var isLoadingBook: Bool = true

    @State private var showControls = false
    @State private var bottomPanelMode: NovelBottomPanelMode = .none
    @State private var showingDrawer = false
    @State private var showingRulesSheet = false
    @State private var showingSearchSheet = false
    @State private var showingShareSheet = false
    @State private var searchQuery = ""
    @State private var searchResults: [ChapterSearchHit] = []
    @State private var isSearching = false
    @State private var bookForMetadata: BookItem?

    @State private var pageInChapter = 0
    @State private var totalPagesInChapter = 1
    @State private var currentOffsetInChapter = 0
    @State private var overallProgress: Double = 0
    @State private var currentTimeText = ""
    @State private var batteryLevel: Float = 1.0
    @State private var chapterPrefetchTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var rulesReloadTask: Task<Void, Never>?
    @State private var layoutCache = NovelChapterLayoutCache(maxEntries: 5)

    private static let clockFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    @State private var loadedEncodingRaw: UInt?
    @State private var chapterEditSession: NovelChapterEditSession?
    @State private var txtNavigationToken: UUID = UUID()
    @State private var activeHighlightBubble: HighlightBubblePayload?
    @State private var editingNoteAnnotation: AnnotationItem?

    private var liveBookTitle: String {
        store.books.first(where: { $0.id == book.id })?.title ?? book.title
    }

    private var isDarkTheme: Bool {
        store.preferences.isActiveThemeDark
    }

    private var isFullScreenCurlMode: Bool {
        store.preferences.pageTurnStyle == .curl
    }

    private var currentChapter: ChapterItem? {
        guard currentChapterIndex >= 0 && currentChapterIndex < chapters.count else { return nil }
        return chapters[currentChapterIndex]
    }

    private var textProcessingSignature: NovelTextProcessingSignature {
        NovelTextProcessingSignature(preferences: store.preferences)
    }

    private var displayChapterTitle: String? {
        currentChapter.map {
            TxtTextProcessor.convertScript($0.title, mode: store.preferences.novelScriptConversion)
        }
    }

    private var currentChapterAnnotations: [AnnotationItem] {
        store.annotations(for: book.id).filter { $0.chapterIndex == currentChapterIndex }
    }

    private var currentPageBookmark: AnnotationItem? {
        let chapterBookmarks = store.annotations(for: book.id).filter {
            $0.kind == .bookmark && $0.chapterIndex == currentChapterIndex
        }
        guard !chapterBookmarks.isEmpty else { return nil }

        if totalPagesInChapter <= 1 {
            return chapterBookmarks.first(where: {
                $0.pageIndex == nil || $0.pageIndex == 0 || ($0.rangeLocation ?? 0) <= 200
            }) ?? chapterBookmarks.first
        }

        if let exactPageMatch = chapterBookmarks.first(where: { $0.pageIndex == pageInChapter }) {
            return exactPageMatch
        }

        let tolerance = 80
        return chapterBookmarks.first { item in
            guard item.pageIndex == nil else { return false }
            let loc = item.rangeLocation ?? 0
            return abs(loc - currentOffsetInChapter) <= tolerance || (loc == 0 && pageInChapter == 0)
        }
    }

    private var isBookmarkedHere: Bool {
        currentPageBookmark != nil
    }

    private var currentChapterFraction: Double {
        if store.preferences.pageTurnStyle == .scroll {
            let totalLen = (currentChapterText as NSString).length
            guard totalLen > 1 else { return 0 }
            return min(1.0, max(0.0, Double(currentOffsetInChapter) / Double(totalLen - 1)))
        }
        guard totalPagesInChapter > 1 else { return 0 }
        return min(1.0, max(0.0, Double(pageInChapter) / Double(totalPagesInChapter - 1)))
    }

    var body: some View {
        ZStack {
            store.preferences.activeBackgroundColor
                .ignoresSafeArea()

            if store.preferences.enablePaperTexture {
                Image(uiImage: PaperTextureGenerator.tileImage(isDark: isDarkTheme))
                    .resizable(resizingMode: .tile)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                if store.preferences.showReaderStatusBarHeader && !isFullScreenCurlMode {
                    subtleTopHeader
                }

                readerCanvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .popover(
                        item: $activeHighlightBubble,
                        attachmentAnchor: .rect(.rect(activeHighlightBubble?.anchorRect ?? CGRect(x: 180, y: 260, width: 2, height: 24))),
                        arrowEdge: .top
                    ) { payload in
                        highlightBubbleView(payload: payload)
                            .presentationCompactAdaptation(.popover)
                    }

                if store.preferences.showReaderStatusBarHeader && !isFullScreenCurlMode {
                    subtleBottomFooter
                }
            }
            .ignoresSafeArea(edges: isFullScreenCurlMode ? .all : [])

            if showControls && !showingDrawer {
                controlsOverlay
            }

            sideDrawerLayer
                .zIndex(20)
        }
        .preferredColorScheme(isDarkTheme ? .dark : .light)
        .statusBarHidden(!showControls && !showingDrawer && chapterEditSession == nil)
        .keepScreenAwake(store.preferences.keepScreenAwakeWhileReading)
        .task {
            while !Task.isCancelled {
                updateClockAndBattery()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .task {
            await loadBookContent()
        }
        .alert("无法读取小说", isPresented: $loadFailed) {
            Button("重试") { Task { await loadBookContent() } }
            Button("返回书架", role: .cancel, action: onClose)
        } message: { Text("文件为空或无法读取，原阅读进度已保留。") }
        .onChange(of: textProcessingSignature) { _, _ in
            guard !isLoadingBook else { return }
            reprocessCurrentChapterPreservingPosition()
        }
        .onDisappear {
            chapterPrefetchTask?.cancel()
            searchTask?.cancel()
            rulesReloadTask?.cancel()
            layoutCache.clear()
            UIDevice.current.isBatteryMonitoringEnabled = false
        }
        .sheet(isPresented: $showingRulesSheet) {
            TxtChapterRulesSheet(
                fullText: fullText,
                currentEncodingRaw: book.txtEncodingRaw ?? String.Encoding.utf8.rawValue,
                currentConfig: book.txtRuleConfig ?? TxtChapterRuleConfig()
            ) { newEncodingRaw, newConfig, segmented in
                applyNewTxtRules(encodingRaw: newEncodingRaw, config: newConfig, newChapters: segmented)
            }
            .preferredColorScheme(isDarkTheme ? .dark : .light)
        }
        .sheet(isPresented: $showingSearchSheet) {
            novelSearchSheet
                .preferredColorScheme(isDarkTheme ? .dark : .light)
        }
        .sheet(isPresented: $showingShareSheet) {
            ShareSheet(items: [store.fileURL(for: book)])
                .preferredColorScheme(isDarkTheme ? .dark : .light)
        }
        .sheet(item: $editingNoteAnnotation) { item in
            AnnotationEditorSheet(annotation: item)
                .environment(store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(isDarkTheme ? .dark : .light)
        }
        .sheet(item: $bookForMetadata) { b in
            BookMetadataEditorSheet(book: b)
                .preferredColorScheme(isDarkTheme ? .dark : .light)
        }
        .fullScreenCover(item: $chapterEditSession) { session in
            NovelChapterEditorView(
                chapterTitle: session.chapterTitle,
                initialText: session.initialText,
                initialScrollFraction: session.initialScrollFraction,
                initialAnchorText: session.initialAnchorText,
                onSave: { editedText in
                    try await saveEditedChapterText(
                        chapterIndex: session.chapterIndex,
                        editedText: editedText
                    )
                    chapterEditSession = nil
                },
                onCancel: {
                    chapterEditSession = nil
                }
            )
            .environment(store)
            .preferredColorScheme(isDarkTheme ? .dark : .light)
        }
    }

    // MARK: - Compact Left Side TOC Drawer

    private func openDrawer() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            showControls = false
            bottomPanelMode = .none
            showingDrawer = true
        }
    }

    private func closeDrawer() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            showingDrawer = false
        }
    }

    private var sideDrawerLayer: some View {
        GeometryReader { geo in
            let drawerWidth = min(geo.size.width * 0.74, 300)

            ZStack(alignment: .leading) {
                if showingDrawer {
                    Color.black
                        .opacity(0.42)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            closeDrawer()
                        }
                        .transition(.opacity)

                    TxtChapterDrawerView(
                        book: book,
                        chapters: $chapters,
                        currentChapterIndex: currentChapterIndex,
                        onSelectChapter: { idx in
                            jumpToChapter(idx, offset: 0)
                        },
                        onSelectAnnotation: { ann in
                            jumpToChapter(ann.chapterIndex ?? currentChapterIndex, offset: ann.rangeLocation ?? 0)
                        },
                        onOpenRulesSheet: { showingRulesSheet = true },
                        onChapterMerged: { mergedIndex in
                            chapterCache = [:]
                            layoutCache.clear()
                            if mergedIndex < currentChapterIndex {
                                currentChapterIndex = max(0, min(currentChapterIndex - 1, max(0, chapters.count - 1)))
                                updateCurrentChapterText()
                                saveReadingProgress(offsetInChapter: currentOffsetInChapter)
                            } else if mergedIndex == currentChapterIndex {
                                currentChapterIndex = max(0, min(currentChapterIndex - 1, max(0, chapters.count - 1)))
                                targetCharOffset = 0
                                targetPageIndex = nil
                                currentOffsetInChapter = 0
                                txtNavigationToken = UUID()
                                updateCurrentChapterText()
                                saveReadingProgress(offsetInChapter: 0)
                            } else if mergedIndex == currentChapterIndex + 1 {
                                updateCurrentChapterText()
                                saveReadingProgress(offsetInChapter: currentOffsetInChapter)
                            } else {
                                saveReadingProgress(offsetInChapter: currentOffsetInChapter)
                            }
                        },
                        onClose: { closeDrawer() }
                    )
                    .environment(store)
                    .environment(\.colorScheme, isDarkTheme ? .dark : .light)
                    .preferredColorScheme(isDarkTheme ? .dark : .light)
                    .frame(width: drawerWidth)
                    .frame(maxHeight: .infinity)
                    .transition(.move(edge: .leading))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .animation(.spring(response: 0.32, dampingFraction: 0.88), value: showingDrawer)
        }
        .allowsHitTesting(showingDrawer)
    }

    // MARK: - 4-Corner Header & Footer

    private var subtleTopHeader: some View {
        HStack(spacing: 8) {
            Text(liveBookTitle)
                .lineLimit(1)
            Spacer(minLength: 12)
            HStack(spacing: 0) {
                if isBookmarkedHere && !isLoadingBook {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.85, green: 0.34, blue: 0.30))
                        .padding(.trailing, 6)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
                HStack(spacing: 5) {
                    Text(currentTimeText)
                        .monospacedDigit()
                    batteryIcon
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .animation(.easeInOut(duration: 0.2), value: isBookmarkedHere)
        }
        .font(.system(size: 12.5, weight: .regular))
        .foregroundStyle(store.preferences.activeHeaderFooterColor)
        .padding(.horizontal, CGFloat(store.preferences.novelHorizontalMargin))
        .padding(.top, 6)
        .padding(.bottom, 2)
        .opacity(showControls ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: showControls)
    }

    private var subtleBottomFooter: some View {
        GeometryReader { geo in
            HStack(spacing: 8) {
                Text(displayChapterTitle ?? liveBookTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: max(0, geo.size.width * 0.72), alignment: .leading)
                Spacer(minLength: 8)
                Text(footerProgressText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 22)
        .font(.system(size: 12.5, weight: .regular))
        .foregroundStyle(store.preferences.activeHeaderFooterColor)
        .padding(.horizontal, CGFloat(store.preferences.novelHorizontalMargin))
        .padding(.top, 2)
        .padding(.bottom, 6)
        .opacity(showControls ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: showControls)
    }

    private var novelPageChromeInfo: NovelPageChromeInfo {
        NovelPageChromeInfo(
            showHeaderFooter: store.preferences.showReaderStatusBarHeader,
            isChromeHidden: showControls,
            bookTitle: liveBookTitle,
            chapterTitle: displayChapterTitle ?? liveBookTitle,
            timeText: currentTimeText,
            batterySymbolName: batterySymbolName,
            isBookmarked: isBookmarkedHere && !isLoadingBook,
            footerProgressMode: store.preferences.novelFooterProgressMode,
            chapterIndex: currentChapterIndex,
            totalChapters: max(1, chapters.count),
            totalBookChars: max(1, fullNSText?.length ?? currentChapterText.count),
            currentChapterChars: max(1, currentChapterText.count),
            headerFooterUIColor: store.preferences.activeHeaderFooterUIColor
        )
    }

    private var footerProgressText: String {
        switch store.preferences.novelFooterProgressMode {
        case .bookPercentage:
            return String(format: "%.2f%%", min(100.0, max(0.0, overallProgress * 100.0)))
        case .chapterPages:
            return "\(pageInChapter + 1)/\(max(1, totalPagesInChapter)) 页"
        case .bookPages:
            let est = bookPageEstimate
            return "\(est.current)/\(est.total) 页"
        }
    }

    private var bookPageEstimate: (current: Int, total: Int) {
        let totalChars = max(1, fullNSText?.length ?? currentChapterText.count)
        let chapterChars = max(1, currentChapterText.count)
        let avgCharsPerPage = max(120.0, Double(chapterChars) / Double(max(1, totalPagesInChapter)))
        let totalPages = max(1, Int(ceil(Double(totalChars) / avgCharsPerPage)))
        let currentPage = max(1, min(totalPages, Int(round(overallProgress * Double(max(0, totalPages - 1)))) + 1))
        return (currentPage, totalPages)
    }

    private var batterySymbolName: String {
        let pct = batteryLevel < 0 ? 1.0 : Double(batteryLevel)
        return pct > 0.8 ? "battery.100" : pct > 0.5 ? "battery.75" : pct > 0.25 ? "battery.50" : "battery.25"
    }

    private var batteryIcon: some View {
        Image(systemName: batterySymbolName)
    }

    @ViewBuilder
    private var readerCanvas: some View {
        if isLoadingBook {
            ProgressView("正在加载书籍...")
                .tint(store.preferences.activeTextColor)
                .foregroundStyle(store.preferences.activeTextColor.opacity(0.75))
        } else {
            SelectableNovelTextView(
                chapterText: currentChapterText,
                chapterTitle: displayChapterTitle,
                chapterIndex: currentChapterIndex,
                targetCharOffset: targetCharOffset,
                targetPageIndex: targetPageIndex,
                navigationToken: txtNavigationToken,
                annotations: currentChapterAnnotations,
                preferences: store.preferences,
                font: store.activeUIFont(size: CGFloat(store.preferences.novelFontSize)),
                chromeInfo: novelPageChromeInfo,
                onTapCenter: { toggleControls() },
                onRequestPreviousChapter: {
                    if currentChapterIndex > 0 {
                        jumpToChapter(currentChapterIndex - 1, offset: -1)
                    }
                },
                onRequestNextChapter: {
                    if currentChapterIndex + 1 < chapters.count {
                        jumpToChapter(currentChapterIndex + 1, offset: 0)
                    }
                },
                onOffsetChanged: { offset, page, total in
                    let clampedOffset = max(0, offset)
                    pageInChapter = page
                    totalPagesInChapter = max(1, total)
                    currentOffsetInChapter = clampedOffset
                    targetCharOffset = clampedOffset
                    targetPageIndex = nil
                    saveReadingProgress(offsetInChapter: clampedOffset)
                },
                onSelectionAction: { action, selectedText, range in
                    handleSelection(action: action, quote: selectedText, range: range)
                },
                onTapAnnotation: { tapped, anchorRect in
                    presentHighlightBubble(for: tapped, anchorRect: anchorRect)
                },
                isBookmarkedHere: isBookmarkedHere,
                onToggleBookmark: {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                        toggleBookmark()
                    }
                },
                layoutCache: layoutCache,
                adjacentChapterProvider: { idx in
                    guard idx >= 0 && idx < chapters.count else { return nil }
                    let chAnns = store.annotations(for: book.id).filter { $0.chapterIndex == idx }
                    return NovelAdjacentChapterPayload(
                        chapterIndex: idx,
                        chapter: chapters[idx],
                        cachedText: chapterCache[idx],
                        fullNSText: fullNSText,
                        annotations: chAnns
                    )
                }
            )
        }
    }

    // MARK: - Floating Liquid Glass Controls Overlay

    private var controlsOverlay: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { toggleControls() }

            VStack(spacing: 0) {
                floatingTopBar

                Spacer()

                NovelSettingsPanel(
                    panelMode: $bottomPanelMode,
                    currentChapterIndex: currentChapterIndex,
                    totalChapters: max(1, chapters.count),
                    currentChapterTitle: displayChapterTitle ?? liveBookTitle,
                    overallProgress: overallProgress,
                    currentPageInChapter: pageInChapter,
                    totalPagesInChapter: totalPagesInChapter,
                    chapterProgress: currentChapterFraction,
                    isScrollMode: store.preferences.pageTurnStyle == .scroll,
                    onOpenTOC: {
                        openDrawer()
                    },
                    onJumpToChapter: { idx in
                        jumpToChapter(idx, offset: 0)
                    },
                    onJumpToPageInChapter: { page in
                        jumpToPageInCurrentChapter(page)
                    },
                    onJumpToChapterProgress: { frac in
                        jumpToFractionInCurrentChapter(frac)
                    }
                )
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .transition(.opacity)
    }

    private var floatingTopBar: some View {
        LiquidGlassGroup {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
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
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 6)

                Menu {
                    Button {
                        showingSearchSheet = true
                    } label: {
                        Label("正文搜索", systemImage: "magnifyingglass")
                    }

                    Button {
                        triggerLightHaptic()
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                            toggleBookmark()
                        }
                    } label: {
                        Label(
                            isBookmarkedHere ? "移除书签" : "添加书签",
                            systemImage: isBookmarkedHere ? "bookmark.slash" : "bookmark"
                        )
                    }

                    Button {
                        beginEditingCurrentChapter()
                    } label: {
                        Label(isLossyPreview ? "编码异常，仅可预览" : "编辑文本", systemImage: "square.and.pencil")
                    }
                    .disabled(isLoadingBook || currentChapter == nil || isLossyPreview)

                    Button {
                        showingShareSheet = true
                    } label: {
                        Label("分享书籍", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .liquidGlassCircle(interactive: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 18)
        .background(
            LinearGradient(
                colors: [
                    store.preferences.activeBackgroundColor.opacity(0.84),
                    store.preferences.activeBackgroundColor.opacity(0.35),
                    .clear
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
        .environment(\.colorScheme, isDarkTheme ? .dark : .light)
    }

    // MARK: - Search Sheet

    private var novelSearchSheet: some View {
        NavigationStack {
            Group {
                if isSearching {
                    ProgressView("正在搜索正文...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView(
                        "搜索正文内容",
                        systemImage: "magnifyingglass",
                        description: Text("输入关键词快速定位相关章节与段落。")
                    )
                } else if searchResults.isEmpty {
                    ContentUnavailableView.search(text: searchQuery)
                } else {
                    List(searchResults) { hit in
                        Button {
                            jumpToSearchHit(hit)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(hit.chapterTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(hit.snippet)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("正文搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchQuery, prompt: "输入关键词搜索正文")
            .onSubmit(of: .search) {
                performBookSearch()
            }
            .onChange(of: searchQuery) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchResults = []
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) { showingSearchSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("搜索") {
                        performBookSearch()
                    }
                    .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - Logic

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
            if !showControls {
                bottomPanelMode = .none
            }
        }
    }

    private func updateClockAndBattery() {
        currentTimeText = Self.clockFormatter.string(from: Date())
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryLevel = UIDevice.current.batteryLevel
    }

    @MainActor
    private func loadBookContent() async {
        isLoadingBook = true
        let fileURL = store.fileURL(for: book)
        let savedChapters = store.loadCachedChapters(for: book) ?? []

        if let loaded = try? await TxtParserService.shared.loadTextAsync(from: fileURL, preferredEncodingRaw: book.txtEncodingRaw),
           !loaded.text.isEmpty {
            isLossyPreview = loaded.isLossy
            let parsedChapters: [ChapterItem]
            if savedChapters.isEmpty {
                parsedChapters = await TxtParserService.shared.segmentChaptersAsync(
                    in: loaded.text,
                    config: book.txtRuleConfig ?? TxtChapterRuleConfig()
                )
                store.saveChapters(parsedChapters, for: book.id)
            } else {
                parsedChapters = savedChapters
            }
            fullText = loaded.text
            fullNSText = loaded.text as NSString
            loadedEncodingRaw = loaded.encodingRaw
            chapterCache = [:]
            layoutCache.clear()
            chapters = parsedChapters
        }
        guard !Task.isCancelled else { return }
        guard !chapters.isEmpty else { loadFailed = true; return }

        let startChapter = initialChapterIndex ?? book.currentChapterIndex
        currentChapterIndex = max(0, min(startChapter, max(0, chapters.count - 1)))
        let initialOff = initialCharOffset ?? book.currentCharOffset
        targetCharOffset = initialOff
        targetPageIndex = nil
        currentOffsetInChapter = max(0, initialOff)
        txtNavigationToken = UUID()
        updateCurrentChapterText()
        isLoadingBook = false
        saveReadingProgress(offsetInChapter: max(0, targetCharOffset ?? 0))
    }

    private func updateCurrentChapterText() {
        let rawText: String
        if let cached = chapterCache[currentChapterIndex] {
            rawText = cached
        } else if let ch = currentChapter, let nsText = fullNSText {
            let slice = TxtParserService.shared.chapterText(fromNS: nsText, chapter: ch)
            chapterCache[currentChapterIndex] = slice
            rawText = slice
        } else {
            rawText = ""
        }
        currentChapterText = TxtTextProcessor.process(
            rawText,
            preferences: store.preferences,
            chapterTitle: currentChapter?.title
        )

        // Keep cache bounded and prefetch adjacent chapters lazily
        if chapterCache.count > 16 {
            let keepRange = (currentChapterIndex - 4)...(currentChapterIndex + 4)
            chapterCache = chapterCache.filter { keepRange.contains($0.key) }
        }
        prefetchAdjacentChapters(around: currentChapterIndex)
    }

    private func reprocessCurrentChapterPreservingPosition() {
        let oldText = currentChapterText
        let oldOffset = max(0, currentOffsetInChapter)
        let oldLength = (oldText as NSString).length
        let oldFraction: Double = oldLength > 1 ? min(1.0, max(0.0, Double(oldOffset) / Double(oldLength - 1))) : 0

        let rawText: String
        if let cached = chapterCache[currentChapterIndex] {
            rawText = cached
        } else if let ch = currentChapter, let nsText = fullNSText {
            let slice = TxtParserService.shared.chapterText(fromNS: nsText, chapter: ch)
            chapterCache[currentChapterIndex] = slice
            rawText = slice
        } else {
            rawText = ""
        }

        let newText = TxtTextProcessor.process(
            rawText,
            preferences: store.preferences,
            chapterTitle: currentChapter?.title
        )
        let mappedOffset = locateMappedOffset(
            oldText: oldText,
            oldOffset: oldOffset,
            oldFraction: oldFraction,
            newText: newText,
            scriptMode: store.preferences.novelScriptConversion
        )

        currentChapterText = newText
        targetCharOffset = mappedOffset
        targetPageIndex = nil
        currentOffsetInChapter = mappedOffset
        txtNavigationToken = UUID()
        saveReadingProgress(offsetInChapter: mappedOffset)
    }

    private func locateMappedOffset(
        oldText: String,
        oldOffset: Int,
        oldFraction: Double,
        newText: String,
        scriptMode: NovelScriptConversion
    ) -> Int {
        let newNS = newText as NSString
        let newLength = newNS.length
        guard oldOffset > 0, newLength > 1 else { return 0 }

        let approxOffset = max(0, min(newLength - 1, Int(round(oldFraction * Double(newLength - 1)))))
        let oldNS = oldText as NSString
        let oldLength = oldNS.length
        guard oldLength > 0, oldOffset < oldLength else { return approxOffset }

        let searchRadius = 800
        let windowStart = max(0, approxOffset - searchRadius)
        let windowEnd = min(newLength, approxOffset + searchRadius)
        let windowRange = NSRange(location: windowStart, length: max(0, windowEnd - windowStart))

        // Extract a short non-whitespace same-line anchor near oldOffset
        let clampedStart = min(oldOffset, oldLength - 1)
        let lineRange = oldNS.lineRange(for: NSRange(location: clampedStart, length: 0))
        let anchorStart = max(lineRange.location, clampedStart)
        let anchorMaxLen = min(10, max(0, NSMaxRange(lineRange) - anchorStart))
        if anchorMaxLen >= 4 {
            let rawAnchor = oldNS.substring(with: NSRange(location: anchorStart, length: anchorMaxLen))
                .components(separatedBy: .whitespacesAndNewlines)
                .joined()
            if (rawAnchor as NSString).length >= 4 {
                var candidates: [String] = []
                let converted = TxtTextProcessor.convertScript(rawAnchor, mode: scriptMode)
                candidates.append(converted)
                if scriptMode == .none {
                    candidates.append(TxtTextProcessor.convertScript(rawAnchor, mode: .toSimplified))
                    candidates.append(TxtTextProcessor.convertScript(rawAnchor, mode: .toTraditional))
                }
                if rawAnchor != converted {
                    candidates.append(rawAnchor)
                }

                for candidate in candidates {
                    let match = newNS.range(of: candidate, options: [], range: windowRange)
                    if match.location != NSNotFound {
                        return match.location
                    }
                }
            }
        }

        return approxOffset
    }

    private func prefetchAdjacentChapters(around index: Int) {
        guard let nsText = fullNSText else { return }
        let indices = [index - 1, index + 1].filter {
            $0 >= 0 && $0 < chapters.count && chapterCache[$0] == nil
        }
        guard !indices.isEmpty else { return }
        let targets = indices.map { ($0, chapters[$0]) }
        chapterPrefetchTask?.cancel()
        chapterPrefetchTask = Task.detached(priority: .utility) {
            var sliced: [(Int, String)] = []
            for (idx, ch) in targets {
                guard !Task.isCancelled else { return }
                sliced.append((idx, TxtParserService.shared.chapterText(fromNS: nsText, chapter: ch)))
            }
            guard !Task.isCancelled else { return }
            let finalSliced = sliced
            await MainActor.run {
                guard !Task.isCancelled else { return }
                for (idx, text) in finalSliced {
                    if self.chapterCache[idx] == nil {
                        self.chapterCache[idx] = text
                    }
                }
            }
        }
    }

    private func jumpToChapter(_ index: Int, offset: Int) {
        let clamped = max(0, min(index, max(0, chapters.count - 1)))
        currentChapterIndex = clamped
        targetCharOffset = offset
        targetPageIndex = nil
        currentOffsetInChapter = max(0, offset)
        txtNavigationToken = UUID()
        updateCurrentChapterText()
        if offset >= 0 {
            saveReadingProgress(offsetInChapter: offset)
        }
    }

    private func jumpToPageInCurrentChapter(_ pageIndex: Int) {
        let safeTotal = max(1, totalPagesInChapter)
        let clamped = max(0, min(safeTotal - 1, pageIndex))
        pageInChapter = clamped
        targetPageIndex = clamped
        txtNavigationToken = UUID()
    }

    private func jumpToFractionInCurrentChapter(_ fraction: Double) {
        let clamped = min(1.0, max(0.0, fraction))
        targetPageIndex = nil
        let totalLen = (currentChapterText as NSString).length
        let targetOffset = totalLen > 1 ? Int(round(clamped * Double(totalLen - 1))) : 0
        targetCharOffset = targetOffset
        currentOffsetInChapter = targetOffset
        txtNavigationToken = UUID()
        saveReadingProgress(offsetInChapter: targetOffset)
    }

    private func saveReadingProgress(offsetInChapter: Int) {
        guard !isLoadingBook, !chapters.isEmpty else { return }
        let clampedOffset = max(0, offsetInChapter)
        let total = max(1, chapters.count)
        let chapterFraction = Double(currentChapterIndex) / Double(total)
        let innerFraction: Double = {
            let activeLen = (currentChapterText as NSString).length
            let denom = activeLen > 0 ? activeLen : (currentChapter?.charLength ?? 0)
            guard denom > 0 else { return 0 }
            return min(1.0, Double(clampedOffset) / Double(denom)) / Double(total)
        }()
        let overall = min(1.0, max(0.0, chapterFraction + innerFraction))
        overallProgress = overall
        store.updateProgress(
            bookId: book.id,
            progress: overall,
            chapterIndex: currentChapterIndex,
            charOffset: clampedOffset,
            totalUnits: total
        )
    }

    private func applyNewTxtRules(encodingRaw: UInt, config: TxtChapterRuleConfig, newChapters: [ChapterItem]) {
        let fileURL = store.fileURL(for: book)
        var updatedBook = store.books.first(where: { $0.id == book.id }) ?? book
        let previousEncodingRaw = updatedBook.txtEncodingRaw ?? book.txtEncodingRaw ?? String.Encoding.utf8.rawValue
        let sameEncoding = (encodingRaw == previousEncodingRaw)
        updatedBook.txtEncodingRaw = encodingRaw
        updatedBook.txtRuleConfig = config

        let oldChapters = chapters
        let oldChapterIndex = currentChapterIndex
        let oldOffset = currentOffsetInChapter

        rulesReloadTask?.cancel()
        if sameEncoding && !newChapters.isEmpty {
            loadedEncodingRaw = encodingRaw
            applySegmentedChapters(
                finalChapters: newChapters,
                updatedBook: updatedBook,
                oldChapters: oldChapters,
                oldChapterIndex: oldChapterIndex,
                oldOffset: oldOffset,
                preservePositions: true
            )
            return
        }

        rulesReloadTask = Task {
            if let reloaded = try? await TxtParserService.shared.loadTextAsync(from: fileURL, preferredEncodingRaw: encodingRaw) {
                guard !Task.isCancelled else { return }
                let finalChapters = await TxtParserService.shared.segmentChaptersAsync(in: reloaded.text, config: config)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    isLossyPreview = reloaded.isLossy
                    fullText = reloaded.text
                    fullNSText = reloaded.text as NSString
                    loadedEncodingRaw = reloaded.encodingRaw
                    applySegmentedChapters(
                        finalChapters: finalChapters,
                        updatedBook: updatedBook,
                        oldChapters: oldChapters,
                        oldChapterIndex: oldChapterIndex,
                        oldOffset: oldOffset,
                        preservePositions: false
                    )
                }
            } else {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    loadedEncodingRaw = encodingRaw
                    applySegmentedChapters(
                        finalChapters: newChapters,
                        updatedBook: updatedBook,
                        oldChapters: oldChapters,
                        oldChapterIndex: oldChapterIndex,
                        oldOffset: oldOffset,
                        preservePositions: sameEncoding
                    )
                }
            }
        }
    }

    @MainActor
    private func applySegmentedChapters(
        finalChapters: [ChapterItem],
        updatedBook: BookItem,
        oldChapters: [ChapterItem],
        oldChapterIndex: Int,
        oldOffset: Int,
        preservePositions: Bool
    ) {
        var bookToSave = updatedBook
        chapterCache = [:]
        layoutCache.clear()
        chapters = finalChapters
        bookToSave.totalUnits = finalChapters.count
        store.saveChapters(finalChapters, for: book.id)
        store.updateBook(bookToSave)

        if preservePositions && !finalChapters.isEmpty && oldChapterIndex >= 0 && oldChapterIndex < oldChapters.count {
            let oldCh = oldChapters[oldChapterIndex]
            let approxGlobal = oldCh.startOffset + min(max(0, oldOffset), oldCh.charLength)
            let mappedIndex = finalChapters.lastIndex(where: { $0.startOffset <= approxGlobal }) ?? 0
            let mappedCh = finalChapters[mappedIndex]
            let mappedLocal = max(0, approxGlobal - mappedCh.startOffset)

            currentChapterIndex = mappedIndex
            targetCharOffset = mappedLocal
            currentOffsetInChapter = mappedLocal

            remapTxtAnnotations(oldChapters: oldChapters, newChapters: finalChapters)
        } else {
            currentChapterIndex = min(currentChapterIndex, max(0, finalChapters.count - 1))
            targetCharOffset = 0
            currentOffsetInChapter = 0
        }

        targetPageIndex = nil
        txtNavigationToken = UUID()
        updateCurrentChapterText()
        saveReadingProgress(offsetInChapter: currentOffsetInChapter)
    }

    @MainActor
    private func remapTxtAnnotations(oldChapters: [ChapterItem], newChapters: [ChapterItem]) {
        guard !oldChapters.isEmpty, !newChapters.isEmpty, let nsText = fullNSText else { return }

        var formattedCache: [Int: NSString] = [:]
        let items = store.annotations(for: book.id)

        for ann in items {
            guard ann.kind == .bookmark || ann.kind == .textHighlight || ann.kind == .textUnderline,
                  let oldChIdx = ann.chapterIndex,
                  oldChIdx >= 0,
                  oldChIdx < oldChapters.count else { continue }

            let oldCh = oldChapters[oldChIdx]
            let annGlobal = oldCh.startOffset + min(max(0, ann.rangeLocation ?? 0), oldCh.charLength)
            let newChIdx = newChapters.lastIndex(where: { $0.startOffset <= annGlobal }) ?? 0
            let newCh = newChapters[newChIdx]

            let formattedNS: NSString
            if let cached = formattedCache[newChIdx] {
                formattedNS = cached
            } else {
                let text = TxtParserService.shared.chapterText(fromNS: nsText, chapter: newCh) as NSString
                formattedCache[newChIdx] = text
                formattedNS = text
            }

            var newLocation = max(0, min(annGlobal - newCh.startOffset, max(0, formattedNS.length - 1)))
            var newLength = ann.rangeLength

            if !ann.quoteText.isEmpty {
                let match = formattedNS.range(of: ann.quoteText)
                if match.location != NSNotFound {
                    newLocation = match.location
                    if ann.kind == .textHighlight || ann.kind == .textUnderline {
                        newLength = match.length
                    }
                }
            }

            if newChIdx != ann.chapterIndex ||
                newCh.title != ann.chapterTitle ||
                newLocation != ann.rangeLocation ||
                newLength != ann.rangeLength {
                var updated = ann
                updated.chapterIndex = newChIdx
                updated.chapterTitle = newCh.title
                updated.rangeLocation = newLocation
                updated.rangeLength = newLength
                store.upsertAnnotation(updated)
            }
        }
    }

    private func handleSelection(action: NovelSelectionAction, quote: String, range: NSRange?) {
        let chosenColor: HighlightColor
        let kind: AnnotationKind
        switch action {
        case .highlightColor(let color):
            chosenColor = color
            kind = .textHighlight
        case .underline:
            chosenColor = .amber
            kind = .textUnderline
        case .highlight, .note, .tag:
            chosenColor = .amber
            kind = .textHighlight
        }

        let savedItem: AnnotationItem
        if let existing = store.annotations(for: book.id).first(where: {
            $0.kind.isNovelExcerpt
            && $0.chapterIndex == currentChapterIndex
            && $0.rangeLocation == range?.location
            && $0.rangeLength == range?.length
            && $0.quoteText == quote
        }) {
            var updated = existing
            updated.kind = kind
            if case .highlightColor = action {
                updated.color = chosenColor
            }
            store.upsertAnnotation(updated)
            savedItem = updated
        } else {
            let item = AnnotationItem(
                bookId: book.id,
                kind: kind,
                color: chosenColor,
                quoteText: quote,
                chapterIndex: currentChapterIndex,
                chapterTitle: currentChapter?.title,
                rangeLocation: range?.location,
                rangeLength: range?.length
            )
            store.upsertAnnotation(item)
            savedItem = item
        }
        triggerLightHaptic()

        if action == .note {
            editingNoteAnnotation = savedItem
        }
    }

    private func presentHighlightBubble(for annotation: AnnotationItem, anchorRect: CGRect) {
        activeHighlightBubble = HighlightBubblePayload(
            annotationId: annotation.id,
            anchorRect: anchorRect
        )
    }

    @ViewBuilder
    private func highlightBubbleView(payload: HighlightBubblePayload) -> some View {
        let item = store.annotations.first(where: { $0.id == payload.annotationId })
        if let item {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    ForEach(HighlightColor.allCases) { color in
                        let isSelected = item.color == color
                        Button {
                            var updated = item
                            updated.color = color
                            store.upsertAnnotation(updated)
                            triggerLightHaptic()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(color.swiftUIColor)
                                    .frame(width: 22, height: 22)
                                if isSelected {
                                    Circle()
                                        .stroke(Color.primary, lineWidth: 2)
                                        .frame(width: 28, height: 28)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    Divider()
                        .frame(height: 18)

                    Button {
                        activeHighlightBubble = nil
                        editingNoteAnnotation = item
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        store.deleteAnnotation(item.id)
                        activeHighlightBubble = nil
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.red)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                }

                if !item.note.isEmpty {
                    Button {
                        activeHighlightBubble = nil
                        editingNoteAnnotation = item
                    } label: {
                        Text(item.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .preferredColorScheme(isDarkTheme ? .dark : .light)
        }
    }

    private func triggerLightHaptic() {
        guard store.preferences.enableHapticFeedback else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func performBookSearch() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            return
        }
        isSearching = true
        searchTask?.cancel()
        let textSnapshot = fullText
        let chaptersSnapshot = chapters
        searchTask = Task {
            let hits = await TxtParserService.shared.searchAsync(
                query: query,
                in: textSnapshot,
                chapters: chaptersSnapshot,
                maxResults: 120
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                searchResults = hits
                isSearching = false
            }
        }
    }

    private func jumpToSearchHit(_ hit: ChapterSearchHit) {
        jumpToChapter(hit.chapterIndex, offset: hit.offsetInChapter)
        showingSearchSheet = false
    }

    // MARK: - Chapter Raw Text Editing

    private func beginEditingCurrentChapter() {
        guard !isLoadingBook,
              let ch = currentChapter,
              let nsText = fullNSText else { return }

        let totalLen = nsText.length
        let start = max(0, min(ch.startOffset, totalLen))
        let end = max(start, min(ch.endOffset, totalLen))
        let rawSlice = nsText.substring(with: NSRange(location: start, length: end - start))
        let anchor = extractEditorAnchorText(from: currentChapterText, offset: currentOffsetInChapter)

        showControls = false
        bottomPanelMode = .none
        activeHighlightBubble = nil
        chapterEditSession = NovelChapterEditSession(
            chapterIndex: currentChapterIndex,
            chapterTitle: ch.title,
            initialText: rawSlice,
            initialScrollFraction: currentChapterFraction,
            initialAnchorText: anchor
        )
    }

    private func extractEditorAnchorText(from text: String, offset: Int) -> String? {
        let ns = text as NSString
        let len = ns.length
        guard len > 0 else { return nil }

        let clamped = max(0, min(offset, len - 1))
        let lineRange = ns.lineRange(for: NSRange(location: clamped, length: 0))
        let anchorStart = max(lineRange.location, clamped)
        let anchorMaxLen = min(14, max(0, NSMaxRange(lineRange) - anchorStart))
        if anchorMaxLen >= 4 {
            let candidate = ns.substring(with: NSRange(location: anchorStart, length: anchorMaxLen))
                .components(separatedBy: .whitespacesAndNewlines)
                .joined()
            if (candidate as NSString).length >= 4 {
                return candidate
            }
        }

        let lineText = ns.substring(with: lineRange)
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        if (lineText as NSString).length >= 4 {
            let lineNS = lineText as NSString
            return lineNS.substring(to: min(14, lineNS.length))
        }
        return nil
    }

    private func firstNonEmptyLine(in text: String) -> String? {
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    @MainActor
    private func saveEditedChapterText(chapterIndex: Int, editedText: String) async throws {
        guard !isLossyPreview, chapterIndex >= 0,
              chapterIndex < chapters.count,
              let oldNS = fullNSText else {
            throw NSError(
                domain: "YueXia.NovelEditor",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "当前章节已失效，请重新打开书籍后再试。"]
            )
        }

        let targetChapter = chapters[chapterIndex]
        let totalLen = oldNS.length
        let oldStart = max(0, min(targetChapter.startOffset, totalLen))
        let oldEnd = max(oldStart, min(targetChapter.endOffset, totalLen))
        let oldRange = NSRange(location: oldStart, length: oldEnd - oldStart)
        let oldSlice = oldNS.substring(with: oldRange)

        var normalized = editedText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if chapterIndex + 1 < chapters.count && oldSlice.hasSuffix("\n") && !normalized.hasSuffix("\n") {
            normalized.append("\n")
        }

        let newFullText = oldNS.replacingCharacters(in: oldRange, with: normalized)
        let newFullNS = newFullText as NSString
        let newSliceLength = (normalized as NSString).length
        let delta = newSliceLength - oldRange.length

        guard let liveBook = store.books.first(where: { $0.id == book.id }) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let preferredEncodingRaw = liveBook.txtEncodingRaw ?? loadedEncodingRaw ?? String.Encoding.utf8.rawValue
        let originalURL = store.fileURL(for: liveBook)
        let targetURL = SafeFileNamer.uniqueDestinationURL(
            in: originalURL.deletingLastPathComponent(),
            originalFileName: store.formattedNovelFileName(title: liveBook.title, author: liveBook.author, fileExtension: "txt")
        )
        guard !newFullText.isEmpty else { throw CocoaError(.fileWriteUnknown) }

        // Write a separate revision. The atomic index write below publishes it.
        let writeResult = try await Task.detached(priority: .userInitiated) { () -> (encodingRaw: UInt, fileSize: Int64) in
            let preferredEncoding = String.Encoding(rawValue: preferredEncodingRaw)
            let data: Data
            let actualEncodingRaw: UInt
            if let encoded = newFullText.data(using: preferredEncoding, allowLossyConversion: false) {
                data = encoded
                actualEncodingRaw = preferredEncodingRaw
            } else if let utf8Data = newFullText.data(using: .utf8) {
                data = utf8Data
                actualEncodingRaw = String.Encoding.utf8.rawValue
            } else {
                throw NSError(
                    domain: "YueXia.NovelEditor",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "文本编码失败，无法写入文件。"]
                )
            }
            guard let verified = String(data: data, encoding: String.Encoding(rawValue: actualEncodingRaw)),
                  verified == newFullText else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
            let temp = targetURL.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".tmp")
            defer { try? FileManager.default.removeItem(at: temp) }
            try data.write(to: temp, options: .atomic)
            try FileManager.default.moveItem(at: temp, to: targetURL)
            return (actualEncodingRaw, Int64(data.count))
        }.value

        let oldDisplayText = currentChapterText
        let oldDisplayOffset = max(0, currentOffsetInChapter)
        let oldDisplayLength = (oldDisplayText as NSString).length
        let oldDisplayFraction: Double = oldDisplayLength > 1
            ? min(1.0, max(0.0, Double(oldDisplayOffset) / Double(oldDisplayLength - 1)))
            : 0

        var committed = false
        var stagedChapters: String?
        defer {
            if !committed {
                try? FileManager.default.removeItem(at: targetURL)
                if let path = stagedChapters { try? FileManager.default.removeItem(at: store.urlInDocuments(relativePath: path)) }
            }
        }
        try Task.checkCancellation()
        guard let index = store.books.firstIndex(where: { $0.id == book.id && $0.relativePath == liveBook.relativePath })
        else { throw CocoaError(.fileReadNoSuchFile) }

        var updatedChapters = chapters
        var updatedChapter = updatedChapters[chapterIndex]
        updatedChapter.endOffset = oldStart + newSliceLength
        updatedChapter.wordCount = newSliceLength

        let trimmedOldTitle = targetChapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let oldFirstLine = firstNonEmptyLine(in: oldSlice),
           oldFirstLine == trimmedOldTitle,
           let newFirstLine = firstNonEmptyLine(in: normalized),
           newFirstLine != oldFirstLine {
            updatedChapter.title = newFirstLine
        }
        updatedChapters[chapterIndex] = updatedChapter

        if delta != 0 && chapterIndex + 1 < updatedChapters.count {
            for idx in (chapterIndex + 1)..<updatedChapters.count {
                updatedChapters[idx].startOffset = max(0, updatedChapters[idx].startOffset + delta)
                updatedChapters[idx].endOffset = max(updatedChapters[idx].startOffset, updatedChapters[idx].endOffset + delta)
            }
        }
        guard let path = store.stageChapters(updatedChapters, stem: targetURL.deletingPathExtension().lastPathComponent)
        else { throw CocoaError(.fileWriteUnknown) }
        stagedChapters = path
        let previousBook = store.books[index]
        let previousAnnotations = store.annotations
        var updatedBook = previousBook
        updatedBook.relativePath = store.relativePathInDocuments(category: .novel, subcomponents: ["Files", targetURL.lastPathComponent])
        updatedBook.chaptersRelativePath = path
        updatedBook.fileSize = writeResult.fileSize
        updatedBook.txtEncodingRaw = writeResult.encodingRaw
        updatedBook.totalUnits = updatedChapters.count
        let display = TxtTextProcessor.process(
            TxtParserService.shared.chapterText(fromNS: newFullNS, chapter: updatedChapter),
            preferences: store.preferences, chapterTitle: updatedChapter.title
        )
        let mappedOffset = locateMappedOffset(
            oldText: oldDisplayText,
            oldOffset: oldDisplayOffset,
            oldFraction: oldDisplayFraction,
            newText: display,
            scriptMode: store.preferences.novelScriptConversion
        )
        updatedBook.currentChapterIndex = chapterIndex
        updatedBook.currentCharOffset = mappedOffset
        let fraction = min(1, Double(mappedOffset) / Double(max(1, (display as NSString).length)))
        updatedBook.progress = (Double(chapterIndex) + fraction) / Double(updatedChapters.count)
        store.books[index] = updatedBook
        recalibrateAnnotationsForEditedChapter(
            chapterIndex: chapterIndex, newChapterTitle: updatedChapter.title, newChapterText: display
        )
        guard store.commitDatabase() else {
            store.books[index] = previousBook
            store.annotations = previousAnnotations
            throw CocoaError(.fileWriteUnknown)
        }
        committed = true
        try? FileManager.default.removeItem(at: originalURL)
        if let oldPath = previousBook.chaptersRelativePath, !oldPath.isEmpty {
            try? FileManager.default.removeItem(at: store.urlInDocuments(relativePath: oldPath))
        }
        fullText = newFullText
        fullNSText = newFullNS
        loadedEncodingRaw = writeResult.encodingRaw
        chapters = updatedChapters
        chapterPrefetchTask?.cancel()
        chapterCache = [:]
        layoutCache.clear()
        updateCurrentChapterText()
        overallProgress = updatedBook.progress
        targetCharOffset = mappedOffset
        targetPageIndex = nil
        currentOffsetInChapter = mappedOffset
        txtNavigationToken = UUID()
    }

    @MainActor
    private func recalibrateAnnotationsForEditedChapter(
        chapterIndex: Int,
        newChapterTitle: String,
        newChapterText: String
    ) {
        let nsText = newChapterText as NSString
        let textLen = nsText.length
        let items = store.annotations(for: book.id).filter {
            $0.chapterIndex == chapterIndex &&
            ($0.kind == .bookmark || $0.kind == .textHighlight || $0.kind == .textUnderline)
        }

        for ann in items {
            let oldLocation = max(0, ann.rangeLocation ?? 0)
            var newLocation = textLen > 0 ? min(oldLocation, max(0, textLen - 1)) : 0
            var newLength = ann.rangeLength

            if !ann.quoteText.isEmpty, textLen > 0 {
                var searchStart = 0
                var bestMatch: NSRange?
                var bestDistance = Int.max
                while searchStart < textLen {
                    let found = nsText.range(
                        of: ann.quoteText,
                        options: [],
                        range: NSRange(location: searchStart, length: textLen - searchStart)
                    )
                    if found.location == NSNotFound { break }
                    let distance = abs(found.location - oldLocation)
                    if distance < bestDistance {
                        bestDistance = distance
                        bestMatch = found
                    }
                    searchStart = found.location + max(1, found.length)
                }

                if let bestMatch {
                    newLocation = bestMatch.location
                    if ann.kind == .textHighlight || ann.kind == .textUnderline {
                        newLength = bestMatch.length
                    }
                } else if let len = newLength {
                    newLength = max(0, min(len, max(0, textLen - newLocation)))
                }
            } else if let len = newLength {
                newLength = max(0, min(len, max(0, textLen - newLocation)))
            }

            if newChapterTitle != ann.chapterTitle ||
                newLocation != ann.rangeLocation ||
                newLength != ann.rangeLength {
                var updated = ann
                updated.chapterTitle = newChapterTitle
                updated.rangeLocation = newLocation
                updated.rangeLength = newLength
                updated.updatedAt = Date()
                if let i = store.annotations.firstIndex(where: { $0.id == updated.id }) { store.annotations[i] = updated }
            }
        }
    }

    private func toggleBookmark() {
        if let existing = currentPageBookmark {
            store.deleteAnnotation(existing.id)
        } else {
            let fallbackTitle = currentChapter?.title ?? liveBookTitle
            let ns = currentChapterText as NSString
            let start = min(max(0, currentOffsetInChapter), ns.length)
            let len = min(500, max(0, ns.length - start))
            let rawSlice = len > 0
                ? ns.substring(with: NSRange(location: start, length: len))
                : ""
            let extracted = NovelBookmarkSnippetExtractor.extract(
                pageText: rawSlice,
                chapterTitle: currentChapter?.title
            )
            let preview = extracted.isEmpty ? fallbackTitle : extracted
            let bm = AnnotationItem(
                bookId: book.id,
                kind: .bookmark,
                color: .sky,
                quoteText: preview,
                chapterIndex: currentChapterIndex,
                chapterTitle: currentChapter?.title,
                rangeLocation: max(0, currentOffsetInChapter),
                pageIndex: pageInChapter
            )
            store.upsertAnnotation(bm)
        }
    }
}

private struct HighlightBubblePayload: Identifiable, Equatable {
    let id = UUID()
    let annotationId: UUID
    let anchorRect: CGRect
}

private struct NovelChapterEditSession: Identifiable {
    let id = UUID()
    let chapterIndex: Int
    let chapterTitle: String
    let initialText: String
    let initialScrollFraction: Double
    let initialAnchorText: String?
}
