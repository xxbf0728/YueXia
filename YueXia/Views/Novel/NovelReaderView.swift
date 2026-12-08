import SwiftUI
import UIKit

struct NovelReaderView: View {
    @Environment(LibraryStore.self) private var store
    let book: BookItem
    let initialChapterIndex: Int?
    let initialCharOffset: Int?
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
    @State private var editingAnnotation: AnnotationItem?
    @State private var bookForMetadata: BookItem?

    @State private var searchQuery = ""
    @State private var searchResults: [ChapterSearchHit] = []
    @State private var searchTask: Task<Void, Never>?

    @State private var pageInChapter = 0
    @State private var totalPagesInChapter = 1
    @State private var overallProgress: Double = 0
    @State private var currentTimeText = ""
    @State private var batteryLevel: Float = 1.0

    private var currentChapter: ChapterItem? {
        guard currentChapterIndex >= 0 && currentChapterIndex < chapters.count else { return nil }
        return chapters[currentChapterIndex]
    }

    private var currentChapterAnnotations: [AnnotationItem] {
        store.annotations(for: book.id).filter { $0.chapterIndex == currentChapterIndex }
    }

    private var isBookmarkedHere: Bool {
        store.annotations(for: book.id).contains {
            $0.kind == .bookmark && $0.chapterIndex == currentChapterIndex
        }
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

                if store.preferences.showReaderStatusBarHeader {
                    subtleBottomFooter
                }
            }

