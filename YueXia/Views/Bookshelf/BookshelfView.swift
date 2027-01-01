import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MoveToSeriesPayload: Identifiable {
    let id = UUID()
    let bookIds: [UUID]
    let clearSelectionOnComplete: Bool
}

struct BookSharePayload: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct BookshelfView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding var selectedCategory: BookshelfCategory
    @Binding var isTabBarHidden: Bool
    let onOpenTarget: (ReaderLaunchTarget) -> Void

    @State private var searchText = ""

    @State private var isSelecting = false
    @State private var selectedBookIds: Set<UUID> = []
    @State private var pendingDeletion: [BookItem] = []

    private struct MergeBooksAlertPayload: Identifiable {
        let id = UUID()
        let sourceBookId: UUID
        let targetBookId: UUID
    }

    private struct ImportDuplicatePromptState: Identifiable {
        let id = UUID()
        let match: ImportDuplicateMatch
        let remainingConflictCount: Int
        let onResolve: (ImportConflictAction) -> Void
    }

    @State private var showingImporter = false
    @State private var showingWiFiTransfer = false
    @State private var showingNewSeriesAlert = false
    @State private var newSeriesTitle = ""
    @State private var moveToSeriesPayload: MoveToSeriesPayload?
    @State private var pendingDuplicatePrompt: ImportDuplicatePromptState?

    @State private var hoveredSeriesDropId: UUID?
    @State private var hoveredBookDropId: UUID?
    @State private var pendingMergePayload: MergeBooksAlertPayload?
    @State private var mergeSeriesTitle = ""

    @State private var editingBook: BookItem?
    @State private var sharingBook: BookSharePayload?
    @State private var selectedSeries: BookSeries?
    @State private var seriesPendingDissolve: BookSeries?
    @State private var presentedComicBook: BookItem?
    @State private var isImporting = false
    @State private var importSummaryForAlert: ImportBatchSummary?
    @State private var importBannerText: String?
    @State private var importBannerTask: Task<Void, Never>?
    @State private var pendingDragBookID: UUID? = nil
    @Namespace private var comicZoomNS

    private var gridColumns: [GridItem] {
        if horizontalSizeClass == .regular {
            return [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 14, alignment: .top)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 4)
    }

    private var activeViewMode: BookshelfViewMode {
        store.preferences.bookshelfViewMode
    }

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func booksInSeriesForCurrentCategory(_ series: BookSeries) -> [BookItem] {
        let all = store.booksInSeries(series)
        let filtered = (selectedCategory == .all) ? all : all.filter { selectedCategory.matches($0) }
        return filtered.sorted { lhs, rhs in
            compareByRecentReading(lhs, rhs)
        }
    }

    private var visibleSeries: [BookSeries] {
        guard trimmedSearchQuery.isEmpty else {
            return []
        }
        if selectedCategory == .all {
            return store.series
        }
        return store.series.filter { series in
            store.booksInSeries(series).contains { selectedCategory.matches($0) }
        }
    }

    private var standaloneBooks: [BookItem] {
        let validSeriesIds = Set(store.series.map(\.id))
        var list = store.books.filter { book in
            if trimmedSearchQuery.isEmpty,
               let sId = book.seriesId,
               validSeriesIds.contains(sId) {
                return false
            }
            if selectedCategory != .all && !selectedCategory.matches(book) {
                return false
            }
            if !trimmedSearchQuery.isEmpty {
                let q = trimmedSearchQuery.lowercased()
                let hitTitle = book.title.lowercased().contains(q)
                let hitAuthor = book.author.lowercased().contains(q)
                let hitOriginalTitle = (book.originalTitle ?? "").lowercased().contains(q)
                return hitTitle || hitAuthor || hitOriginalTitle
            }
            return true
        }

        list.sort { lhs, rhs in
            compareByRecentReading(lhs, rhs)
        }
        return list
    }

    private func compareByRecentReading(_ lhs: BookItem, _ rhs: BookItem) -> Bool {
        if lhs.isPinned != rhs.isPinned {
            return lhs.isPinned && !rhs.isPinned
        }
        let lhsDate = lhs.lastOpenedAt ?? lhs.addedAt
        let rhsDate = rhs.lastOpenedAt ?? rhs.addedAt
        if lhsDate != rhsDate {
            return lhsDate > rhsDate
        }
        return lhs.addedAt > rhs.addedAt
    }

    private var allSelectableBooksSelected: Bool {
        !standaloneBooks.isEmpty && standaloneBooks.allSatisfy { selectedBookIds.contains($0.id) }
    }

    private var selectedBooks: [BookItem] {
        store.books.filter { selectedBookIds.contains($0.id) }
    }

    private var selectedComicIds: [UUID] {
        selectedBooks.filter { $0.format.isComic }.map(\.id)
    }

    private var allSelectedBooksPinned: Bool {
        !selectedBooks.isEmpty && selectedBooks.allSatisfy(\.isPinned)
    }

    private var importSummaryAlertPresented: Binding<Bool> {
        Binding(
            get: { importSummaryForAlert != nil },
            set: { if !$0 { importSummaryForAlert = nil } }
        )
    }

    private var mergeBooksAlertPresented: Binding<Bool> {
        Binding(
            get: { pendingMergePayload != nil },
            set: {
                if !$0 {
                    pendingMergePayload = nil
                    mergeSeriesTitle = ""
                }
            }
        )
    }

    private var dissolveSeriesAlertPresented: Binding<Bool> {
        Binding(
            get: { seriesPendingDissolve != nil },
            set: { if !$0 { seriesPendingDissolve = nil } }
        )
    }

    private var deleteBooksAlertPresented: Binding<Bool> {
        Binding(
            get: { !pendingDeletion.isEmpty },
            set: { if !$0 { pendingDeletion = [] } }
        )
    }

    var body: some View {
        NavigationStack {
            applyAlerts(
                to: applySheets(
                    to: applyNavigationDestinations(
                        to: bookshelfLifecycleContent
                    )
                )
            )
        }
    }

    private var bookshelfCanvas: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            if store.books.isEmpty && store.series.isEmpty {
                emptyStateView
            } else {
                mainLibraryScroll
            }

            if isSelecting {
                batchActionBar
            }

            if isImporting && pendingDuplicatePrompt == nil {
                ProgressView("正在后台导入并解析...")
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            if let banner = importBannerText, !isImporting {
                VStack {
                    Text(banner)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                        .padding(.top, 8)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    private var bookshelfLifecycleContent: some View {
        bookshelfCanvas
            .simultaneousGesture(
                TapGesture()
                    .onEnded {
                        if pendingDragBookID != nil {
                            resetDragState()
                        }
                    }
            )
            .onChange(of: selectedCategory) { _, _ in
                resetDragState()
            }
            .onAppear {
                syncTabBarHidden()
            }
            .onChange(of: isSelecting) { _, newValue in
                if newValue {
                    resetDragState()
                }
                syncTabBarHidden()
            }
            .onChange(of: selectedSeries) { _, newValue in
                if newValue == nil {
                    syncTabBarHidden()
                }
            }
            .onChange(of: presentedComicBook) { _, _ in
                syncTabBarHidden()
            }
            .onDisappear {
                resetDragState()
                if presentedComicBook == nil && selectedSeries == nil {
                    isTabBarHidden = false
                }
            }
            .navigationTitle(isSelecting ? "已选 \(selectedBookIds.count) 本" : selectedCategory.menuTitle)
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, prompt: "搜索书籍")
            .toolbar {
                bookshelfToolbar
            }
    }

    @ToolbarContentBuilder
    private var bookshelfToolbar: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                GlassCloseButton(inToolbar: true) {
                    exitSelectionMode()
                }
                .accessibilityLabel("退出多选")
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button(allSelectableBooksSelected ? "取消全选" : "全选") {
                    if allSelectableBooksSelected {
                        selectedBookIds.removeAll()
                    } else {
                        selectedBookIds = Set(standaloneBooks.map(\.id))
                    }
                }
                .disabled(standaloneBooks.isEmpty)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        presentDocumentPicker(fromMenu: true)
                    } label: {
                        Label("导入文件", systemImage: "doc.badge.plus")
                    }

                    Button {
                        showingWiFiTransfer = true
                    } label: {
                        Label("Wi-Fi 传书", systemImage: "wifi")
                    }

                    Button {
                        showingNewSeriesAlert = true
                    } label: {
                        Label("新建分组", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
    }

    private func applyNavigationDestinations<Content: View>(to content: Content) -> some View {
        content
            .navigationDestination(item: $selectedSeries) { series in
                SeriesDetailView(
                    series: series,
                    filterCategory: selectedCategory,
                    isParentTabBarHidden: $isTabBarHidden,
                    onOpenBook: { book in
                        onOpenTarget(ReaderLaunchTarget(bookId: book.id))
                    }
                )
            }
            .navigationDestination(item: $presentedComicBook) { comicBook in
                ComicReaderView(
                    book: comicBook,
                    initialPageIndex: nil,
                    focusAnnotationId: nil,
                    onOpenNextVolume: { nextBook in
                        if nextBook.isComicExperience {
                            presentedComicBook = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                presentedComicBook = nextBook
                            }
                        } else {
                            presentedComicBook = nil
                            onOpenTarget(ReaderLaunchTarget(bookId: nextBook.id))
                        }
                    },
                    onClose: {}
                )
                .toolbar(.hidden, for: .navigationBar)
                .toolbar(.hidden, for: .tabBar)
                .navigationBarBackButtonHidden(true)
                .ifAvailableZoomDestination(sourceID: comicBook.id, in: comicZoomNS)
            }
    }

    private func applySheets<Content: View>(to content: Content) -> some View {
        content
            .sheet(item: $editingBook) { book in
                BookMetadataEditorSheet(book: book)
            }
            .sheet(item: $sharingBook) { payload in
                ShareSheet(items: payload.urls)
            }
            .sheet(isPresented: $showingWiFiTransfer) {
                WiFiTransferView()
            }
            .sheet(item: $moveToSeriesPayload) { payload in
                MoveToSeriesSheetView(
                    payload: payload,
                    onComplete: { clearSelection in
                        moveToSeriesPayload = nil
                        if clearSelection {
                            triggerBatchActionHaptic()
                            exitSelectionMode()
                        }
                    },
                    onCancel: {
                        moveToSeriesPayload = nil
                    }
                )
            }
            .sheet(isPresented: $showingImporter) {
                NativeDocumentPicker(
                    contentTypes: [.plainText, .zip, UTType(filenameExtension: "cbz") ?? .zip, .folder],
                    allowsMultipleSelection: true,
                    onPick: { urls in
                        showingImporter = false
                        importURLs(urls)
                    },
                    onCancel: {
                        showingImporter = false
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(item: $pendingDuplicatePrompt) { prompt in
                ImportDuplicateSheetView(
                    match: prompt.match,
                    remainingConflictCount: prompt.remainingConflictCount,
                    onResolve: prompt.onResolve
                )
                .presentationDetents([.medium, .large])
                .interactiveDismissDisabled(true)
                .onDisappear {
                    prompt.onResolve(.skip)
                }
            }
    }

    private func applyAlerts<Content: View>(to content: Content) -> some View {
        content
            .alert("导入结果", isPresented: importSummaryAlertPresented, presenting: importSummaryForAlert) { summary in
                if !summary.failedItems.isEmpty {
                    Button("仅重试失败项") {
                        let retryURLs = summary.failedItems.map(\.url)
                        importSummaryForAlert = nil
                        importURLs(retryURLs)
                    }
                }
                Button("关闭", role: .cancel) {}
            } message: { summary in
                let failedNames = summary.failedItems.prefix(3).map(\.fileName).joined(separator: "、")
                let failDetail = summary.failedItems.count > 3
                    ? "\(failedNames) 等 \(summary.failedItems.count) 项导入失败。"
                    : "\(failedNames) 导入失败。"
                Text("\(summary.conciseBannerText)\n\(failDetail)请检查文件内容、访问权限与可用空间。")
            }
            .alert("新建分组", isPresented: $showingNewSeriesAlert) {
                TextField("输入分组名称", text: $newSeriesTitle)
                Button("创建") {
                    let clean = newSeriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        _ = store.createSeries(title: clean)
                    }
                    newSeriesTitle = ""
                }
                Button("取消", role: .cancel) {
                    newSeriesTitle = ""
                }
            }
            .alert("合并为新分组", isPresented: mergeBooksAlertPresented) {
                TextField("输入分组名称", text: $mergeSeriesTitle)
                Button("创建") {
                    if let payload = pendingMergePayload {
                        let clean = mergeSeriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalTitle = clean.isEmpty ? "新分组" : clean
                        _ = store.createSeries(title: finalTitle, bookIDs: [payload.targetBookId, payload.sourceBookId])
                    }
                    pendingMergePayload = nil
                    mergeSeriesTitle = ""
                }
                Button("取消", role: .cancel) {
                    pendingMergePayload = nil
                    mergeSeriesTitle = ""
                }
            } message: {
                Text("将这两本书合并到同一个分组中")
            }
            .alert("解散分组", isPresented: dissolveSeriesAlertPresented, presenting: seriesPendingDissolve) { series in
                Button("解散分组", role: .destructive) {
                    store.deleteSeries(series, deleteBooks: false)
                    seriesPendingDissolve = nil
                }
                Button("取消", role: .cancel) {
                    seriesPendingDissolve = nil
                }
            } message: { series in
                Text("将解散分组「\(series.title)」，组内书籍将移回书架，不会删除书籍文件。")
            }
            .alert("删除书籍", isPresented: deleteBooksAlertPresented, presenting: pendingDeletion) { targets in
                Button("删除（\(targets.count) 本）", role: .destructive) {
                    guard store.deleteBooks(targets) else { return }
                    triggerBatchActionHaptic()
                    exitSelectionMode()
                }
                Button("取消", role: .cancel) {}
            } message: { targets in
                Text(BookDeletionSummary.message(for: targets))
            }
    }

    // MARK: - Main Content

    private var mainLibraryScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch activeViewMode {
                case .grid:
                    gridBooksView
                case .list:
                    listBooksView
                }

                Spacer(minLength: isSelecting ? 92 : 28)
            }
            .padding(.top, 8)
        }
    }

    // MARK: - View Modes

    private var gridBooksView: some View {
        LazyVGrid(columns: gridColumns, spacing: 20) {
            ForEach(visibleSeries) { series in
                seriesCardButton(series)
            }

            ForEach(standaloneBooks) { book in
                bookCardButton(book)
            }
        }
        .padding(.horizontal, 16)
    }

    private func seriesCardButton(_ series: BookSeries) -> some View {
        let seriesBooks = booksInSeriesForCurrentCategory(series)
        return VStack(alignment: .center, spacing: 6) {
            Button {
                guard !isSelecting else { return }
                selectedSeries = series
            } label: {
                SeriesCoverCardView(
                    series: series,
                    books: seriesBooks,
                    showCaption: false,
                    isDropTargeted: hoveredSeriesDropId == series.id
                )
            }
            .buttonStyle(.plain)
            .scaleEffect(hoveredSeriesDropId == series.id ? 1.06 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.72), value: hoveredSeriesDropId == series.id)
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contextMenu {
                Button(role: .destructive) {
                    seriesPendingDissolve = series
                } label: {
                    Label("解散分组", systemImage: "folder.badge.minus")
                }
            }
            .dropDestination(for: String.self) { items, _ in
                handleDropOnSeries(items: items, targetSeries: series)
            } isTargeted: { targeted in
                updateSeriesDropTarget(seriesId: series.id, targeted: targeted)
            }

            Text(series.title)
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !isSelecting else { return }
                    selectedSeries = series
                }
        }
        .opacity(isSelecting ? 0.55 : 1.0)
        .allowsHitTesting(!isSelecting)
    }

    private var listBooksView: some View {
        let rowShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let seriesList = visibleSeries
        let books = standaloneBooks
        let lastSeriesId = seriesList.last?.id
        let lastBookId = books.last?.id
        return LazyVStack(spacing: 0) {
            ForEach(seriesList) { series in
                let seriesBooks = booksInSeriesForCurrentCategory(series)
                Button {
                    guard !isSelecting else { return }
                    selectedSeries = series
                } label: {
                    seriesListRow(series: series, books: seriesBooks)
                }
                .buttonStyle(.plain)
                .scaleEffect(hoveredSeriesDropId == series.id ? 1.02 : 1.0)
                .animation(.spring(response: 0.25, dampingFraction: 0.72), value: hoveredSeriesDropId == series.id)
                .contentShape(Rectangle())
                .contentShape(.contextMenuPreview, rowShape)
                .dropDestination(for: String.self) { items, _ in
                    handleDropOnSeries(items: items, targetSeries: series)
                } isTargeted: { targeted in
                    updateSeriesDropTarget(seriesId: series.id, targeted: targeted)
                }
                .contextMenu {
                    Button(role: .destructive) {
                        seriesPendingDissolve = series
                    } label: {
                        Label("解散分组", systemImage: "folder.badge.minus")
                    }
                }
                .opacity(isSelecting ? 0.55 : 1.0)
                .allowsHitTesting(!isSelecting)

                if series.id != lastSeriesId || !books.isEmpty {
                    Divider()
                        .padding(.leading, 72)
                        .padding(.trailing, 4)
                }
            }

            ForEach(books) { book in
                bookListRow(book: book)

                if book.id != lastBookId {
                    Divider()
                        .padding(.leading, 72)
                        .padding(.trailing, 4)
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private func bookCardButton(_ book: BookItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let isUnread = book.progress <= 0.0001
        return VStack(alignment: .center, spacing: 6) {
            optionalBookDrag(
                Button {
                    handleBookTap(book)
                } label: {
                    BookCoverCardView(
                        book: book,
                        showProgress: false,
                        showPlaceholderTitle: true,
                        showFormatBadge: false,
                        isSelectable: isSelecting,
                        isSelected: selectedBookIds.contains(book.id),
                        isDropTargeted: hoveredBookDropId == book.id
                    )
                    .ifAvailableZoomSource(id: book.id, in: comicZoomNS)
                }
                .buttonStyle(.plain)
                .scaleEffect(hoveredBookDropId == book.id ? 1.04 : 1.0)
                .animation(.spring(response: 0.25, dampingFraction: 0.72), value: hoveredBookDropId == book.id)
                .contentShape(.contextMenuPreview, shape)
                .contentShape(.dragPreview, shape),
                for: book
            )
            .contextMenu {
                bookContextMenu(book)
            }
            .dropDestination(for: String.self) { items, _ in
                handleDropOnBook(items: items, targetBook: book)
            } isTargeted: { targeted in
                updateBookDropTarget(bookId: book.id, targeted: targeted)
            }

            Text(isUnread ? "未读" : BookCoverCardView.formattedProgress(book.progress))
                .font(.system(size: 11))
                .foregroundStyle(isUnread ? BookCoverCardView.unreadAccentColor : Color.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .onTapGesture {
                    handleBookTap(book)
                }
        }
    }

    private func dragPreviewCard(for book: BookItem) -> some View {
        BookCoverCardView(
            book: book,
            showProgress: false,
            showPlaceholderTitle: true,
            showFormatBadge: false,
            showPinBadge: false
        )
        .environment(store)
        .frame(width: 96)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 2.5)
        )
        .shadow(color: .black.opacity(0.32), radius: 14, x: 0, y: 8)
        .padding(6)
    }

    private func handleBookTap(_ book: BookItem) {
        if isSelecting {
            if selectedBookIds.contains(book.id) {
                selectedBookIds.remove(book.id)
            } else {
                selectedBookIds.insert(book.id)
            }
        } else if book.isComicExperience {
            presentedComicBook = book
        } else {
            onOpenTarget(ReaderLaunchTarget(bookId: book.id))
        }
    }

    private func exitSelectionMode() {
        isSelecting = false
        selectedBookIds.removeAll()
    }

    private func triggerBatchActionHaptic() {
        if store.preferences.enableHapticFeedback {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    private func performBatchTogglePin() {
        let targets = selectedBooks
        guard !targets.isEmpty else { return }
        let shouldPin = !allSelectedBooksPinned
        for book in targets where book.isPinned != shouldPin {
            store.togglePin(book: book)
        }
        triggerBatchActionHaptic()
        exitSelectionMode()
    }

    private func syncTabBarHidden() {
        isTabBarHidden = isSelecting || presentedComicBook != nil
    }

    // MARK: - Drag & Drop Handlers

    private func resetDragState() {
        pendingDragBookID = nil
        hoveredSeriesDropId = nil
        hoveredBookDropId = nil
    }

    private func updateSeriesDropTarget(seriesId: UUID, targeted: Bool) {
        guard !isSelecting else {
            if hoveredSeriesDropId == seriesId { hoveredSeriesDropId = nil }
            return
        }
        if targeted {
            if hoveredSeriesDropId != seriesId {
                hoveredSeriesDropId = seriesId
                if store.preferences.enableHapticFeedback {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            }
        } else if hoveredSeriesDropId == seriesId {
            hoveredSeriesDropId = nil
        }
    }

    private func updateBookDropTarget(bookId: UUID, targeted: Bool) {
        guard !isSelecting, pendingDragBookID != bookId else {
            if hoveredBookDropId == bookId { hoveredBookDropId = nil }
            return
        }
        if targeted {
            if hoveredBookDropId != bookId {
                hoveredBookDropId = bookId
                if store.preferences.enableHapticFeedback {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            }
        } else if hoveredBookDropId == bookId {
            hoveredBookDropId = nil
        }
    }

    private func handleDropOnSeries(items: [String], targetSeries: BookSeries) -> Bool {
        defer {
            resetDragState()
        }
        guard !isSelecting,
              let raw = items.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              let bookId = UUID(uuidString: raw),
              store.books.contains(where: { $0.id == bookId }) else {
            return false
        }
        store.assignBook(bookId, toSeries: targetSeries.id)
        if store.preferences.enableHapticFeedback {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        return true
    }

    private func handleDropOnBook(items: [String], targetBook: BookItem) -> Bool {
        defer {
            resetDragState()
        }
        guard !isSelecting,
              let raw = items.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              let sourceId = UUID(uuidString: raw),
              sourceId != targetBook.id,
              let sourceBook = store.books.first(where: { $0.id == sourceId }) else {
            return false
        }
        let sourceAuthor = sourceBook.author.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetAuthor = targetBook.author.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sourceAuthor.isEmpty && sourceAuthor == targetAuthor {
            mergeSeriesTitle = targetAuthor
        } else {
            mergeSeriesTitle = "新分组"
        }
        pendingMergePayload = MergeBooksAlertPayload(sourceBookId: sourceId, targetBookId: targetBook.id)
        if store.preferences.enableHapticFeedback {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        return true
    }

    @ViewBuilder
    private func optionalBookDrag<Content: View>(_ content: Content, for book: BookItem) -> some View {
        if isSelecting {
            content
        } else {
            content
                .onDrag {
                    DispatchQueue.main.async {
                        pendingDragBookID = book.id
                    }
                    return NSItemProvider(object: book.id.uuidString as NSString)
                } preview: {
                    dragPreviewCard(for: book)
                }
        }
    }

    // MARK: - List Rows, Batch Bar & Context Menu

    private func bookListRow(book: BookItem) -> some View {
        let rowShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return optionalBookDrag(
            Button {
                handleBookTap(book)
            } label: {
                BookListRowView(
                    book: book,
                    zoomNamespace: comicZoomNS,
                    isSelectable: isSelecting,
                    isSelected: selectedBookIds.contains(book.id),
                    isDropTargeted: hoveredBookDropId == book.id
                )
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .contentShape(.contextMenuPreview, rowShape)
            .contentShape(.dragPreview, rowShape),
            for: book
        )
        .contextMenu {
            bookContextMenu(book)
        }
        .dropDestination(for: String.self) { items, _ in
            handleDropOnBook(items: items, targetBook: book)
        } isTargeted: { targeted in
            updateBookDropTarget(bookId: book.id, targeted: targeted)
        }
    }

    private func seriesListRow(series: BookSeries, books: [BookItem]) -> some View {
        let isTargeted = hoveredSeriesDropId == series.id
        return HStack(spacing: 16) {
            SeriesCoverCardView(
                series: series,
                books: books,
                showCaption: false,
                isDropTargeted: isTargeted
            )
            .frame(width: 52)
            VStack(alignment: .leading, spacing: 6) {
                Text(series.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(books.count) 册")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: isTargeted ? 1.5 : 0)
        )
        .contentShape(Rectangle())
    }

    private var batchActionBar: some View {
        let hasCompressionAction = !selectedComicIds.isEmpty
        return VStack {
            Spacer()
            HStack(spacing: hasCompressionAction ? 8 : 16) {
                batchActionButton(
                    title: allSelectedBooksPinned ? "取消置顶" : "置顶",
                    systemImage: allSelectedBooksPinned ? "pin.slash" : "pin",
                    disabled: selectedBookIds.isEmpty
                ) {
                    performBatchTogglePin()
                }

                batchActionButton(
                    title: "分组",
                    systemImage: "folder",
                    disabled: selectedBookIds.isEmpty
                ) {
                    moveToSeriesPayload = MoveToSeriesPayload(
                        bookIds: Array(selectedBookIds),
                        clearSelectionOnComplete: true
                    )
                }

                batchActionButton(
                    title: "分享",
                    systemImage: "square.and.arrow.up",
                    disabled: selectedBookIds.isEmpty
                ) {
                    let urls = selectedBooks
                        .map { store.fileURL(for: $0) }
                        .filter { FileManager.default.fileExists(atPath: $0.path) }
                    if !urls.isEmpty {
                        sharingBook = BookSharePayload(urls: urls)
                    }
                }

                if hasCompressionAction {
                    batchActionButton(
                        title: "压缩",
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        disabled: false
                    ) {
                        let ids = selectedComicIds
                        guard !ids.isEmpty else { return }
                        store.enqueueComicCompression(bookIDs: ids)
                        triggerBatchActionHaptic()
                        exitSelectionMode()
                    }
                }

                batchActionButton(
                    title: "删除",
                    systemImage: "trash",
                    tint: .red,
                    disabled: selectedBookIds.isEmpty,
                    role: .destructive
                ) {
                    pendingDeletion = selectedBooks
                }
            }
            .padding(.horizontal, hasCompressionAction ? 14 : 20)
            .padding(.vertical, 10)
            .liquidGlassCapsule(interactive: true)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private func batchActionButton(
        title: String,
        systemImage: String,
        tint: Color = .primary,
        disabled: Bool,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .medium))
                    .frame(height: 22)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(minWidth: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : tint)
        .disabled(disabled)
    }

    private func bookContextMenuHeader(for book: BookItem) -> String {
        let author = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        if !author.isEmpty {
            return "\(book.title)\n作者：\(author)"
        }
        return book.title
    }

    @ViewBuilder
    private func bookContextMenu(_ book: BookItem) -> some View {
        Section(bookContextMenuHeader(for: book)) {
            Button {
                resetDragState()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isSelecting = true
                        selectedBookIds = [book.id]
                    }
                }
            } label: {
                Label("选择", systemImage: "checkmark.circle")
            }

            Button {
                store.togglePin(book: book)
            } label: {
                Label(book.isPinned ? "取消置顶" : "置顶", systemImage: book.isPinned ? "pin.slash" : "pin")
            }

            Button {
                moveToSeriesPayload = MoveToSeriesPayload(
                    bookIds: [book.id],
                    clearSelectionOnComplete: false
                )
            } label: {
                Label("分组", systemImage: "folder")
            }
        }
        .tint(.primary)

        Section {
            Button {
                editingBook = book
            } label: {
                Label("编辑", systemImage: "pencil")
            }

            Button {
                let fileURL = store.fileURL(for: book)
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    sharingBook = BookSharePayload(urls: [fileURL])
                }
            } label: {
                Label("分享", systemImage: "square.and.arrow.up")
            }

            if book.format.isComic {
                Button {
                    store.enqueueComicCompression(bookIDs: [book.id])
                } label: {
                    Label("压缩", systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }
        }
        .tint(.primary)

        Section {
            Button(role: .destructive) {
                pendingDeletion = [book]
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 78, height: 78)
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(spacing: 6) {
                    Text("书架还是空的")
                        .font(.title2.weight(.bold))
                    Text("从「文件」App、AirDrop、或通过 Wi-Fi 传书导入小说与漫画")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                }

                HStack(spacing: 8) {
                    ForEach(["TXT", "CBZ", "ZIP"], id: \.self) { fmt in
                        Text(fmt)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                }

                VStack(spacing: 10) {
                    Button {
                        presentDocumentPicker(fromMenu: false)
                    } label: {
                        Label("导入文件", systemImage: "doc.badge.plus")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                    }

                    Button {
                        showingWiFiTransfer = true
                    } label: {
                        Label("Wi-Fi 传书", systemImage: "wifi")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(.horizontal, 36)
                .padding(.top, 4)

                Label("所有文件仅保存在本机沙盒，不上传任何第三方服务器", systemImage: "lock.shield")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 6)
            }

            Spacer()
        }
    }

    private func presentDocumentPicker(fromMenu: Bool) {
        if fromMenu {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                showingImporter = true
            }
        } else {
            showingImporter = true
        }
    }

    private enum BatchDuplicateDecision {
        case skipAll
        case keepAll
    }

    private func promptDuplicateResolution(
        match: ImportDuplicateMatch,
        remainingConflictCount: Int
    ) async -> ImportConflictAction {
        await withCheckedContinuation { continuation in
            var didResume = false
            pendingDuplicatePrompt = ImportDuplicatePromptState(
                match: match,
                remainingConflictCount: remainingConflictCount
            ) { action in
                guard !didResume else { return }
                didResume = true
                pendingDuplicatePrompt = nil
                continuation.resume(returning: action)
            }
        }
    }

    private func showImportBanner(_ text: String) {
        importBannerTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            importBannerText = text
        }
        importBannerTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                importBannerText = nil
            }
        }
    }

    private func importURLs(_ urls: [URL]) {
        guard !urls.isEmpty, !isImporting else { return }
        isImporting = true
        Task {
            let scopedAccess = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
            defer {
                for (url, accessed) in scopedAccess where accessed {
                    url.stopAccessingSecurityScopedResource()
                }
                isImporting = false
            }

            var batchDecision: BatchDuplicateDecision? = nil
            var summary = ImportBatchSummary()

            importLoop: for (index, url) in urls.enumerated() {
                let duplicate = await store.findDuplicateAsync(for: url)
                if let duplicate {
                    if duplicate.reason == .identicalContent {
                        summary.skippedNames.append(url.lastPathComponent)
                        continue
                    }

                    if batchDecision == .skipAll {
                        summary.skippedNames.append(url.lastPathComponent)
                        continue
                    }
                    if batchDecision == .keepAll {
                        if await store.importURL(url) != nil {
                            summary.importedCount += 1
                        } else {
                            summary.failedItems.append(ImportFailureItem(url: url, fileName: url.lastPathComponent))
                        }
                        continue
                    }

                    let remainingPendingCount = urls.count - index
                    let action = await promptDuplicateResolution(
                        match: duplicate,
                        remainingConflictCount: remainingPendingCount
                    )

                    switch action {
                    case .skip:
                        summary.skippedNames.append(url.lastPathComponent)
                        continue
                    case .skipAll:
                        batchDecision = .skipAll
                        summary.skippedNames.append(url.lastPathComponent)
                        continue
                    case .keepBoth:
                        if await store.importURL(url) != nil {
                            summary.importedCount += 1
                        } else {
                            summary.failedItems.append(ImportFailureItem(url: url, fileName: url.lastPathComponent))
                        }
                    case .keepAll:
                        batchDecision = .keepAll
                        if await store.importURL(url) != nil {
                            summary.importedCount += 1
                        } else {
                            summary.failedItems.append(ImportFailureItem(url: url, fileName: url.lastPathComponent))
                        }
                    case .replace(let preserveProgress, let updateMetadata):
                        if await store.replaceBook(
                            duplicate.existingBook,
                            with: url,
                            preserveProgress: preserveProgress,
                            updateMetadata: updateMetadata
                        ) != nil {
                            summary.replacedCount += 1
                        } else {
                            summary.failedItems.append(ImportFailureItem(url: url, fileName: url.lastPathComponent))
                        }
                    case .cancelAll:
                        break importLoop
                    }
                } else {
                    if await store.importURL(url) != nil {
                        summary.importedCount += 1
                    } else {
                        summary.failedItems.append(ImportFailureItem(url: url, fileName: url.lastPathComponent))
                    }
                }
            }

            if !summary.failedItems.isEmpty {
                importSummaryForAlert = summary
            } else if summary.hasAnyOutcome && (!summary.skippedNames.isEmpty || summary.totalSucceeded > 0) {
                showImportBanner(summary.conciseBannerText)
            }
            if summary.totalSucceeded > 0 {
                triggerBatchActionHaptic()
            }
        }
    }
}

enum ImportConflictAction {
    case skip
    case skipAll
    case replace(preserveProgress: Bool, updateMetadata: Bool)
    case keepBoth
    case keepAll
    case cancelAll
}

struct ImportDuplicateSheetView: View {
    let match: ImportDuplicateMatch
    let remainingConflictCount: Int
    let onResolve: (ImportConflictAction) -> Void

    @State private var preserveProgress = true
    @State private var updateMetadata = true

    init(
        match: ImportDuplicateMatch,
        remainingConflictCount: Int,
        onResolve: @escaping (ImportConflictAction) -> Void
    ) {
        self.match = match
        self.remainingConflictCount = remainingConflictCount
        self.onResolve = onResolve
    }

    private var formattedIncomingSize: String {
        ByteCountFormatter.string(fromByteCount: match.incomingFileSize, countStyle: .file)
    }

    private var existingProgressText: String {
        if match.existingBook.progress <= 0.0001 {
            return "未读"
        }
        return "已读 \(BookCoverCardView.formattedProgress(match.existingBook.progress))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("冲突详情") {
                    HStack {
                        Label("匹配原因", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Text(match.reason.displayDescription)
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("待导入")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(match.incomingFileName)
                            .font(.body.weight(.medium))
                            .lineLimit(2)
                        HStack(spacing: 8) {
                            Text(match.incomingFormat.displayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.16), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                            Text(formattedIncomingSize)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("书库已有")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(match.existingBook.title)
                            .font(.body.weight(.medium))
                            .lineLimit(2)
                        HStack(spacing: 8) {
                            Text(match.existingBook.formatDisplayBadge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.16), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                            Text(match.existingBook.formattedFileSize)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(existingProgressText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    Toggle("保留原阅读进度", isOn: $preserveProgress)
                    Toggle("按新文件更新元数据", isOn: $updateMetadata)
                } header: {
                    Text("覆盖替换选项")
                } footer: {
                    Text("关闭“保留原阅读进度”会将进度重置为未读；关闭“按新文件更新元数据”会保留原有书名、作者与原名。")
                }

                Section("处理方式") {
                    Button {
                        onResolve(.replace(preserveProgress: preserveProgress, updateMetadata: updateMetadata))
                    } label: {
                        Label("覆盖替换", systemImage: "arrow.triangle.2.circlepath")
                    }

                    Button {
                        onResolve(.keepBoth)
                    } label: {
                        Label("保留两者", systemImage: "doc.on.doc")
                    }

                    Button(role: .cancel) {
                        onResolve(.skip)
                    } label: {
                        Label("跳过", systemImage: "forward")
                    }
                }

                if remainingConflictCount > 1 {
                    Section("批量处理后续冲突") {
                        Button {
                            onResolve(.skipAll)
                        } label: {
                            Label("全部跳过", systemImage: "forward.end")
                        }

                        Button {
                            onResolve(.keepAll)
                        } label: {
                            Label("全部保留", systemImage: "square.stack.3d.up")
                        }
                    }
                }
            }
            .navigationTitle(remainingConflictCount > 1 ? "发现重复书籍（待处理 \(remainingConflictCount) 项）" : "发现重复书籍")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) {
                        onResolve(.cancelAll)
                    }
                }
            }
        }
    }
}

struct MoveToSeriesSheetView: View {
    @Environment(LibraryStore.self) private var store
    let payload: MoveToSeriesPayload
    let onComplete: (Bool) -> Void
    let onCancel: () -> Void

    @State private var newSeriesTitle = ""

    var body: some View {
        let validSeriesIds = Set(store.series.map(\.id))
        let targetBooks = store.books.filter { payload.bookIds.contains($0.id) }
        let hasGroupedTarget = targetBooks.contains { book in
            guard let sId = book.seriesId else { return false }
            return validSeriesIds.contains(sId)
        }
        let trimmedNewTitle = newSeriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        NavigationStack {
            Form {
                Section("新建分组并移入") {
                    TextField("输入新分组名称", text: $newSeriesTitle)
                    Button {
                        guard !trimmedNewTitle.isEmpty else { return }
                        let created = store.createSeries(title: trimmedNewTitle)
                        store.assignBooks(payload.bookIds, toSeries: created.id)
                        newSeriesTitle = ""
                        onComplete(payload.clearSelectionOnComplete)
                    } label: {
                        Label("创建并移入", systemImage: "folder.badge.plus")
                    }
                    .disabled(trimmedNewTitle.isEmpty)
                }

                Section("已有分组") {
                    if store.series.isEmpty {
                        Text("暂无已有分组")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.series) { series in
                            let allInSeries = !targetBooks.isEmpty && targetBooks.allSatisfy { $0.seriesId == series.id }
                            Button {
                                store.assignBooks(payload.bookIds, toSeries: series.id)
                                newSeriesTitle = ""
                                onComplete(payload.clearSelectionOnComplete)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(series.title)
                                            .foregroundStyle(.primary)
                                        Text("\(store.booksInSeries(series).count) 册")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if allInSeries {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }

                if hasGroupedTarget {
                    Section {
                        Button(role: .destructive) {
                            store.assignBooks(payload.bookIds, toSeries: nil)
                            newSeriesTitle = ""
                            onComplete(payload.clearSelectionOnComplete)
                        } label: {
                            Label("移出分组", systemImage: "folder.badge.minus")
                        }
                    }
                }
            }
            .navigationTitle("移动到分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) {
                        newSeriesTitle = ""
                        onCancel()
                    }
                }
            }
        }
    }
}

struct NativeDocumentPicker: UIViewControllerRepresentable {
    var contentTypes: [UTType] = [.plainText, .zip, UTType(filenameExtension: "cbz") ?? .zip, .folder]
    var allowsMultipleSelection: Bool = true
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: NativeDocumentPicker
        init(_ parent: NativeDocumentPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}

extension View {
    @ViewBuilder
    func ifAvailableZoomSource(id: UUID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func ifAvailableZoomDestination(sourceID: UUID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
    }
}

enum BookDeletionSummary {
    static func message(for targets: [BookItem]) -> String {
        let names = targets.prefix(3).map { "《" + $0.title + "》" }.joined(separator: "、")
        let suffix = targets.count > 3 ? "等" : ""
        return "将永久删除" + names + suffix + "共 \(targets.count) 本书的本机文件、进度、书签和标注。此操作不可恢复。"
    }
}
