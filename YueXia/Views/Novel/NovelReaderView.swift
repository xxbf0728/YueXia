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
    @State private var epubRootURL: URL?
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
    @State private var epubChapterPageCounts: [Int: Int] = [:]
    @State private var currentTimeText = ""
    @State private var batteryLevel: Float = 1.0
    @State private var chapterPrefetchTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var rulesReloadTask: Task<Void, Never>?

    private static let clockFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    private let pullBookmarkThreshold: CGFloat = 68

    @State private var isEpubRTL: Bool = false
    @State private var epubNavigationToken: UUID = UUID()
    @State private var txtNavigationToken: UUID = UUID()
    @State private var pendingFocusAnnotationId: UUID?
    @State private var activeFootnote: EpubFootnotePayload?
    @State private var lightboxImage: EpubLightboxImage?
    @State private var activeHighlightBubble: HighlightBubblePayload?
    @State private var editingNoteAnnotation: AnnotationItem?

    private var liveBookTitle: String {
        store.books.first(where: { $0.id == book.id })?.title ?? book.title
    }

    private var isDarkTheme: Bool {
        store.preferences.isActiveThemeDark
    }

    private var isFullScreenCurlMode: Bool {
        book.format == .txt && store.preferences.pageTurnStyle == .curl
    }

    private var currentChapter: ChapterItem? {
        guard currentChapterIndex >= 0 && currentChapterIndex < chapters.count else { return nil }
        return chapters[currentChapterIndex]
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

        let tolerance = book.format == .txt ? 80 : (5000 / max(1, totalPagesInChapter))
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
        if book.format == .epub {
            return min(1.0, max(0.0, Double(currentOffsetInChapter) / 10000.0))
        }
        if store.preferences.pageTurnStyle == .scroll {
            let totalLen = (currentChapterText as NSString).length
            guard totalLen > 1 else { return 0 }
            return min(1.0, max(0.0, Double(currentOffsetInChapter) / Double(totalLen - 1)))
        }
        guard totalPagesInChapter > 1 else { return 0 }
        return min(1.0, max(0.0, Double(pageInChapter) / Double(totalPagesInChapter - 1)))
    }

    private var activeCustomFontURL: URL? {
        guard store.preferences.novelFontFamily == .custom,
              let fileName = store.preferences.customFontFileName,
              !fileName.isEmpty else {
            return nil
        }
        return store.customFontURL(for: fileName)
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
        .statusBarHidden(!showControls && !showingDrawer)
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
        .onDisappear {
            chapterPrefetchTask?.cancel()
            searchTask?.cancel()
            rulesReloadTask?.cancel()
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
        .fullScreenCover(item: $lightboxImage) { item in
            EpubImageLightboxView(image: item.image, caption: item.caption) {
                lightboxImage = nil
            }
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
                        onOpenRulesSheet: book.format == .txt ? { showingRulesSheet = true } : nil,
                        onChapterMerged: { mergedIndex in
                            chapterCache = [:]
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
                Text(currentChapter?.title ?? liveBookTitle)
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
            chapterTitle: currentChapter?.title ?? liveBookTitle,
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
        if book.format == .txt {
            let totalChars = max(1, fullNSText?.length ?? currentChapterText.count)
            let chapterChars = max(1, currentChapterText.count)
            let avgCharsPerPage = max(120.0, Double(chapterChars) / Double(max(1, totalPagesInChapter)))
            let totalPages = max(1, Int(ceil(Double(totalChars) / avgCharsPerPage)))
            let currentPage = max(1, min(totalPages, Int(round(overallProgress * Double(max(0, totalPages - 1)))) + 1))
            return (currentPage, totalPages)
        } else {
            let counts = epubChapterPageCounts.values
            let avgPagesPerChapter = counts.isEmpty
                ? Double(max(1, totalPagesInChapter))
                : Double(counts.reduce(0, +)) / Double(counts.count)
            let totalPages = max(1, Int(round(avgPagesPerChapter * Double(max(1, chapters.count)))))
            let currentPage = max(1, min(totalPages, Int(round(overallProgress * Double(max(0, totalPages - 1)))) + 1))
            return (currentPage, totalPages)
        }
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
        } else if book.format == .txt {
            SelectableNovelTextView(
                chapterText: currentChapterText,
                chapterTitle: currentChapter?.title,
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
                }
            )
        } else if let epubRootURL,
                  let href = currentChapter?.href {
            let chapterURL = epubRootURL.appendingPathComponent(href)
            let initialFraction: Double = {
                let offset = targetCharOffset ?? 0
                if offset < 0 { return -1.0 }
                return min(1.0, max(0.0, Double(offset) / 10000.0))
            }()
            EpubWebView(
                chapterURL: chapterURL,
                rootDirectoryURL: epubRootURL,
                annotations: currentChapterAnnotations,
                preferences: store.preferences,
                customFontURL: activeCustomFontURL,
                isBookRTL: isEpubRTL,
                targetFraction: initialFraction,
                navigationToken: epubNavigationToken,
                focusAnnotationId: pendingFocusAnnotationId,
                isControlsVisible: showControls,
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
                onProgressChanged: { page, total, innerFraction in
                    pageInChapter = page
                    totalPagesInChapter = max(1, total)
                    epubChapterPageCounts[currentChapterIndex] = max(1, total)
                    saveEpubReadingProgress(innerFraction: innerFraction)
                },
                onWritingModeChanged: { _, isRTL in
                    if isRTL {
                        isEpubRTL = true
                    }
                },
                onCreateAnnotation: { action, quote, range in
                    handleSelection(action: action, quote: quote, range: range)
                },
                onTapAnnotation: { tapped, anchorRect in
                    presentHighlightBubble(for: tapped, anchorRect: anchorRect)
                },
                onTapFootnote: { payload in
                    activeFootnote = payload
                },
                onTapImage: { fileURL, dataURI, alt in
                    presentLightboxImage(fileURL: fileURL, dataURI: dataURI, alt: alt)
                },
                onPullBookmarkChanged: { _, _ in },
                onPullBookmarkEnded: { distance, committed in
                    guard !showControls, committed, distance >= pullBookmarkThreshold else { return }
                    triggerLightHaptic()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                        toggleBookmark()
                    }
                }
            )
            .popover(
                item: $activeFootnote,
                attachmentAnchor: .rect(.rect(activeFootnote?.anchorRect ?? CGRect(x: 160, y: 240, width: 1, height: 1))),
                arrowEdge: .top
            ) { footnote in
                footnotePopoverView(footnote)
                    .presentationCompactAdaptation(.popover)
            }
        } else {
            ProgressView("正在加载章节...")
                .tint(store.preferences.activeTextColor)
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
                    currentChapterTitle: currentChapter?.title ?? liveBookTitle,
                    overallProgress: overallProgress,
                    currentPageInChapter: pageInChapter,
                    totalPagesInChapter: totalPagesInChapter,
                    chapterProgress: currentChapterFraction,
                    isScrollMode: store.preferences.pageTurnStyle == .scroll,
                    isRTLProgress: isEpubRTL,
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

        if book.format == .txt {
            if let loaded = try? await TxtParserService.shared.loadTextAsync(from: fileURL, preferredEncodingRaw: book.txtEncodingRaw) {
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
                chapterCache = [:]
                chapters = parsedChapters
            }
        } else if book.format == .epub {
            let bookId = book.id
            let epubData = await Task.detached(priority: .userInitiated) {
                try? EpubParserService.shared.parseBook(bookId: bookId, epubURL: fileURL)
            }.value
            if let epubData {
                epubRootURL = epubData.extractedRootURL
                if savedChapters.isEmpty {
                    chapters = epubData.chapters
                    if !epubData.chapters.isEmpty {
                        store.saveChapters(epubData.chapters, for: book.id)
                    }
                } else {
                    chapters = savedChapters
                }
                isEpubRTL = epubData.isRTL
            }
        }

        let startChapter = initialChapterIndex ?? book.currentChapterIndex
        currentChapterIndex = max(0, min(startChapter, max(0, chapters.count - 1)))
        let initialOff = initialCharOffset ?? book.currentCharOffset
        targetCharOffset = initialOff
        targetPageIndex = nil
        currentOffsetInChapter = max(0, initialOff)
        pendingFocusAnnotationId = focusAnnotationId
        if book.format == .epub {
            epubNavigationToken = UUID()
        } else {
            txtNavigationToken = UUID()
        }
        updateCurrentChapterText()
        isLoadingBook = false
        if book.format == .txt {
            saveReadingProgress(offsetInChapter: max(0, targetCharOffset ?? 0))
        } else {
            let savedFrac = min(1.0, max(0.0, Double(max(0, targetCharOffset ?? 0)) / 10000.0))
            let total = max(1, chapters.count)
            overallProgress = min(1.0, max(0.0, (Double(currentChapterIndex) + savedFrac) / Double(total)))
        }
    }

    private func updateCurrentChapterText() {
        guard book.format == .txt else { return }
        if let cached = chapterCache[currentChapterIndex] {
            currentChapterText = cached
        } else if let ch = currentChapter, let nsText = fullNSText {
            let slice = TxtParserService.shared.chapterText(fromNS: nsText, chapter: ch)
            chapterCache[currentChapterIndex] = slice
            currentChapterText = slice
        } else {
            currentChapterText = ""
        }

        // Keep cache bounded and prefetch adjacent chapters lazily
        if chapterCache.count > 16 {
            let keepRange = (currentChapterIndex - 4)...(currentChapterIndex + 4)
            chapterCache = chapterCache.filter { keepRange.contains($0.key) }
        }
        prefetchAdjacentChapters(around: currentChapterIndex)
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

    private func jumpToChapter(_ index: Int, offset: Int, focusAnnotationId: UUID? = nil) {
        let clamped = max(0, min(index, max(0, chapters.count - 1)))
        currentChapterIndex = clamped
        targetCharOffset = offset
        targetPageIndex = nil
        currentOffsetInChapter = max(0, offset)
        pendingFocusAnnotationId = focusAnnotationId
        if book.format == .epub {
            epubNavigationToken = UUID()
        } else {
            txtNavigationToken = UUID()
        }
        updateCurrentChapterText()
        if offset >= 0 {
            if book.format == .txt {
                saveReadingProgress(offsetInChapter: offset)
            } else {
                let frac = min(1.0, max(0.0, Double(offset) / 10000.0))
                saveEpubReadingProgress(innerFraction: frac)
            }
        }
    }

    private func jumpToPageInCurrentChapter(_ pageIndex: Int) {
        let safeTotal = max(1, totalPagesInChapter)
        let clamped = max(0, min(safeTotal - 1, pageIndex))
        pendingFocusAnnotationId = nil
        if book.format == .txt {
            pageInChapter = clamped
            targetPageIndex = clamped
            txtNavigationToken = UUID()
        } else {
            targetPageIndex = nil
            let frac = safeTotal <= 1 ? 0.0 : Double(clamped) / Double(safeTotal - 1)
            let scaled = Int(round(frac * 10000.0))
            pageInChapter = clamped
            targetCharOffset = scaled
            currentOffsetInChapter = scaled
            epubNavigationToken = UUID()
            saveEpubReadingProgress(innerFraction: frac)
        }
    }

    private func jumpToFractionInCurrentChapter(_ fraction: Double) {
        let clamped = min(1.0, max(0.0, fraction))
        pendingFocusAnnotationId = nil
        targetPageIndex = nil
        if book.format == .txt {
            let totalLen = (currentChapterText as NSString).length
            let targetOffset = totalLen > 1 ? Int(round(clamped * Double(totalLen - 1))) : 0
            targetCharOffset = targetOffset
            currentOffsetInChapter = targetOffset
            txtNavigationToken = UUID()
            saveReadingProgress(offsetInChapter: targetOffset)
        } else {
            let scaled = Int(round(clamped * 10000.0))
            targetCharOffset = scaled
            currentOffsetInChapter = scaled
            epubNavigationToken = UUID()
            saveEpubReadingProgress(innerFraction: clamped)
        }
    }

    private func saveEpubReadingProgress(innerFraction: Double) {
        let clampedFrac = min(1.0, max(0.0, innerFraction))
        let total = max(1, chapters.count)
        let overall = min(1.0, max(0.0, (Double(currentChapterIndex) + clampedFrac) / Double(total)))
        overallProgress = overall
        let scaledOffset = Int(round(clampedFrac * 10000.0))
        targetCharOffset = scaledOffset
        currentOffsetInChapter = max(0, scaledOffset)
        store.updateProgress(
            bookId: book.id,
            progress: overall,
            chapterIndex: currentChapterIndex,
            charOffset: scaledOffset,
            totalUnits: total
        )
    }

    @ViewBuilder
    private func footnotePopoverView(_ footnote: EpubFootnotePayload) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("注释 · \(footnote.title)", systemImage: "text.quote")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Button {
                    activeFootnote = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Divider()

            ScrollView {
                Text(footnote.content)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 240)
        }
        .padding(14)
        .frame(minWidth: 230, idealWidth: 290, maxWidth: 340)
        .preferredColorScheme(isDarkTheme ? .dark : .light)
    }

    private func presentLightboxImage(fileURL: URL?, dataURI: String?, alt: String) {
        if let fileURL,
           let data = try? Data(contentsOf: fileURL),
           let image = UIImage(data: data) {
            lightboxImage = EpubLightboxImage(image: image, caption: alt)
            return
        }
        if let dataURI,
           let commaIdx = dataURI.firstIndex(of: ",") {
            let base64 = String(dataURI[dataURI.index(after: commaIdx)...])
            if let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
               let image = UIImage(data: data) {
                lightboxImage = EpubLightboxImage(image: image, caption: alt)
            }
        }
    }

    private func saveReadingProgress(offsetInChapter: Int) {
        let clampedOffset = max(0, offsetInChapter)
        let total = max(1, chapters.count)
        let chapterFraction = Double(currentChapterIndex) / Double(total)
        let innerFraction: Double = {
            guard let ch = currentChapter, ch.charLength > 0, book.format == .txt else { return 0 }
            return min(1.0, Double(clampedOffset) / Double(ch.charLength)) / Double(total)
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
                    fullText = reloaded.text
                    fullNSText = reloaded.text as NSString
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
        if book.format == .txt {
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
        } else if let rootURL = epubRootURL {
            let chaptersSnapshot = chapters
            searchTask = Task {
                let hits = await Task.detached(priority: .userInitiated) {
                    EpubParserService.shared.search(
                        query: query,
                        chapters: chaptersSnapshot,
                        extractedRoot: rootURL,
                        maxResults: 100
                    )
                }.value
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    searchResults = hits
                    isSearching = false
                }
            }
        } else {
            isSearching = false
        }
    }

    private func jumpToSearchHit(_ hit: ChapterSearchHit) {
        if book.format == .txt {
            jumpToChapter(hit.chapterIndex, offset: hit.offsetInChapter)
            showingSearchSheet = false
            return
        }
        if let rootURL = epubRootURL,
           hit.chapterIndex >= 0 && hit.chapterIndex < chapters.count {
            let ch = chapters[hit.chapterIndex]
            let plainLen = max(1, EpubParserService.shared.plainText(for: ch, extractedRoot: rootURL).count)
            let scaledOffset = Int(round(min(1.0, max(0.0, Double(hit.offsetInChapter) / Double(plainLen))) * 10000.0))
            jumpToChapter(hit.chapterIndex, offset: scaledOffset)
        } else {
            jumpToChapter(hit.chapterIndex, offset: 0)
        }
        showingSearchSheet = false
    }

    private func toggleBookmark() {
        if let existing = currentPageBookmark {
            store.deleteAnnotation(existing.id)
        } else {
            let fallbackTitle = currentChapter?.title ?? liveBookTitle
            let preview: String
            if book.format == .txt {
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
                preview = extracted.isEmpty ? fallbackTitle : extracted
            } else if let rootURL = epubRootURL, let ch = currentChapter {
                let plain = EpubParserService.shared.plainText(for: ch, extractedRoot: rootURL)
                let ns = plain as NSString
                let frac = min(1.0, max(0.0, Double(currentOffsetInChapter) / 10000.0))
                let start = ns.length > 0 ? min(max(0, Int(round(frac * Double(max(0, ns.length - 1))))), ns.length) : 0
                let len = min(500, max(0, ns.length - start))
                let rawSlice = len > 0
                    ? ns.substring(with: NSRange(location: start, length: len))
                    : ""
                let extracted = NovelBookmarkSnippetExtractor.extract(
                    pageText: rawSlice,
                    chapterTitle: ch.title
                )
                preview = extracted.isEmpty ? "\(fallbackTitle) · 第 \(pageInChapter + 1)/\(max(1, totalPagesInChapter)) 页" : extracted
            } else {
                preview = "\(fallbackTitle) · 第 \(pageInChapter + 1)/\(max(1, totalPagesInChapter)) 页"
            }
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

private struct EpubLightboxImage: Identifiable {
    let id = UUID()
    let image: UIImage
    let caption: String
}

private struct EpubImageLightboxView: View {
    let image: UIImage
    let caption: String
    let onDismiss: () -> Void

    @State private var showChrome = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ZoomableImageScrollView(image: image) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showChrome.toggle()
                }
            }
            .ignoresSafeArea()

            if showChrome {
                VStack {
                    HStack {
                        Spacer()
                        GlassCloseButton(foregroundColor: .white, action: onDismiss)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                    Spacer()

                    if !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(caption)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.horizontal, 24)
                            .padding(.bottom, 24)
                    }
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showChrome)
    }
}

