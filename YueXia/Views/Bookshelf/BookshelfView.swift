import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct BookshelfDragSessionObserver: UIViewRepresentable {
    let onDragActive: () -> Void
    let onDragEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDragActive: onDragActive, onDragEnded: onDragEnded)
    }

    func makeUIView(context: Context) -> ObserverHostView {
        let view = ObserverHostView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: ObserverHostView, context: Context) {
        context.coordinator.onDragActive = onDragActive
        context.coordinator.onDragEnded = onDragEnded
        uiView.attachIfNeeded()
    }

    static func dismantleUIView(_ uiView: ObserverHostView, coordinator: Coordinator) {
        uiView.detach()
    }

    final class ObserverHostView: UIView {
        weak var coordinator: Coordinator?
        private weak var attachedView: UIView?
        private var dropInteraction: UIDropInteraction?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                attachIfNeeded()
            } else {
                detach()
            }
        }

        func attachIfNeeded() {
            guard attachedView == nil, let coordinator else { return }
            var responder: UIResponder? = self
            var targetView: UIView?
            while let next = responder?.next {
                if let vc = next as? UIViewController {
                    targetView = vc.view
                    break
                }
                responder = next
            }
            guard let host = targetView ?? superview else { return }
            let interaction = UIDropInteraction(delegate: coordinator)
            host.addInteraction(interaction)
            attachedView = host
            dropInteraction = interaction
        }

        func detach() {
            if let host = attachedView, let interaction = dropInteraction {
                host.removeInteraction(interaction)
            }
            attachedView = nil
            dropInteraction = nil
        }
    }

    final class Coordinator: NSObject, UIDropInteractionDelegate {
        var onDragActive: () -> Void
        var onDragEnded: () -> Void

        init(onDragActive: @escaping () -> Void, onDragEnded: @escaping () -> Void) {
            self.onDragActive = onDragActive
            self.onDragEnded = onDragEnded
        }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            true
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession) {
            onDragActive()
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
            onDragActive()
            return UIDropProposal(operation: .cancel)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
            onDragEnded()
        }
    }
}

