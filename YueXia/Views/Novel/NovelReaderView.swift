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

    @State private var isEpubRTL: Bool = false
    @State private var epubNavigationToken: UUID = UUID()
    @State private var activeFootnote: EpubFootnotePayload?
    @State private var lightboxImage: EpubLightboxImage?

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
        .fullScreenCover(item: $lightboxImage) { item in
            EpubImageLightboxView(image: item.image, caption: item.caption) {
                lightboxImage = nil
            }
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
                onTapAnnotation: { tapped in
                    editingAnnotation = tapped
                },
                onTapFootnote: { payload in
                    activeFootnote = payload
                },
                onTapImage: { fileURL, dataURI, alt in
                    presentLightboxImage(fileURL: fileURL, dataURI: dataURI, alt: alt)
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
                .environment(\.layoutDirection, (isEpubRTL && bottomPanelMode == .progress) ? .rightToLeft : .leftToRight)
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
                isEpubRTL = epubData.isRTL
            }
        }

        let startChapter = initialChapterIndex ?? book.currentChapterIndex
        currentChapterIndex = max(0, min(startChapter, max(0, chapters.count - 1)))
        targetCharOffset = initialCharOffset ?? book.currentCharOffset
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

    private func jumpToChapter(_ index: Int, offset: Int) {
        let clamped = max(0, min(index, max(0, chapters.count - 1)))
        currentChapterIndex = clamped
        targetCharOffset = offset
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
