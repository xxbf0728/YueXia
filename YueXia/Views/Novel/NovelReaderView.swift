import SwiftUI
import UIKit
import Combine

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
    private let clockTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    @State private var pullBookmarkDistance: CGFloat = 0
    @State private var pullBookmarkUsesNativeScroll = false
    @State private var pullBookmarkArmed = false
    private let pullBookmarkThreshold: CGFloat = 68

    @State private var isEpubRTL: Bool = false
    @State private var epubNavigationToken: UUID = UUID()
    @State private var pendingFocusAnnotationId: UUID?
    @State private var activeFootnote: EpubFootnotePayload?
    @State private var lightboxImage: EpubLightboxImage?
    @State private var activeHighlightBubble: HighlightBubblePayload?
    @State private var editingNoteAnnotation: AnnotationItem?
    @State private var noteEditorDraft: String = ""
    @State private var noteEditorColor: HighlightColor = .amber

    private var isDarkTheme: Bool {
        store.preferences.isActiveThemeDark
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

    private var pullCanvasOffset: CGFloat {
        (pullBookmarkUsesNativeScroll || pullBookmarkDistance <= 0)
            ? 0
            : min(72, pullBookmarkDistance * 0.55)
    }

    private var activeCustomFontURL: URL? {
        guard store.preferences.novelFontFamily == .custom,
              let fileName = store.preferences.customFontFileName,
              !fileName.isEmpty else {
            return nil
        }
        return store.fontsDirectory.appendingPathComponent(fileName)
    }

    var body: some View {
        ZStack {
            store.preferences.activeBackgroundColor
                .ignoresSafeArea()

            VStack(spacing: 0) {
                if store.preferences.showReaderStatusBarHeader {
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

                if store.preferences.showReaderStatusBarHeader {
                    subtleBottomFooter
                }
            }
            .offset(y: pullCanvasOffset)
            .overlay(alignment: .topTrailing) {
                if isBookmarkedHere && !isLoadingBook {
                    bookmarkRibbonView
                }
            }

            if pullBookmarkDistance > 4 && !showControls {
                VStack {
                    pullBookmarkBanner
                        .padding(.top, max(12, min(42, pullBookmarkDistance * 0.35)))
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if showControls {
                controlsOverlay
            }
        }
        .statusBarHidden(!showControls && !showingDrawer)
        .keepScreenAwake(store.preferences.keepScreenAwakeWhileReading)
        .onReceive(clockTimer) { _ in
            updateClockAndBattery()
        }
        .task {
            updateClockAndBattery()
            await loadBookContent()
        }
        .sheet(isPresented: $showingDrawer) {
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
                onClose: { showingDrawer = false }
            )
            .environment(store)
            .presentationDetents([.fraction(0.82), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingRulesSheet) {
            TxtChapterRulesSheet(
                fullText: fullText,
                currentEncodingRaw: book.txtEncodingRaw ?? String.Encoding.utf8.rawValue,
                currentConfig: book.txtRuleConfig ?? TxtChapterRuleConfig()
            ) { newEncodingRaw, newConfig, segmented in
                applyNewTxtRules(encodingRaw: newEncodingRaw, config: newConfig, newChapters: segmented)
            }
        }
        .sheet(isPresented: $showingSearchSheet) {
            novelSearchSheet
                .environment(\.colorScheme, isDarkTheme ? .dark : .light)
        }
        .sheet(isPresented: $showingShareSheet) {
            ShareSheet(items: [store.fileURL(for: book)])
        }
        .sheet(item: $editingNoteAnnotation) { item in
            novelNoteEditorSheet(item: item)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
                .environment(\.colorScheme, isDarkTheme ? .dark : .light)
        }
        .sheet(item: $bookForMetadata) { b in
            BookMetadataEditorSheet(book: b)
        }
        .fullScreenCover(item: $lightboxImage) { item in
            EpubImageLightboxView(image: item.image, caption: item.caption) {
                lightboxImage = nil
            }
        }
    }

    // MARK: - 4-Corner Header & Footer

    private var subtleTopHeader: some View {
        HStack(spacing: 8) {
            Text(book.title)
                .lineLimit(1)
            Spacer(minLength: 12)
            HStack(spacing: 5) {
                Text(currentTimeText)
                    .monospacedDigit()
                batteryIcon
            }
        }
        .font(.system(size: 11, weight: .regular))
        .foregroundStyle(store.preferences.activeHeaderFooterColor)
        .padding(.horizontal, CGFloat(store.preferences.novelHorizontalMargin))
        .padding(.top, 6)
        .padding(.bottom, 2)
        .opacity(showControls ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: showControls)
    }

    private var subtleBottomFooter: some View {
        HStack(spacing: 8) {
            Text(currentChapter?.title ?? book.title)
                .lineLimit(1)
            Spacer(minLength: 12)
            Text(footerProgressText)
                .monospacedDigit()
        }
        .font(.system(size: 11, weight: .regular))
        .foregroundStyle(store.preferences.activeHeaderFooterColor)
        .padding(.horizontal, CGFloat(store.preferences.novelHorizontalMargin))
        .padding(.top, 2)
        .padding(.bottom, 6)
        .opacity(showControls ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: showControls)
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

    private var batteryIcon: some View {
        let pct = batteryLevel < 0 ? 1.0 : Double(batteryLevel)
        let symbol = pct > 0.8 ? "battery.100" : pct > 0.5 ? "battery.75" : pct > 0.25 ? "battery.50" : "battery.25"
        return Image(systemName: symbol)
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
                annotations: currentChapterAnnotations,
                preferences: store.preferences,
                font: store.activeUIFont(size: CGFloat(store.preferences.novelFontSize)),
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
                    pageInChapter = page
                    totalPagesInChapter = max(1, total)
                    currentOffsetInChapter = max(0, offset)
                    saveReadingProgress(offsetInChapter: offset)
                },
                onSelectionAction: { action, selectedText, range in
                    handleSelection(action: action, quote: selectedText, range: range)
                },
                onTapAnnotation: { tapped, anchorRect in
                    presentHighlightBubble(for: tapped, anchorRect: anchorRect)
                },
                onPullBookmarkChanged: { distance, isNativeScroll in
                    handlePullBookmarkChanged(distance: distance, isNativeScroll: isNativeScroll)
                },
                onPullBookmarkEnded: { distance, committed in
                    handlePullBookmarkEnded(distance: distance, committed: committed)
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
                onPullBookmarkChanged: { distance, isNativeScroll in
                    handlePullBookmarkChanged(distance: distance, isNativeScroll: isNativeScroll)
                },
                onPullBookmarkEnded: { distance, committed in
                    handlePullBookmarkEnded(distance: distance, committed: committed)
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
                    currentChapterTitle: currentChapter?.title ?? book.title,
                    overallProgress: overallProgress,
                    chapterTitleAt: { idx in
                        guard idx >= 0 && idx < chapters.count else { return book.title }
                        return chapters[idx].title
                    },
                    onOpenTOC: {
                        showingDrawer = true
                    },
                    onJumpToChapter: { idx in
                        jumpToChapter(idx, offset: 0)
                    }
                )
                .environment(\.layoutDirection, (isEpubRTL && bottomPanelMode == .progress) ? .rightToLeft : .leftToRight)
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
                        .font(.system(size: 18, weight: .semibold))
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
                        Text(book.title)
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
                        .font(.system(size: 18, weight: .semibold))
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

    // MARK: - Pull Bookmark Indicator & Corner Ribbon

    private var pullBookmarkBanner: some View {
        let iconName: String = {
            if isBookmarkedHere {
                return pullBookmarkArmed ? "bookmark.slash.fill" : "bookmark.fill"
            } else {
                return pullBookmarkArmed ? "bookmark.fill" : "bookmark"
            }
        }()
        let text: String = {
            if isBookmarkedHere {
                return pullBookmarkArmed ? "松手移除书签" : "下拉移除书签"
            } else {
                return pullBookmarkArmed ? "松手添加书签" : "下拉添加书签"
            }
        }()

        return HStack(spacing: 6) {
            Image(systemName: iconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(pullBookmarkArmed ? Color.accentColor : .primary)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .liquidGlassCapsule(interactive: false)
        .opacity(min(1.0, Double(pullBookmarkDistance) / 34.0))
    }

    private var bookmarkRibbonView: some View {
        BookmarkRibbonShape()
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.90, green: 0.25, blue: 0.28),
                        Color(red: 0.76, green: 0.14, blue: 0.20)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: 18, height: 28)
            .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1.5)
            .padding(.trailing, max(18, CGFloat(store.preferences.novelHorizontalMargin)))
            .opacity(showControls ? 0 : 1)
            .animation(.easeInOut(duration: 0.2), value: showControls)
            .allowsHitTesting(false)
            .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Search & Minimalist Note Sheets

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
                    Button("关闭") { showingSearchSheet = false }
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

    private func novelNoteEditorSheet(item: AnnotationItem) -> some View {
        NavigationStack {
            Form {
                if !item.quoteText.isEmpty {
                    Section("摘录") {
                        Text(item.quoteText)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .padding(.leading, 8)
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(noteEditorColor.swiftUIColor)
                                    .frame(width: 3)
                            }
                    }
                }

                Section("高亮底色") {
                    HStack(spacing: 18) {
                        ForEach(HighlightColor.allCases) { color in
                            let selected = noteEditorColor == color
                            Button {
                                noteEditorColor = color
                                triggerLightHaptic()
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(color.swiftUIColor)
                                        .frame(width: 26, height: 26)
                                    if selected {
                                        Circle()
                                            .stroke(Color.primary, lineWidth: 2)
                                            .frame(width: 32, height: 32)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("笔记") {
                    TextEditor(text: $noteEditorDraft)
                        .frame(minHeight: 110)
                }

                Section {
                    Button("删除高亮与笔记", role: .destructive) {
                        store.deleteAnnotation(item.id)
                        editingNoteAnnotation = nil
                    }
                }
            }
            .navigationTitle("写笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { editingNoteAnnotation = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var updated = store.annotations.first(where: { $0.id == item.id }) ?? item
                        updated.color = noteEditorColor
                        updated.note = noteEditorDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.upsertAnnotation(updated)
                        editingNoteAnnotation = nil
                    }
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
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        currentTimeText = df.string(from: Date())
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryLevel = UIDevice.current.batteryLevel
    }

    @MainActor
    private func loadBookContent() async {
        isLoadingBook = true
        let fileURL = store.fileURL(for: book)
        let savedChapters = store.loadChapters(for: book)

        if book.format == .txt {
            if let loaded = try? await TxtParserService.shared.loadTextAsync(from: fileURL, preferredEncodingRaw: book.txtEncodingRaw) {
                let parsedChapters: [ChapterItem]
                if savedChapters.isEmpty {
                    parsedChapters = await TxtParserService.shared.segmentChaptersAsync(
                        in: loaded.text,
                        config: book.txtRuleConfig ?? TxtChapterRuleConfig()
                    )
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
                chapters = savedChapters.isEmpty ? epubData.chapters : savedChapters
                isEpubRTL = epubData.isRTL
            }
        }

        let startChapter = initialChapterIndex ?? book.currentChapterIndex
        currentChapterIndex = max(0, min(startChapter, max(0, chapters.count - 1)))
        let initialOff = initialCharOffset ?? book.currentCharOffset
        targetCharOffset = initialOff
        currentOffsetInChapter = max(0, initialOff)
        pendingFocusAnnotationId = focusAnnotationId
        if book.format == .epub {
            epubNavigationToken = UUID()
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
        Task.detached(priority: .utility) {
            var sliced: [(Int, String)] = []
            for (idx, ch) in targets {
                sliced.append((idx, TxtParserService.shared.chapterText(fromNS: nsText, chapter: ch)))
            }
            let finalSliced = sliced
            await MainActor.run {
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
        currentOffsetInChapter = max(0, offset)
        pendingFocusAnnotationId = focusAnnotationId
        if book.format == .epub {
            epubNavigationToken = UUID()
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
        updatedBook.txtEncodingRaw = encodingRaw
        updatedBook.txtRuleConfig = config

        Task {
            if let reloaded = try? await TxtParserService.shared.loadTextAsync(from: fileURL, preferredEncodingRaw: encodingRaw) {
                let finalChapters = await TxtParserService.shared.segmentChaptersAsync(in: reloaded.text, config: config)
                await MainActor.run {
                    fullText = reloaded.text
                    fullNSText = reloaded.text as NSString
                    chapterCache = [:]
                    chapters = finalChapters
                    updatedBook.totalUnits = finalChapters.count
                    store.saveChapters(finalChapters, for: book.id)
                    store.updateBook(updatedBook)
                    currentChapterIndex = min(currentChapterIndex, max(0, chapters.count - 1))
                    targetCharOffset = 0
                    updateCurrentChapterText()
                }
            } else {
                await MainActor.run {
                    chapterCache = [:]
                    chapters = newChapters
                    updatedBook.totalUnits = newChapters.count
                    store.saveChapters(newChapters, for: book.id)
                    store.updateBook(updatedBook)
                    currentChapterIndex = min(currentChapterIndex, max(0, chapters.count - 1))
                    targetCharOffset = 0
                    updateCurrentChapterText()
                }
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
            noteEditorDraft = savedItem.note
            noteEditorColor = savedItem.color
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
                        noteEditorDraft = item.note
                        noteEditorColor = item.color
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
                        noteEditorDraft = item.note
                        noteEditorColor = item.color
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
            .environment(\.colorScheme, isDarkTheme ? .dark : .light)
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
        if book.format == .txt {
            let textSnapshot = fullText
            let chaptersSnapshot = chapters
            Task {
                let hits = await TxtParserService.shared.searchAsync(
                    query: query,
                    in: textSnapshot,
                    chapters: chaptersSnapshot,
                    maxResults: 120
                )
                await MainActor.run {
                    searchResults = hits
                    isSearching = false
                }
            }
        } else if let rootURL = epubRootURL {
            let chaptersSnapshot = chapters
            Task {
                let hits = await Task.detached(priority: .userInitiated) {
                    EpubParserService.shared.search(
                        query: query,
                        chapters: chaptersSnapshot,
                        extractedRoot: rootURL,
                        maxResults: 100
                    )
                }.value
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

    private func handlePullBookmarkChanged(distance: CGFloat, isNativeScroll: Bool) {
        guard !showControls else {
            if pullBookmarkDistance != 0 || pullBookmarkArmed {
                pullBookmarkDistance = 0
                pullBookmarkArmed = false
                pullBookmarkUsesNativeScroll = false
            }
            return
        }
        let clamped = max(0, distance)
        let nowArmed = clamped >= pullBookmarkThreshold
        if nowArmed && !pullBookmarkArmed && clamped > 6 {
            triggerLightHaptic()
        }
        pullBookmarkArmed = nowArmed
        pullBookmarkUsesNativeScroll = isNativeScroll
        pullBookmarkDistance = clamped
    }

    private func handlePullBookmarkEnded(distance: CGFloat, committed: Bool) {
        let shouldToggle = !showControls && committed && (distance >= pullBookmarkThreshold || pullBookmarkArmed)
        if shouldToggle {
            triggerLightHaptic()
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                toggleBookmark()
            }
        }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            pullBookmarkDistance = 0
            pullBookmarkArmed = false
            pullBookmarkUsesNativeScroll = false
        }
    }

    private func toggleBookmark() {
        if let existing = currentPageBookmark {
            store.deleteAnnotation(existing.id)
        } else {
            let preview: String
            if book.format == .txt {
                let ns = currentChapterText as NSString
                let start = min(max(0, currentOffsetInChapter), ns.length)
                let len = min(60, max(0, ns.length - start))
                let rawSnippet = len > 0
                    ? ns.substring(with: NSRange(location: start, length: len))
                    : ""
                let cleaned = rawSnippet
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                preview = cleaned.isEmpty ? (currentChapter?.title ?? book.title) : cleaned
            } else {
                preview = "\(currentChapter?.title ?? book.title) · 第 \(pageInChapter + 1)/\(max(1, totalPagesInChapter)) 页"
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

private struct BookmarkRibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let notchHeight = min(rect.height * 0.28, rect.width * 0.5)
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - notchHeight))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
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
                        closeButton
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

    @ViewBuilder
    private var closeButton: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.glass)
        } else {
            fallbackCloseButton
        }
        #else
        fallbackCloseButton
        #endif
    }

    private var fallbackCloseButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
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