private struct DragSourceHiddenModifier: ViewModifier {
    let isHidden: Bool
    func body(content: Content) -> some View {
        content
            .opacity(isHidden ? 0.001 : 1)
            .animation(nil, value: isHidden)
    }
}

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
    @State private var showingBatchDeleteAlert = false

    private struct MergeBooksAlertPayload: Identifiable {
        let id = UUID()
        let sourceBookId: UUID
        let targetBookId: UUID
    }

    @State private var showingImporter = false
    @State private var showingWiFiTransfer = false
    @State private var showingNewSeriesAlert = false
    @State private var newSeriesTitle = ""
    @State private var moveToSeriesPayload: MoveToSeriesPayload?

    @State private var hoveredSeriesDropId: UUID?
    @State private var hoveredBookDropId: UUID?
    @State private var pendingMergePayload: MergeBooksAlertPayload?
    @State private var mergeSeriesTitle = ""

    @State private var editingBook: BookItem?
    @State private var sharingBook: BookSharePayload?
    @State private var selectedSeries: BookSeries?
    @State private var presentedComicBook: BookItem?
    @State private var isImporting = false
    @State private var pendingDragBookID: UUID? = nil
    @State private var activeDraggingBookID: UUID? = nil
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

    var body: some View {
        NavigationStack {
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

                if isImporting {
                    ProgressView("正在导入并解析...")
                        .padding(20)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .background(
                BookshelfDragSessionObserver(
                    onDragActive: activatePendingDragIfNeeded,
                    onDragEnded: resetDragState
                )
            )
            .simultaneousGesture(
                TapGesture()
                    .onEnded {
                        if pendingDragBookID != nil || activeDraggingBookID != nil {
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
            .onChange(of: isSelecting) { _, _ in
                syncTabBarHidden()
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
                    contentTypes: [.item, .folder],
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
            .alert("合并为新分组", isPresented: Binding(
                get: { pendingMergePayload != nil },
                set: { if !$0 { pendingMergePayload = nil; mergeSeriesTitle = "" } }
            )) {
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
            .alert("删除书籍", isPresented: $showingBatchDeleteAlert) {
                Button("删除（\(selectedBookIds.count) 本）", role: .destructive) {
                    let targets = selectedBooks
                    store.deleteBooks(targets)
                    exitSelectionMode()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将从书架及本机存储中永久删除所选的 \(selectedBookIds.count) 本书籍，此操作不可恢复。")
            }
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
                selectedSeries = series
            } label: {
                SeriesFolderCoverView(
                    books: seriesBooks,
                    isDropTargeted: hoveredSeriesDropId == series.id
                ) { book in
                    store.coverImage(for: book.coverImageName)
                }
            }
            .buttonStyle(.plain)
            .scaleEffect(hoveredSeriesDropId == series.id ? 1.06 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.72), value: hoveredSeriesDropId == series.id)
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contextMenu {
                Button(role: .destructive) {
                    store.deleteSeries(series, deleteBooks: false)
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
                    selectedSeries = series
                }
        }
    }

    private var listBooksView: some View {
        LazyVStack(spacing: 10) {
            ForEach(visibleSeries) { series in
                let seriesBooks = booksInSeriesForCurrentCategory(series)
                Button {
                    selectedSeries = series
                } label: {
                    seriesListRow(series: series, books: seriesBooks)
                }
                .buttonStyle(.plain)
                .scaleEffect(hoveredSeriesDropId == series.id ? 1.03 : 1.0)
                .animation(.spring(response: 0.25, dampingFraction: 0.72), value: hoveredSeriesDropId == series.id)
                .dropDestination(for: String.self) { items, _ in
                    handleDropOnSeries(items: items, targetSeries: series)
                } isTargeted: { targeted in
                    updateSeriesDropTarget(seriesId: series.id, targeted: targeted)
                }
                .contextMenu {
                    Button(role: .destructive) {
                        store.deleteSeries(series, deleteBooks: false)
                    } label: {
                        Label("解散分组", systemImage: "folder.badge.minus")
                    }
                }
            }

            ForEach(standaloneBooks) { book in
                bookListRow(book: book)
            }
        }
        .padding(.horizontal, 16)
    }

    private func bookCardButton(_ book: BookItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let isUnread = book.progress <= 0.0001
        return VStack(alignment: .center, spacing: 6) {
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
            .contentShape(.dragPreview, shape)
            .onDrag {
                DispatchQueue.main.async {
                    pendingDragBookID = book.id
                }
                return NSItemProvider(object: book.id.uuidString as NSString)
            }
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
        .modifier(DragSourceHiddenModifier(isHidden: activeDraggingBookID == book.id))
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

    private func syncTabBarHidden() {
        isTabBarHidden = isSelecting || presentedComicBook != nil
    }

    // MARK: - Drag & Drop Handlers

    private func activatePendingDragIfNeeded() {
        if activeDraggingBookID == nil, let pending = pendingDragBookID {
            activeDraggingBookID = pending
        }
    }

    private func resetDragState() {
        pendingDragBookID = nil
        activeDraggingBookID = nil
        hoveredSeriesDropId = nil
        hoveredBookDropId = nil
    }

    private func updateSeriesDropTarget(seriesId: UUID, targeted: Bool) {
        if targeted {
            activatePendingDragIfNeeded()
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
        guard pendingDragBookID != bookId && activeDraggingBookID != bookId else {
            if hoveredBookDropId == bookId { hoveredBookDropId = nil }
            return
        }
        if targeted {
            activatePendingDragIfNeeded()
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

    // MARK: - List Rows, Batch Bar & Context Menu

    private func bookListRow(book: BookItem) -> some View {
        let coverShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 12) {
            BookCoverCardView(
                book: book,
                showProgress: false,
                showPlaceholderTitle: false,
                showFormatBadge: false,
                isSelectable: isSelecting,
                isSelected: selectedBookIds.contains(book.id),
                isDropTargeted: hoveredBookDropId == book.id
            )
            .frame(width: 50)
            .ifAvailableZoomSource(id: book.id, in: comicZoomNS)
            .contentShape(.contextMenuPreview, coverShape)
            .contentShape(.dragPreview, coverShape)
            .onDrag {
                DispatchQueue.main.async {
                    pendingDragBookID = book.id
                }
                return NSItemProvider(object: book.id.uuidString as NSString)
            }
            .contextMenu {
                bookContextMenu(book)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                HStack(spacing: 8) {
                    Text(book.formatDisplayBadge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.accentColor)

                    if book.progress <= 0.0001 {
                        Text("未读")
                            .font(.caption)
                            .foregroundStyle(BookCoverCardView.unreadAccentColor)
                    } else {
                        Text("已读 \(BookCoverCardView.formattedProgress(book.progress))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text(book.formattedFileSize)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: hoveredBookDropId == book.id ? 2 : 0)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            handleBookTap(book)
        }
        .dropDestination(for: String.self) { items, _ in
            handleDropOnBook(items: items, targetBook: book)
        } isTargeted: { targeted in
            updateBookDropTarget(bookId: book.id, targeted: targeted)
        }
        .modifier(DragSourceHiddenModifier(isHidden: activeDraggingBookID == book.id))
    }

    private func seriesListRow(series: BookSeries, books: [BookItem]) -> some View {
        HStack(spacing: 12) {
            SeriesCoverCardView(
                series: series,
                books: books,
                showCaption: false,
                isDropTargeted: hoveredSeriesDropId == series.id
            )
            .frame(width: 50)
            VStack(alignment: .leading, spacing: 4) {
                Text(series.title)
                    .font(.body.weight(.semibold))
                Text("分组 · \(books.count) 册")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var batchActionBar: some View {
        VStack {
            Spacer()
            HStack(spacing: 22) {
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

                if !selectedComicIds.isEmpty {
                    batchActionButton(
                        title: "压缩",
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        disabled: false
                    ) {
                        let ids = selectedComicIds
                        guard !ids.isEmpty else { return }
                        store.enqueueComicCompression(bookIDs: ids)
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
                    showingBatchDeleteAlert = true
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .liquidGlassCapsule(interactive: true)
            .padding(.horizontal, 16)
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
            .frame(minWidth: 54)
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
                store.deleteBook(book)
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
                    ForEach(["TXT", "EPUB", "CBZ", "ZIP", "PDF"], id: \.self) { fmt in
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

    private func importURLs(_ urls: [URL]) {
        isImporting = true
        Task {
            for url in urls {
                _ = await store.importURL(url)
            }
            isImporting = false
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
    var contentTypes: [UTType] = [.item, .folder]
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
