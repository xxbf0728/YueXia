import SwiftUI
import UniformTypeIdentifiers

struct BookshelfView: View {
    @Environment(LibraryStore.self) private var store
    let onOpenTarget: (ReaderLaunchTarget) -> Void

    @State private var searchText = ""
    @State private var selectedCategory: BookCategory = .all
    @State private var selectedSeriesFilterId: UUID?
    @State private var selectedTags: Set<String> = []

    @State private var isSelecting = false
    @State private var selectedBookIds: Set<UUID> = []

    @State private var showingFileImporter = false
    @State private var showingFolderImporter = false
    @State private var showingWiFiTransfer = false
    @State private var showingNewSeriesAlert = false
    @State private var newSeriesTitle = ""
    @State private var showingFilterSheet = false
    @State private var showingBatchTagSheet = false

    @State private var editingBook: BookItem?
    @State private var selectedSeries: BookSeries?
    @State private var isImporting = false

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 14), count: 3)
    }

    private var activeViewMode: BookshelfViewMode {
        store.preferences.bookshelfViewMode
    }

    private var standaloneBooks: [BookItem] {
        var list = store.books.filter { book in
            if let filterSeries = selectedSeriesFilterId {
                if book.seriesId != filterSeries { return false }
            } else if searchText.isEmpty && selectedTags.isEmpty && selectedCategory == .all && book.seriesId != nil {
                return false
            }
            if selectedCategory != .all && book.effectiveCategory != selectedCategory {
                return false
            }
            if !selectedTags.isEmpty {
                let bookTags = Set(book.tags)
                if !selectedTags.isSubset(of: bookTags) {
                    return false
                }
            }
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let q = searchText.lowercased()
                let hitTitle = book.title.lowercased().contains(q)
                let hitAuthor = book.author.lowercased().contains(q)
                let hitTag = book.tags.contains { $0.lowercased().contains(q) }
                return hitTitle || hitAuthor || hitTag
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
            list.sort { $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        case .progress:
            list.sort { $0.progress > $1.progress }
        }
        return list
    }

    private var visibleSeries: [BookSeries] {
        guard selectedSeriesFilterId == nil && searchText.isEmpty && selectedTags.isEmpty && selectedCategory == .all else {
            return []
        }
        return store.series.filter { !store.booksInSeries($0).isEmpty }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: .systemBackground).ignoresSafeArea()

                if store.books.isEmpty {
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
            .navigationBarHidden(true)
            .navigationDestination(item: $selectedSeries) { series in
                SeriesDetailView(series: series, onOpenBook: { book in
                    onOpenTarget(ReaderLaunchTarget(bookId: book.id))
                })
            }
            .sheet(item: $editingBook) { book in
                BookMetadataEditorSheet(book: book)
            }
            .sheet(isPresented: $showingWiFiTransfer) {
                WiFiTransferView()
            }
            .sheet(isPresented: $showingFilterSheet) {
                filterSheet
            }
            .sheet(isPresented: $showingBatchTagSheet) {
                batchTagSheet
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [
                    .plainText,
                    .pdf,
                    .zip,
                    UTType(filenameExtension: "epub") ?? .data,
                    UTType(filenameExtension: "cbz") ?? .zip,
                    UTType(filenameExtension: "ttf") ?? .data,
                    UTType(filenameExtension: "otf") ?? .data
                ],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    importURLs(urls)
                }
            }
            .fileImporter(
                isPresented: $showingFolderImporter,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result {
                    importURLs(urls)
                }
            }
            .alert("新建分组", isPresented: $showingNewSeriesAlert) {
                TextField("输入分组名称（如：海贼王）", text: $newSeriesTitle)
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
        }
    }

    // MARK: - Top Unified Glass Pill (Image 2 & Image 3)

    private var topBar: some View {
        HStack {
            if isSelecting {
                Button {
                    isSelecting = false
                    selectedBookIds.removeAll()
                } label: {
                    Text("完成 (\(selectedBookIds.count))")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.accentColor.opacity(0.2), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
            }

            Spacer()

            HStack(spacing: 4) {
                Menu {
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("从「文件」导入书籍/漫画", systemImage: "doc.badge.plus")
                    }
                    Button {
                        showingFolderImporter = true
                    } label: {
                        Label("导入图片文件夹（作为漫画）", systemImage: "folder.badge.plus")
                    }
                    Button {
                        showingWiFiTransfer = true
                    } label: {
                        Label("局域网传书", systemImage: "wifi")
                    }
                    Divider()
                    Button {
                        showingNewSeriesAlert = true
                    } label: {
                        Label("新建分组", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 38, height: 32)
                }

                Menu {
                    Section {
                        Picker("排序方式", selection: Binding(
                            get: { store.preferences.bookshelfSortOrder },
                            set: {
                                store.preferences.bookshelfSortOrder = $0
                                store.saveDatabase()
                            }
                        )) {
                            ForEach([BookshelfSortOrder.addedAt, .lastOpened, .title, .author]) { order in
                                Text(order.title).tag(order)
                            }
                        }
                    }

                    Section {
                        Picker("书架视图", selection: Binding(
                            get: { store.preferences.bookshelfViewMode },
                            set: {
                                store.preferences.bookshelfViewMode = $0
                                store.preferences.bookshelfListView = ($0 == .list)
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
                            Label("选择", systemImage: "checkmark.circle")
                        }

                        Button {
                            showingNewSeriesAlert = true
                        } label: {
                            Label("新建分组", systemImage: "folder.badge.plus")
                        }

                        Button {
                            showingWiFiTransfer = true
                        } label: {
                            Label("局域网传书", systemImage: "wifi")
                        }

                        Button {
                            showingFilterSheet = true
                        } label: {
                            Label("标签与格式筛选", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 38, height: 32)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(
                        LinearGradient(
                            colors: [.white.opacity(0.24), .white.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
            )
            .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    // MARK: - Main Content

    private var mainLibraryScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                topBar

                // Full-width Rounded Search Bar (Image 2)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索书籍", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
                .padding(.horizontal, 16)

                // Title & Count (Image 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text("书架")
                        .font(.system(size: 28, weight: .bold))
                    Text("\(store.series.count) 个分组 · \(store.books.count) 本书")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)

                // Quiet Group & Active Filter Pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        quietPill("全部", isActive: selectedSeriesFilterId == nil && selectedCategory == .all && selectedTags.isEmpty) {
                            selectedSeriesFilterId = nil
                            selectedCategory = .all
                            selectedTags.removeAll()
                        }

                        ForEach(store.series) { item in
                            quietPill(item.title, isActive: selectedSeriesFilterId == item.id) {
                                selectedSeriesFilterId = (selectedSeriesFilterId == item.id) ? nil : item.id
                            }
                        }

                        if selectedCategory != .all {
                            quietPill("\(selectedCategory.rawValue) ×", isActive: true) {
                                selectedCategory = .all
                            }
                        }

                        ForEach(Array(selectedTags).sorted(), id: \.self) { tag in
                            quietPill("#\(tag) ×", isActive: true) {
                                selectedTags.remove(tag)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                // Bookshelf Views
                switch activeViewMode {
                case .grid:
                    gridBooksView
                case .list:
                    listBooksView
                case .coverFlow:
                    coverFlowBooksView
                case .woodenShelf:
                    woodenShelfBooksView
                }

                Spacer(minLength: isSelecting ? 84 : 28)
            }
        }
    }

    private func quietPill(_ title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    isActive ? Color.accentColor.opacity(0.20) : Color(uiColor: .secondarySystemBackground),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .stroke(isActive ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.06), lineWidth: 0.8)
                )
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4 View Modes

    private var gridBooksView: some View {
        LazyVGrid(columns: gridColumns, spacing: 18) {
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
                        Label("解散分组（保留单册）", systemImage: "folder.badge.minus")
                    }
                }
            }

            ForEach(standaloneBooks) { book in
                bookCardButton(book)
            }
        }
        .padding(.horizontal, 16)
    }

    private var woodenShelfBooksView: some View {
        let chunks = stride(from: 0, to: standaloneBooks.count, by: 3).map {
            Array(standaloneBooks[$0..<min($0 + 3, standaloneBooks.count)])
        }

        return LazyVStack(spacing: 14) {
            if !visibleSeries.isEmpty {
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(visibleSeries) { series in
                        Button {
                            selectedSeries = series
                        } label: {
                            SeriesCoverCardView(series: series, books: store.booksInSeries(series))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                shelfLedgeBar
            }

            ForEach(Array(chunks.enumerated()), id: \.offset) { _, rowBooks in
                VStack(spacing: 6) {
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(rowBooks) { book in
                            bookCardButton(book)
                        }
                    }
                    .padding(.horizontal, 16)
                    shelfLedgeBar
                }
            }
        }
    }

    private var shelfLedgeBar: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(red: 0.25, green: 0.20, blue: 0.16), Color(red: 0.12, green: 0.09, blue: 0.07)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(height: 12)
            .padding(.horizontal, 12)
            .shadow(color: .black.opacity(0.35), radius: 6, y: 5)
    }

    private var coverFlowBooksView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 18) {
                ForEach(standaloneBooks) { book in
                    Button {
                        handleBookTap(book)
                    } label: {
                        BookCoverCardView(
                            book: book,
                            showProgress: true,
                            isSelectable: isSelecting,
                            isSelected: selectedBookIds.contains(book.id)
                        )
                        .frame(width: 200)
                    }
                    .buttonStyle(.plain)
                    .scrollTransition { content, phase in
                        content
                            .scaleEffect(phase.isIdentity ? 1.0 : 0.88)
                            .opacity(phase.isIdentity ? 1.0 : 0.72)
                    }
                    .contextMenu {
                        bookContextMenu(book)
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 84)
            .padding(.vertical, 22)
        }
        .scrollTargetBehavior(.viewAligned)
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
                showFormatBadge: true,
                isSelectable: isSelecting,
                isSelected: selectedBookIds.contains(book.id)
            )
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
                Button("打标签") {
                    showingBatchTagSheet = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(selectedBookIds.isEmpty)

                Button("删除", role: .destructive) {
                    let targets = store.books.filter { selectedBookIds.contains($0.id) }
                    targets.forEach { store.deleteBook($0) }
                    selectedBookIds.removeAll()
                    isSelecting = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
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
            onOpenTarget(ReaderLaunchTarget(bookId: book.id))
        } label: {
            Label("打开阅读", systemImage: "book.open")
        }

        Button {
            editingBook = book
        } label: {
            Label("编辑详情 / 标签 / 封面", systemImage: "tag")
        }

        if book.format == .pdf {
            Button {
                var copy = book
                copy.pdfMode = (copy.pdfMode == .document) ? .comic : .document
                store.updateBook(copy)
            } label: {
                Label(
                    book.pdfMode == .document ? "切换为 PDF 漫画模式" : "切换为 PDF 文档模式",
                    systemImage: "arrow.triangle.2.circlepath"
                )
            }
        }

        Divider()

        Button(role: .destructive) {
            store.deleteBook(book)
        } label: {
            Label("从书架删除", systemImage: "trash")
        }
    }

    // MARK: - Filter & Batch Tag Sheets

    private var filterSheet: some View {
        NavigationStack {
            Form {
                Section("按格式筛选") {
                    Picker("格式分类", selection: $selectedCategory) {
                        ForEach(BookCategory.allCases) { cat in
                            Text(cat.rawValue).tag(cat)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("按标签筛选（可多选）") {
                    if store.tags.isEmpty {
                        Text("暂无标签").foregroundStyle(.secondary)
                    } else {
                        ForEach(store.tags, id: \.self) { tag in
                            let active = selectedTags.contains(tag)
                            Button {
                                if active { selectedTags.remove(tag) }
                                else { selectedTags.insert(tag) }
                            } label: {
                                HStack {
                                    Text("#\(tag)")
                                    Spacer()
                                    if active {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .navigationTitle("标签与格式筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("重置") {
                        selectedCategory = .all
                        selectedTags.removeAll()
                        selectedSeriesFilterId = nil
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingFilterSheet = false }
                }
            }
        }
    }

    private var batchTagSheet: some View {
        NavigationStack {
            List {
                ForEach(store.tags, id: \.self) { tag in
                    Button {
                        for id in selectedBookIds {
                            if var book = store.books.first(where: { $0.id == id }),
                               !book.tags.contains(tag) {
                                book.tags.append(tag)
                                store.updateBook(book)
                            }
                        }
                        showingBatchTagSheet = false
                        isSelecting = false
                        selectedBookIds.removeAll()
                    } label: {
                        Label("为已选书籍添加 #\(tag)", systemImage: "tag.fill")
                    }
                }
            }
            .navigationTitle("批量打标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showingBatchTagSheet = false }
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 0) {
            topBar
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
                        showingFileImporter = true
                    } label: {
                        Label("导入文件", systemImage: "plus")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                    }

                    HStack(spacing: 10) {
                        Button {
                            showingWiFiTransfer = true
                        } label: {
                            Label("Wi-Fi 传书", systemImage: "wifi")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Button {
                            showingFolderImporter = true
                        } label: {
                            Label("图片文件夹", systemImage: "folder")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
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