            if showControls {
                controlsOverlay
            }
        }
        .statusBarHidden(!showControls && !showingDrawer)
        .keepScreenAwake(store.preferences.keepScreenAwakeWhileReading)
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
            searchSheet
        }
        .sheet(item: $editingAnnotation) { item in
            AnnotationEditorSheet(annotation: item)
        }
        .sheet(item: $bookForMetadata) { b in
            BookMetadataEditorSheet(book: b)
        }
    }

    // MARK: - Dual-Layer Header & Footer

    private var subtleTopHeader: some View {
        HStack {
            Text(currentChapter?.title ?? book.title)
                .lineLimit(1)
            Spacer()
        }
        .font(.system(size: 11, weight: .regular))
        .foregroundStyle(store.preferences.activeTextColor.opacity(0.55))
        .padding(.horizontal, CGFloat(store.preferences.novelHorizontalMargin))
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private var subtleBottomFooter: some View {
        HStack(spacing: 10) {
            Text(String(format: "%.1f%%", min(100.0, max(0.0, overallProgress * 100.0))))
                .monospacedDigit()

            if totalPagesInChapter > 1 {
                Text("\(pageInChapter + 1)/\(totalPagesInChapter)")
                    .monospacedDigit()
            }

            Spacer()

            Text(currentTimeText)
                .monospacedDigit()
            batteryIcon
        }
        .font(.system(size: 11, weight: .regular))
        .foregroundStyle(store.preferences.activeTextColor.opacity(0.55))
        .padding(.horizontal, CGFloat(store.preferences.novelHorizontalMargin))
        .padding(.top, 2)
        .padding(.bottom, 6)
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
                    saveReadingProgress(offsetInChapter: offset)
                },
                onSelectionAction: { action, selectedText, range in
                    handleSelection(action: action, quote: selectedText, range: range)
                },
                onTapAnnotation: { tapped in
                    editingAnnotation = tapped
                }
            )
        } else if let epubRootURL,
                  let href = currentChapter?.href {
            let chapterURL = epubRootURL.appendingPathComponent(href)
            EpubWebView(
                chapterURL: chapterURL,
                rootDirectoryURL: epubRootURL,
                annotations: currentChapterAnnotations,
                preferences: store.preferences,
                onTapCenter: { toggleControls() },
                onRequestPreviousChapter: {
                    if currentChapterIndex > 0 {
                        jumpToChapter(currentChapterIndex - 1, offset: 0)
                    }
                },
                onRequestNextChapter: {
                    if currentChapterIndex + 1 < chapters.count {
                        jumpToChapter(currentChapterIndex + 1, offset: 0)
                    }
                },
                onCreateAnnotation: { action, quote in
                    handleSelection(action: action, quote: quote, range: nil)
                }
            )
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
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                Spacer()

                NovelSettingsPanel(
                    panelMode: $bottomPanelMode,
                    currentChapterIndex: currentChapterIndex,
                    totalChapters: max(1, chapters.count),
                    currentChapterTitle: currentChapter?.title ?? book.title,
                    onOpenTOC: {
                        showingDrawer = true
                    },
                    onJumpToChapter: { idx in
                        jumpToChapter(idx, offset: 0)
                    }
                )
            }
        }
        .transition(.opacity)
    }

    private var floatingTopBar: some View {
        HStack {
            Button(action: onClose) {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .liquidGlassCircle(interactive: true)

            Spacer()

            topRightGlassCapsule
        }
        .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var topRightGlassCapsule: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 4) {
                topRightActionsRow
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
        } else {
            topRightActionsRow
                .liquidGlassCapsule(interactive: true)
        }
        #else
        topRightActionsRow
            .liquidGlassCapsule(interactive: true)
        #endif
    }

    private var topRightActionsRow: some View {
        HStack(spacing: 2) {
            Button {
                showingSearchSheet = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)

            Button {
                toggleBookmark()
            } label: {
                Image(systemName: isBookmarkedHere ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isBookmarkedHere ? Color.accentColor : .primary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)

            Menu {
                if book.format == .txt {
                    Button {
                        showingRulesSheet = true
                    } label: {
                        Label("编码与分章规则", systemImage: "text.alignleft")
                    }
                }
                Button {
                    bookForMetadata = store.books.first(where: { $0.id == book.id }) ?? book
                } label: {
                    Label("书目信息与标签", systemImage: "tag")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Search Sheet

    private var searchSheet: some View {
        NavigationStack {
            List {
                if searchResults.isEmpty && !searchQuery.isEmpty {
                    ContentUnavailableView.search(text: searchQuery)
                } else {
                    ForEach(searchResults) { hit in
                        Button {
                            jumpToChapter(hit.chapterIndex, offset: hit.offsetInChapter)
                            showingSearchSheet = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(hit.chapterTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                Text(hit.snippet)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
            .navigationTitle("全书搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchQuery, prompt: "输入关键词")
            .onSubmit(of: .search) { runSearch() }
            .onChange(of: searchQuery) { _, _ in runSearch() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showingSearchSheet = false }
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
            }
        }

        let startChapter = initialChapterIndex ?? book.currentChapterIndex
        currentChapterIndex = max(0, min(startChapter, max(0, chapters.count - 1)))
        targetCharOffset = initialCharOffset ?? book.currentCharOffset
        updateCurrentChapterText()
        isLoadingBook = false
        saveReadingProgress(offsetInChapter: max(0, targetCharOffset ?? 0))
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
            await MainActor.run {
                for (idx, text) in sliced {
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
        updateCurrentChapterText()
        if offset >= 0 {
            saveReadingProgress(offsetInChapter: offset)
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

    private func runSearch() {
        searchTask?.cancel()
        let query = searchQuery
        let currentChapters = chapters
        if book.format == .txt {
            let text = fullText
            searchTask = Task {
                let hits = await TxtParserService.shared.searchAsync(query: query, in: text, chapters: currentChapters)
                if !Task.isCancelled {
                    await MainActor.run {
                        searchResults = hits
                    }
                }
            }
        } else if let epubRootURL {
            searchResults = EpubParserService.shared.search(query: query, chapters: currentChapters, extractedRoot: epubRootURL)
        }
    }

    private func handleSelection(action: NovelSelectionAction, quote: String, range: NSRange?) {
        let kind: AnnotationKind = (action == .underline) ? .textUnderline : .textHighlight
        let item = AnnotationItem(
            bookId: book.id,
            kind: kind,
            color: .amber,
            quoteText: quote,
            chapterIndex: currentChapterIndex,
            chapterTitle: currentChapter?.title,
            rangeLocation: range?.location,
            rangeLength: range?.length
        )

        if action == .highlight || action == .underline {
            store.upsertAnnotation(item)
        } else {
            editingAnnotation = item
        }
    }

    private func toggleBookmark() {
        if let existing = store.annotations(for: book.id).first(where: {
            $0.kind == .bookmark && $0.chapterIndex == currentChapterIndex
        }) {
            store.deleteAnnotation(existing.id)
        } else {
            let preview = String(currentChapterText.prefix(80)).replacingOccurrences(of: "\n", with: " ")
            let bm = AnnotationItem(
                bookId: book.id,
                kind: .bookmark,
                color: .sky,
                quoteText: preview,
                chapterIndex: currentChapterIndex,
                chapterTitle: currentChapter?.title,
                rangeLocation: max(0, targetCharOffset ?? 0)
            )
            store.upsertAnnotation(bm)
        }
    }
}
