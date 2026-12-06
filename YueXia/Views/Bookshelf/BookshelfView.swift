import SwiftUI
import UniformTypeIdentifiers

struct BookshelfView: View {
    @Environment(LibraryStore.self) private var store
    let onOpenTarget: (ReaderLaunchTarget) -> Void

    @State private var searchText = ""
    @State private var selectedCategory: BookCategory = .all
    @State private var selectedTags: Set<String> = []

    @State private var showingFileImporter = false
    @State private var showingFolderImporter = false
    @State private var showingWiFiTransfer = false
    @State private var showingNewSeriesAlert = false
    @State private var newSeriesTitle = ""

    @State private var editingBook: BookItem?
    @State private var selectedSeries: BookSeries?
    @State private var isImporting = false

    private var gridColumns: [GridItem] {
        let count = max(3, min(4, store.preferences.bookshelfColumns))
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    private var recentBooks: [BookItem] {
        store.books
            .filter { $0.lastOpenedAt != nil }
            .sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
            .prefix(8)
            .map { $0 }
    }

    private var standaloneBooks: [BookItem] {
        var list = store.books.filter { book in
            // When not searching or filtering by tags, group series books inside series folders
            if searchText.isEmpty && selectedTags.isEmpty && selectedCategory == .all && book.seriesId != nil {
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
        case .lastOpened:
            list.sort { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
        case .addedAt:
            list.sort { $0.addedAt > $1.addedAt }
        case .title:
            list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .progress:
            list.sort { $0.progress > $1.progress }
        }
        return list
    }

    private var visibleSeries: [BookSeries] {
        guard searchText.isEmpty && selectedTags.isEmpty && selectedCategory == .all else {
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
            .alert("新建系列合集", isPresented: $showingNewSeriesAlert) {
                TextField("输入系列名称（如：海贼王）", text: $newSeriesTitle)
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

    // MARK: - Top Floating Header

    private var topBar: some View {
        HStack {
            Menu {
                Picker("排序方式", selection: Binding(
                    get: { store.preferences.bookshelfSortOrder },
                    set: {
                        store.preferences.bookshelfSortOrder = $0
                        store.saveDatabase()
                    }
                )) {
                    ForEach(BookshelfSortOrder.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }

                Divider()

                Button {
                    store.preferences.bookshelfListView.toggle()
                    store.saveDatabase()
                } label: {
                    Label(
                        store.preferences.bookshelfListView ? "切换为网格视图" : "切换为列表视图",
                        systemImage: store.preferences.bookshelfListView ? "square.grid.3x3" : "list.bullet"
                    )
                }

                Menu("每行列数") {
                    Button {
                        store.preferences.bookshelfColumns = 4
                        store.preferences.bookshelfListView = false
                        store.saveDatabase()
                    } label: {
                        Label("4 列 (紧凑)", systemImage: store.preferences.bookshelfColumns == 4 ? "checkmark" : "square.grid.4x3.fill")
                    }
                    Button {
                        store.preferences.bookshelfColumns = 3
                        store.preferences.bookshelfListView = false
                        store.saveDatabase()
                    } label: {
                        Label("3 列 (大图)", systemImage: store.preferences.bookshelfColumns == 3 ? "checkmark" : "square.grid.3x2")
                    }
                }

                Button {
                    store.preferences.showRecentHeroCarousel.toggle()
                    store.saveDatabase()
                } label: {
                    Label(
                        store.preferences.showRecentHeroCarousel ? "隐藏「立即阅读」" : "显示「立即阅读」",
                        systemImage: "sparkles.rectangle.stack"
                    )
                }
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }

            Spacer()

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
                    Label("Wi-Fi 局域网传书", systemImage: "wifi")
                }
                Divider()
                Button {
                    showingNewSeriesAlert = true
                } label: {
                    Label("新建系列合集", systemImage: "square.stack.3d.up")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor, in: Circle())
                    .shadow(color: Color.accentColor.opacity(0.35), radius: 6, y: 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // MARK: - Main Content

    private var mainLibraryScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                topBar

                Text(selectedCategory.rawValue)
                    .font(.system(size: 32, weight: .bold))
                    .padding(.horizontal, 16)

                // Capsule Search Bar (Screenshot 1)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索书名、作者或标签", text: $searchText)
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
                .padding(.horizontal, 16)

                // Category + Tag Filter Bar
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(BookCategory.allCases) { cat in
                            Button {
                                selectedCategory = cat
                            } label: {
                                Text(cat.rawValue)
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(
                                        selectedCategory == cat ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(selectedCategory == cat ? .white : .primary)
                            }
                        }

                        if !store.tags.isEmpty {
                            Divider()
                                .frame(height: 18)
                                .padding(.horizontal, 4)

                            ForEach(store.tags, id: \.self) { tag in
                                let isSelected = selectedTags.contains(tag)
                                Button {
                                    if isSelected { selectedTags.remove(tag) }
                                    else { selectedTags.insert(tag) }
                                } label: {
                                    Text("#\(tag)")
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.2) : Color(uiColor: .secondarySystemBackground),
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule()
                                                .stroke(isSelected ? Color.accentColor : .clear, lineWidth: 1)
                                        )
                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                // Recent Hero Carousel ("立即阅读" matching Screenshot 5)
                if store.preferences.showRecentHeroCarousel && !recentBooks.isEmpty && searchText.isEmpty && selectedCategory == .all && selectedTags.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("立即阅读")
                            .font(.title3.weight(.bold))
                            .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(recentBooks) { book in
                                    Button {
                                        onOpenTarget(ReaderLaunchTarget(bookId: book.id))
                                    } label: {
                                        heroCard(for: book)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.top, 4)
                }

                // Bookshelf Grid or List
                if store.preferences.bookshelfListView {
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
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 16) {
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
                                    Label("解散系列（保留单册）", systemImage: "folder.badge.minus")
                                }
                            }
                        }

                        ForEach(standaloneBooks) { book in
                            Button {
                                onOpenTarget(ReaderLaunchTarget(bookId: book.id))
                            } label: {
                                BookCoverCardView(book: book)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                bookContextMenu(book)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                Spacer(minLength: 28)
            }
        }
    }

    // MARK: - Hero Card (Screenshot 5)

    private func heroCard(for book: BookItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let img = store.coverImage(for: book.coverImageName) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    LinearGradient(
                        colors: [Color(red: 0.18, green: 0.24, blue: 0.34), Color(red: 0.10, green: 0.14, blue: 0.20)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
            .frame(width: 245, height: 325)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.82)],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(book.formatDisplayBadge)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.22), in: Capsule())
                        .foregroundStyle(.white)
                    Spacer()
                    Text(book.formattedProgress)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }

                Text(book.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)

                ProgressView(value: max(0.01, book.progress))
                    .tint(.white)
            }
            .padding(14)
        }
        .frame(width: 245, height: 325)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
    }

    // MARK: - List Rows & Context Menu

    private func bookListRow(book: BookItem) -> some View {
        Button {
            onOpenTarget(ReaderLaunchTarget(bookId: book.id))
        } label: {
            HStack(spacing: 12) {
                BookCoverCardView(book: book, showProgress: false)
                    .frame(width: 52)

                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title)
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                        .foregroundStyle(.primary)

                    HStack(spacing: 8) {
                        Text(book.formatDisplayBadge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)

                        Text(book.formattedProgress)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        Text(book.formattedFileSize)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !book.tags.isEmpty {
                        Text(book.tags.map { "#\($0)" }.joined(separator: " "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
                .frame(width: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(series.title)
                    .font(.body.weight(.semibold))
                Text("共 \(books.count) 册")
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

        Button {
            var copy = book
            copy.isFavorite.toggle()
            store.updateBook(copy)
        } label: {
            Label(book.isFavorite ? "取消标星" : "设为标星", systemImage: book.isFavorite ? "star.slash" : "star")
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

    // MARK: - Empty State (Screenshot 3)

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