private struct ZoomableImageScrollView: UIViewRepresentable {
    let image: UIImage
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSingleTap: onSingleTap)
    }

    func makeUIView(context: Context) -> ZoomableImageContainerView {
        let view = ZoomableImageContainerView()
        view.configure(image: image, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: ZoomableImageContainerView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        uiView.updateImage(image)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onSingleTap: () -> Void
        weak var containerView: ZoomableImageContainerView?

        init(onSingleTap: @escaping () -> Void) {
            self.onSingleTap = onSingleTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            containerView?.centerImage()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let container = containerView else { return }
            let sv = container.scrollView
            if sv.zoomScale > sv.minimumZoomScale + 0.05 {
                sv.setZoomScale(sv.minimumZoomScale, animated: true)
            } else {
                let point = gesture.location(in: container.imageView)
                let targetScale: CGFloat = 2.5
                let width = sv.bounds.width / targetScale
                let height = sv.bounds.height / targetScale
                let zoomRect = CGRect(
                    x: point.x - width / 2,
                    y: point.y - height / 2,
                    width: width,
                    height: height
                )
                sv.zoom(to: zoomRect, animated: true)
            }
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }
    }
}

private final class ZoomableImageContainerView: UIView {
    let scrollView = UIScrollView()
    let imageView = UIImageView()
    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.bouncesZoom = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(image: UIImage, coordinator: ZoomableImageScrollView.Coordinator) {
        coordinator.containerView = self
        scrollView.delegate = coordinator
        imageView.image = image

        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(ZoomableImageScrollView.Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: coordinator, action: #selector(ZoomableImageScrollView.Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)
    }

    func updateImage(_ image: UIImage) {
        if imageView.image !== image {
            imageView.image = image
            scrollView.setZoomScale(1.0, animated: false)
            layoutImageToFit()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            scrollView.setZoomScale(1.0, animated: false)
            layoutImageToFit()
        }
    }

    private func layoutImageToFit() {
        guard let img = imageView.image,
              bounds.width > 0, bounds.height > 0,
              img.size.width > 0, img.size.height > 0 else { return }

        let scale = min(bounds.width / img.size.width, bounds.height / img.size.height)
        let fittedSize = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        imageView.frame = CGRect(origin: .zero, size: fittedSize)
        scrollView.contentSize = fittedSize
        centerImage()
    }

    func centerImage() {
        let offsetX = max((scrollView.bounds.width - scrollView.contentSize.width) * 0.5, 0)
        let offsetY = max((scrollView.bounds.height - scrollView.contentSize.height) * 0.5, 0)
        imageView.center = CGPoint(
            x: scrollView.contentSize.width * 0.5 + offsetX,
            y: scrollView.contentSize.height * 0.5 + offsetY
        )
    }
}
