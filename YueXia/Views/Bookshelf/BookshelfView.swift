import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct BookshelfView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding var selectedCategory: BookshelfCategory
    let onOpenTarget: (ReaderLaunchTarget) -> Void

    @State private var searchText = ""
    @State private var selectedSeriesFilterId: UUID?

    @State private var isSelecting = false
    @State private var selectedBookIds: Set<UUID> = []

    private enum ImportPickerMode {
        case files
        case folder

        var allowedContentTypes: [UTType] {
            switch self {
            case .files:
                return [.item, .folder]
            case .folder:
                return [.folder]
            }
        }

        var allowsMultipleSelection: Bool {
            switch self {
            case .files: return true
            case .folder: return false
            }
        }
    }

    private struct MoveToSeriesPayload: Identifiable {
        let id = UUID()
        let bookIds: [UUID]
        let clearSelectionOnComplete: Bool
    }

    @State private var showingImporter = false
    @State private var importPickerMode: ImportPickerMode = .files
    @State private var showingWiFiTransfer = false
    @State private var showingNewSeriesAlert = false
    @State private var newSeriesTitle = ""
    @State private var showingFilterSheet = false
    @State private var moveToSeriesPayload: MoveToSeriesPayload?
    @State private var newMoveSeriesTitle = ""

    @State private var editingBook: BookItem?
    @State private var sharingBook: BookSharePayload?
    @State private var selectedSeries: BookSeries?
    @State private var presentedComicBook: BookItem?
    @State private var isImporting = false
    @State private var compressingBookTitle: String?
    @State private var compressionProgressText = ""
    @State private var singleCompressionTask: Task<Void, Never>?
    @State private var compressionAlertTitle = ""
    @State private var compressionAlertMessage: String?
    @Namespace private var coverZoomNamespace

    private struct BookSharePayload: Identifiable {
        let id = UUID()
        let url: URL
    }

    private var gridColumns: [GridItem] {
        if horizontalSizeClass == .regular {
            return [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 14, alignment: .top)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 4)
    }

    private var activeViewMode: BookshelfViewMode {
        store.preferences.bookshelfViewMode
    }

    private var standaloneBooks: [BookItem] {
        var list = store.books.filter { book in
            if let filterSeries = selectedSeriesFilterId {
                if book.seriesId != filterSeries { return false }
            } else if searchText.isEmpty && selectedCategory == .all && book.seriesId != nil {
                return false
            }
            if selectedCategory != .all && !selectedCategory.matches(book) {
                return false
            }
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let q = searchText.lowercased()
                let hitTitle = book.title.lowercased().contains(q)
                let hitAuthor = book.author.lowercased().contains(q)
                let hitOriginalTitle = (book.originalTitle ?? "").lowercased().contains(q)
                return hitTitle || hitAuthor || hitOriginalTitle
            }
            return true
        }

        switch store.preferences.bookshelfSortOrder {
        case .addedAt:
            list.sort { $0.addedAt > $1.addedAt }
        case .lastOpened:
            list.sort { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
        case .title:
            list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author:
            list.sort { lhs, rhs in
                let leftAuthor = lhs.author.trimmingCharacters(in: .whitespacesAndNewlines)
                let rightAuthor = rhs.author.trimmingCharacters(in: .whitespacesAndNewlines)
                let leftHasAuthor = !leftAuthor.isEmpty
                let rightHasAuthor = !rightAuthor.isEmpty
                if leftHasAuthor != rightHasAuthor {
                    return leftHasAuthor
                }
                if leftHasAuthor {
                    let authorOrder = leftAuthor.localizedStandardCompare(rightAuthor)
                    if authorOrder != .orderedSame {
                        return authorOrder == .orderedAscending
                    }
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .progress:
            list.sort { $0.progress > $1.progress }
        }
        return list
    }

    private var visibleSeries: [BookSeries] {
        guard selectedSeriesFilterId == nil && searchText.isEmpty && selectedCategory == .all else {
            return []
        }
        return store.series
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

                if let title = compressingBookTitle {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在压缩瘦身")
                            .font(.headline)
                        Text(compressionProgressText.isEmpty ? title : "\(title)（\(compressionProgressText)）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                        Button("取消", role: .destructive) {
                            singleCompressionTask?.cancel()
                        }
                        .liquidGlassButton(prominent: false)
                        .controlSize(.small)
                    }
                    .padding(20)
                    .frame(maxWidth: 260)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            .navigationTitle(selectedCategory.navigationTitle)
            .searchable(text: $searchText, prompt: "搜索书籍")
            .toolbar {
                if isSelecting {
                    ToolbarItem(placement: .topBarLeading) {
                        GlassSaveButton(accessibilityLabel: "完成", inToolbar: true) {
                            isSelecting = false
                            selectedBookIds.removeAll()
                        }
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Section {
                            Picker("排序方式", selection: Binding(
                                get: { store.preferences.bookshelfSortOrder },
                                set: {
                                    store.preferences.bookshelfSortOrder = $0
                                    store.saveDatabase()
                                }
                            )) {
                                ForEach([BookshelfSortOrder.addedAt, .lastOpened, .title, .author, .progress]) { order in
                                    Text(order.title).tag(order)
                                }
                            }
                        }

                        Section {
                            Picker("书架视图", selection: Binding(
                                get: { store.preferences.bookshelfViewMode },
                                set: {
                                    store.preferences.bookshelfViewMode = $0
                                    store.saveDatabase()
                                }
                            )) {
                                ForEach(BookshelfViewMode.allCases) { mode in
                                    Label(mode.title, systemImage: mode.systemImage).tag(mode)
                                }
                            }
                        }

                        Section {
                            Button {
                                isSelecting = true
                                selectedBookIds.removeAll()
                            } label: {
                                Label("批量管理", systemImage: "checkmark.circle")
                            }

                            Button {
                                showingFilterSheet = true
                            } label: {
                                Label("筛选", systemImage: "line.3.horizontal.decrease.circle")
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                    }

                    Menu {
                        Button {
                            presentDocumentPicker(mode: .files, fromMenu: true)
                        } label: {
                            Label("从文件导入", systemImage: "doc.badge.plus")
                        }

                        Button {
                            presentDocumentPicker(mode: .folder, fromMenu: true)
                        } label: {
                            Label("导入文件夹", systemImage: "folder.badge.plus")
                        }

                        Button {
                            showingWiFiTransfer = true
                        } label: {
                            Label("Wi-Fi 传书", systemImage: "wifi")
                        }

                        Divider()

                        Button {
                            showingNewSeriesAlert = true
                        } label: {
                            Label("新建分组", systemImage: "rectangle.stack.badge.plus")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .navigationDestination(item: $selectedSeries) { series in
                SeriesDetailView(series: series, onOpenBook: { book in
                    onOpenTarget(ReaderLaunchTarget(bookId: book.id))
                })
            }
            .navigationDestination(item: $presentedComicBook) { comicBook in
                ComicReaderView(
                    book: comicBook,
                    initialPageIndex: nil,
                    focusAnnotationId: nil,
                    onSwitchToPDFDocument: comicBook.format == .pdf ? {
                        var updated = store.books.first(where: { $0.id == comicBook.id }) ?? comicBook
                        updated.pdfMode = .document
                        store.updateBook(updated)
                        presentedComicBook = nil
                        onOpenTarget(ReaderLaunchTarget(bookId: comicBook.id, pageIndex: updated.currentPageIndex))
                    } : nil,
                    onOpenNextVolume: { nextBook in
                        if nextBook.isComicExperience {
                            presentedComicBook = nextBook
                        } else {
                            presentedComicBook = nil
                            onOpenTarget(ReaderLaunchTarget(bookId: nextBook.id))
                        }
                    },
                    onClose: {
                        presentedComicBook = nil
                    }
                )
                .id(comicBook.id)
                .toolbar(.hidden, for: .navigationBar)
                .toolbar(.hidden, for: .tabBar)
                .navigationBarBackButtonHidden(true)
                .applyZoomNavigationTransition(sourceID: comicBook.id, in: coverZoomNamespace)
            }
            .sheet(item: $editingBook) { book in
                BookMetadataEditorSheet(book: book)
            }
            .sheet(item: $sharingBook) { payload in
                ShareSheet(items: [payload.url])
            }
            .sheet(isPresented: $showingWiFiTransfer) {
                WiFiTransferView()
            }
            .sheet(isPresented: $showingFilterSheet) {
                filterSheet
            }
            .sheet(item: $moveToSeriesPayload) { payload in
                moveToSeriesSheet(payload: payload)
            }
            .sheet(isPresented: $showingImporter) {
                NativeDocumentPicker(
                    contentTypes: importPickerMode.allowedContentTypes,
                    allowsMultipleSelection: importPickerMode.allowsMultipleSelection,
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
            .alert(compressionAlertTitle, isPresented: Binding(
                get: { compressionAlertMessage != nil },
                set: { if !$0 { compressionAlertMessage = nil } }
            )) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(compressionAlertMessage ?? "")
            }
        }
    }

    // MARK: - Main Content

    private var mainLibraryScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Bookshelf Views
                switch activeViewMode {
                case .grid:
                    gridBooksView
                case .list:
                    listBooksView
                }

                Spacer(minLength: isSelecting ? 84 : 28)
            }
            .padding(.top, 8)
        }
    }

    // MARK: - View Modes

    private var gridBooksView: some View {
        LazyVGrid(columns: gridColumns, spacing: 20) {
            ForEach(visibleSeries) { series in
                Button {
                    selectedSeries = series
                } label: {
                    SeriesCoverCardView(series: series, books: store.booksInSeries(series))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        store.deleteSeries(series, deleteBooks: false)
                    } label: {
                        Label("解散分组", systemImage: "folder.badge.minus")
                    }
                }
            }

            ForEach(standaloneBooks) { book in
                bookCardButton(book)
            }
        }
        .padding(.horizontal, 16)
    }

    private var listBooksView: some View {
        LazyVStack(spacing: 10) {
            ForEach(visibleSeries) { series in
                Button {
                    selectedSeries = series
                } label: {
                    seriesListRow(series: series, books: store.booksInSeries(series))
                }
                .buttonStyle(.plain)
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
        Button {
            handleBookTap(book)
        } label: {
            BookCoverCardView(
                book: book,
                showProgress: true,
                showFormatBadge: false,
                isSelectable: isSelecting,
                isSelected: selectedBookIds.contains(book.id)
            )
            .applyMatchedTransitionSource(id: book.id, in: coverZoomNamespace)
        }
        .buttonStyle(.plain)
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
            onOpenTarget(ReaderLaunchTarget(bookId: book.id))
        }
    }

    // MARK: - List Rows, Batch Bar & Context Menu

    private func bookListRow(book: BookItem) -> some View {
        Button {
            handleBookTap(book)
        } label: {
            HStack(spacing: 12) {
                BookCoverCardView(
                    book: book,
                    showProgress: false,
                    showFormatBadge: false,
                    isSelectable: isSelecting,
                    isSelected: selectedBookIds.contains(book.id)
                )
                .frame(width: 50)
                .applyMatchedTransitionSource(id: book.id, in: coverZoomNamespace)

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
                                .foregroundStyle(Color(red: 0.85, green: 0.58, blue: 0.23))
                        } else {
                            Text("已读 \(String(format: "%.1f%%", book.progress * 100))")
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
        }
        .buttonStyle(.plain)
        .contextMenu {
            bookContextMenu(book)
        }
    }

    private func seriesListRow(series: BookSeries, books: [BookItem]) -> some View {
        HStack(spacing: 12) {
            SeriesCoverCardView(series: series, books: books)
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
            HStack {
                Text("已选 \(selectedBookIds.count) 本")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    moveToSeriesPayload = MoveToSeriesPayload(
                        bookIds: Array(selectedBookIds),
                        clearSelectionOnComplete: true
                    )
                } label: {
                    Label("移动到分组", systemImage: "folder")
                }
                .liquidGlassButton(prominent: true)
                .controlSize(.small)
                .disabled(selectedBookIds.isEmpty)

                GlassDeleteButton {
                    let targets = store.books.filter { selectedBookIds.contains($0.id) }
                    targets.forEach { store.deleteBook($0) }
                    selectedBookIds.removeAll()
                    isSelecting = false
                }
                .disabled(selectedBookIds.isEmpty)
            }
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.14), lineWidth: 0.8))
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private func bookContextMenu(_ book: BookItem) -> some View {
        Button {
            editingBook = book
        } label: {
            Label("编辑信息", systemImage: "pencil")
        }

        Button {
            moveToSeriesPayload = MoveToSeriesPayload(
                bookIds: [book.id],
                clearSelectionOnComplete: false
            )
        } label: {
            Label("移动到分组", systemImage: "folder")
        }

        Button {
            let fileURL = store.fileURL(for: book)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                sharingBook = BookSharePayload(url: fileURL)
            }
        } label: {
            Label("分享书籍", systemImage: "square.and.arrow.up")
        }

        if book.format.isComicArchive {
            Button {
                startSingleComicCompression(book)
            } label: {
                Label("压缩瘦身", systemImage: "rectangle.compress.vertical")
            }
            .disabled(compressingBookTitle != nil)
        }

        if book.format == .pdf {
            Button {
                var copy = book
                copy.pdfMode = (copy.pdfMode == .document) ? .comic : .document
                store.updateBook(copy)
            } label: {
                Label(
                    book.pdfMode == .document ? "切换为漫画模式" : "切换为文档模式",
                    systemImage: "arrow.triangle.2.circlepath"
                )
            }
        }

        Divider()

        Button(role: .destructive) {
            store.deleteBook(book)
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    // MARK: - Filter & Move To Series Sheets

    private var filterSheet: some View {
        NavigationStack {
            Form {
                Section("按格式筛选") {
                    Picker("格式分类", selection: $selectedCategory) {
                        ForEach(BookshelfCategory.allCases) { cat in
                            Text(cat.menuTitle).tag(cat)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("重置") {
                        selectedCategory = .all
                        selectedSeriesFilterId = nil
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    GlassSaveButton(accessibilityLabel: "完成", inToolbar: true) { showingFilterSheet = false }
                }
            }
        }
    }

    private func moveToSeriesSheet(payload: MoveToSeriesPayload) -> some View {
        let targetBooks = store.books.filter { payload.bookIds.contains($0.id) }
        let hasGroupedTarget = targetBooks.contains { $0.seriesId != nil }
        let trimmedNewTitle = newMoveSeriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        return NavigationStack {
            Form {
                Section("新建分组并移入") {
                    TextField("输入新分组名称", text: $newMoveSeriesTitle)
                    Button {
                        guard !trimmedNewTitle.isEmpty else { return }
                        let created = store.createSeries(title: trimmedNewTitle)
                        for bookId in payload.bookIds {
                            store.assignBook(bookId, toSeries: created.id)
                        }
                        finishMoveToSeries(payload: payload)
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
                                for bookId in payload.bookIds {
                                    store.assignBook(bookId, toSeries: series.id)
                                }
                                finishMoveToSeries(payload: payload)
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

                Section {
                    Button(role: .destructive) {
                        for bookId in payload.bookIds {
                            store.assignBook(bookId, toSeries: nil)
                        }
                        finishMoveToSeries(payload: payload)
                    } label: {
                        Label("移出分组", systemImage: "folder.badge.minus")
                    }
                    .disabled(!hasGroupedTarget)
                }
            }
            .navigationTitle("移动到分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) {
                        newMoveSeriesTitle = ""
                        moveToSeriesPayload = nil
                    }
                }
            }
        }
    }

    private func finishMoveToSeries(payload: MoveToSeriesPayload) {
        newMoveSeriesTitle = ""
        moveToSeriesPayload = nil
        if payload.clearSelectionOnComplete {
            isSelecting = false
            selectedBookIds.removeAll()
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
                        presentDocumentPicker(mode: .files, fromMenu: false)
                    } label: {
                        Label("从文件导入", systemImage: "doc.badge.plus")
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

    private func presentDocumentPicker(mode: ImportPickerMode, fromMenu: Bool) {
        importPickerMode = mode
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

    private func startSingleComicCompression(_ book: BookItem) {
        guard compressingBookTitle == nil else { return }

        let targetMode: ComicCompressionMode = (store.preferences.comicCompressionMode == .off)
            ? .heic
            : store.preferences.comicCompressionMode

        compressingBookTitle = book.title
        compressionProgressText = ""

        singleCompressionTask = Task {
            do {
                let result = try await store.compressComicBook(book, mode: targetMode) { done, total in
                    Task { @MainActor in
                        compressionProgressText = "\(done) / \(total) 页"
                    }
                }
                compressingBookTitle = nil
                compressionProgressText = ""
                singleCompressionTask = nil

                if result.didModify && result.savedBytes > 0 {
                    compressionAlertTitle = "压缩瘦身完成"
                    compressionAlertMessage = "已释放 \(ComicCompressionService.formatMB(result.savedBytes))"
                } else {
                    compressionAlertTitle = "压缩瘦身"
                    compressionAlertMessage = "已是较优体积，无需压缩"
                }
            } catch is CancellationError {
                compressingBookTitle = nil
                compressionProgressText = ""
                singleCompressionTask = nil
            } catch {
                compressingBookTitle = nil
                compressionProgressText = ""
                singleCompressionTask = nil
                compressionAlertTitle = "压缩失败"
                compressionAlertMessage = error.localizedDescription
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

private extension View {
    @ViewBuilder
    func applyMatchedTransitionSource(id: UUID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func applyZoomNavigationTransition(sourceID: UUID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
    }
}
