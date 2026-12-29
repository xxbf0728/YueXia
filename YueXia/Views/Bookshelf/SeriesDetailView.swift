import SwiftUI
import UIKit

struct SeriesDetailView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let series: BookSeries
    var filterCategory: BookshelfCategory = .all
    @Binding var isParentTabBarHidden: Bool
    let onOpenBook: (BookItem) -> Void

    @State private var searchText = ""
    @State private var isSelecting = false
    @State private var selectedBookIds: Set<UUID> = []
    @State private var pendingDeletion: [BookItem] = []
    @State private var showingDissolveAlert = false

    @State private var showingRenameAlert = false
    @State private var editedTitle = ""

    @State private var editingBook: BookItem?
    @State private var sharingBook: BookSharePayload?
    @State private var moveToSeriesPayload: MoveToSeriesPayload?
    @State private var presentedComicBook: BookItem?
    @State private var didHideParentTabBar = false
    @Namespace private var comicZoomNS

    private var liveSeries: BookSeries {
        store.series.first(where: { $0.id == series.id }) ?? series
    }

    private var activeViewMode: BookshelfViewMode {
        store.preferences.bookshelfViewMode
    }

    private var gridColumns: [GridItem] {
        if horizontalSizeClass == .regular {
            return [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 14, alignment: .top)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 4)
    }

    private var categoryBooks: [BookItem] {
        let all = store.booksInSeries(liveSeries)
        if filterCategory == .all {
            return all
        }
        return all.filter { filterCategory.matches($0) }
    }

    private var displayedBooks: [BookItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [BookItem]
        if q.isEmpty {
            filtered = categoryBooks
        } else {
            filtered = categoryBooks.filter { book in
                book.title.lowercased().contains(q)
                || book.author.lowercased().contains(q)
                || (book.originalTitle ?? "").lowercased().contains(q)
            }
        }
        return filtered.sorted { lhs, rhs in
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
    }

    private var allSelectableBooksSelected: Bool {
        !displayedBooks.isEmpty && displayedBooks.allSatisfy { selectedBookIds.contains($0.id) }
    }

    private var selectedBooks: [BookItem] {
        store.books.filter { selectedBookIds.contains($0.id) }
    }

    private var selectedComicIds: [UUID] {
        selectedBooks.filter { $0.format.isComic }.map(\.id)
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            if displayedBooks.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        switch activeViewMode {
                        case .grid:
                            LazyVGrid(columns: gridColumns, spacing: 20) {
                                ForEach(displayedBooks) { book in
                                    bookCardButton(book)
                                }
                            }
                            .padding(.horizontal, 16)
                        case .list:
                            listBooksView
                        }

                        Spacer(minLength: isSelecting ? 92 : 28)
                    }
                    .padding(.top, 8)
                }
            }

            if isSelecting {
                batchActionBar
            }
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
            if !isSelecting && presentedComicBook == nil && didHideParentTabBar {
                isParentTabBarHidden = false
                didHideParentTabBar = false
            }
        }
        .navigationTitle(isSelecting ? "已选 \(selectedBookIds.count) 本" : liveSeries.title)
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchText, prompt: "搜索书籍")
        .navigationBarBackButtonHidden(isSelecting)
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
                            selectedBookIds = Set(displayedBooks.map(\.id))
                        }
                    }
                    .disabled(displayedBooks.isEmpty)
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            editedTitle = liveSeries.title
                            showingRenameAlert = true
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }

                        Button {
                            isSelecting = true
                            selectedBookIds.removeAll()
                        } label: {
                            Label("选择", systemImage: "checkmark.circle")
                        }

                        Divider()

                        Button(role: .destructive) {
                            showingDissolveAlert = true
                        } label: {
                            Label("解散分组", systemImage: "folder.badge.minus")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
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
                        onOpenBook(nextBook)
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
        .alert("重命名分组", isPresented: $showingRenameAlert) {
            TextField("分组名称", text: $editedTitle)
            Button("保存") {
                let clean = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty, let idx = store.series.firstIndex(where: { $0.id == liveSeries.id }) {
                    store.series[idx].title = clean
                    store.series[idx].updatedAt = Date()
                    store.saveDatabase()
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("解散分组", isPresented: $showingDissolveAlert) {
            Button("解散分组", role: .destructive) {
                store.deleteSeries(liveSeries, deleteBooks: false)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("组内书籍将移回书架，不会删除书籍文件。")
        }
        .alert("删除书籍", isPresented: Binding(
            get: { !pendingDeletion.isEmpty },
            set: { if !$0 { pendingDeletion = [] } }
        ), presenting: pendingDeletion) { targets in
            Button("删除（\(targets.count) 本）", role: .destructive) {
                guard store.deleteBooks(targets) else { return }
                exitSelectionMode()
            }
            Button("取消", role: .cancel) {}
        } message: { targets in
            Text(BookDeletionSummary.message(for: targets))
        }
    }

    // MARK: - Grid Card & Interactions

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
                    isSelected: selectedBookIds.contains(book.id)
                )
                .ifAvailableZoomSource(id: book.id, in: comicZoomNS)
            }
            .buttonStyle(.plain)
            .contentShape(.contextMenuPreview, shape)
            .contextMenu {
                bookContextMenu(book)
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

    private var listBooksView: some View {
        let books = displayedBooks
        let lastBookId = books.last?.id
        return LazyVStack(spacing: 0) {
            ForEach(books) { book in
                bookListRow(book)
                if book.id != lastBookId {
                    Divider()
                        .padding(.leading, 72)
                        .padding(.trailing, 4)
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private func bookListRow(_ book: BookItem) -> some View {
        let rowShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            handleBookTap(book)
        } label: {
            BookListRowView(
                book: book,
                zoomNamespace: comicZoomNS,
                isSelectable: isSelecting,
                isSelected: selectedBookIds.contains(book.id)
            )
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .contentShape(.contextMenuPreview, rowShape)
        .contextMenu {
            bookContextMenu(book)
        }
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
            onOpenBook(book)
        }
    }

    private func exitSelectionMode() {
        isSelecting = false
        selectedBookIds.removeAll()
    }

    private func syncTabBarHidden() {
        let shouldHide = isSelecting || presentedComicBook != nil
        if shouldHide {
            isParentTabBarHidden = true
            didHideParentTabBar = true
        } else if didHideParentTabBar {
            isParentTabBarHidden = false
            didHideParentTabBar = false
        }
    }

    // MARK: - Context Menu & Batch Bar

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

    private var batchActionBar: some View {
        VStack {
            Spacer()
            HStack(spacing: 22) {
                batchActionButton(
                    title: "移出",
                    systemImage: "folder.badge.minus",
                    disabled: selectedBookIds.isEmpty
                ) {
                    let ids = Array(selectedBookIds)
                    guard !ids.isEmpty else { return }
                    store.assignBooks(ids, toSeries: nil)
                    if store.preferences.enableHapticFeedback {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                    exitSelectionMode()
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
                    pendingDeletion = selectedBooks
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

    private var emptyStateView: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 12) {
                Image(systemName: "folder")
                    .font(.system(size: 36))
                    .foregroundStyle(.tertiary)
                Text(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "分组内暂无书籍" : "未找到匹配书籍")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("可在书架中将书籍拖拽到分组封面移入")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
