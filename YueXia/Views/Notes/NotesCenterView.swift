import SwiftUI
import UIKit

private enum NotesTab: String, CaseIterable, Identifiable {
    case excerpts
    case bookmarks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .excerpts: return "摘录"
        case .bookmarks: return "书签"
        }
    }
}

private struct BookNotesGroup: Identifiable {
    let bookId: UUID
    let book: BookItem?
    let items: [AnnotationItem]
    let latestUpdatedAt: Date

    var id: UUID { bookId }
}

private struct SharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct NotesCenterView: View {
    @Environment(LibraryStore.self) private var store
    let onJumpToTarget: (ReaderLaunchTarget) -> Void

    @State private var searchText = ""
    @State private var selectedTab: NotesTab = .excerpts
    @State private var editingAnnotation: AnnotationItem?
    @State private var lightboxClip: AnnotationItem?
    @State private var shareQuoteAnnotation: AnnotationItem?
    @State private var sharePayload: SharePayload?
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?

    private var bookLookup: [UUID: BookItem] {
        Dictionary(uniqueKeysWithValues: store.books.map { ($0.id, $0) })
    }

    private var filteredAnnotations: [AnnotationItem] {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.annotations.filter { item in
            switch selectedTab {
            case .excerpts:
                if !item.kind.isNovelExcerpt { return false }
            case .bookmarks:
                if !item.kind.isBookmarkCollection { return false }
            }

            if !trimmedQuery.isEmpty {
                let title = bookLookup[item.bookId]?.title.lowercased() ?? ""
                let chapter = (item.chapterTitle ?? "").lowercased()
                return item.quoteText.lowercased().contains(trimmedQuery)
                    || item.note.lowercased().contains(trimmedQuery)
                    || item.locationSummary.lowercased().contains(trimmedQuery)
                    || chapter.contains(trimmedQuery)
                    || title.contains(trimmedQuery)
            }
            return true
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var bookGroups: [BookNotesGroup] {
        let grouped = Dictionary(grouping: filteredAnnotations, by: { $0.bookId })
        return grouped.map { bookId, list in
            let sorted = list.sorted { $0.updatedAt > $1.updatedAt }
            return BookNotesGroup(
                bookId: bookId,
                book: bookLookup[bookId],
                items: sorted,
                latestUpdatedAt: sorted.first?.updatedAt ?? .distantPast
            )
        }
        .sorted { $0.latestUpdatedAt > $1.latestUpdatedAt }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                VStack(spacing: 0) {
                    Picker("笔记分类", selection: $selectedTab) {
                        ForEach(NotesTab.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)

                    Group {
                        if bookGroups.isEmpty {
                            emptyStateView
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 14) {
                                    ForEach(bookGroups) { group in
                                        bookGroupCard(group)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.top, 6)
                                .padding(.bottom, 28)
                            }
                        }
                    }
                }
                .background(Color(uiColor: .systemGroupedBackground))

                if let toastMessage {
                    VStack {
                        Text(toastMessage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Color.black.opacity(0.82), in: Capsule())
                            .padding(.top, 8)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .navigationTitle("笔记")
            .searchable(text: $searchText, prompt: "搜索摘录、笔记或书名")
            .toolbar {
                if !store.annotations.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                let source = filteredAnnotations.isEmpty ? store.annotations : filteredAnnotations
                                if let url = store.exportNotesMarkdown(filteredBy: source) {
                                    sharePayload = SharePayload(items: [url])
                                }
                            } label: {
                                Label("导出 Markdown", systemImage: "doc.richtext")
                            }

                            Button {
                                if let url = store.exportFullBackupJSON() {
                                    sharePayload = SharePayload(items: [url])
                                }
                            } label: {
                                Label("导出 JSON", systemImage: "curlybraces")
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
            .sheet(item: $editingAnnotation) { item in
                AnnotationEditorSheet(annotation: item)
            }
            .sheet(item: $shareQuoteAnnotation) { item in
                QuoteShareCardSheet(
                    annotation: item,
                    bookTitle: bookLookup[item.bookId]?.title ?? "未命名书籍",
                    onToast: { msg in showToast(msg) }
                )
            }
            .fullScreenCover(item: $lightboxClip) { item in
                ComicClipLightboxView(
                    annotation: item,
                    bookTitle: bookLookup[item.bookId]?.title ?? "漫画页",
                    image: store.clippedPanelImage(for: item.clippedImageName),
                    onJumpToPage: {
                        lightboxClip = nil
                        jumpToAnnotation(item)
                    },
                    onEditNote: {
                        lightboxClip = nil
                        editingAnnotation = item
                    },
                    onDelete: {
                        store.deleteAnnotation(item.id)
                        lightboxClip = nil
                    },
                    onToast: { msg in showToast(msg) },
                    onDismiss: { lightboxClip = nil }
                )
            }
            .sheet(item: $sharePayload) { payload in
                ShareSheet(items: payload.items)
            }
        }
    }

    // MARK: - Empty States

    @ViewBuilder
    private var emptyStateView: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else if selectedTab == .excerpts {
            ContentUnavailableView {
                Label("暂无摘录", systemImage: "highlighter")
            } description: {
                Text("阅读小说时选中文字即可高亮并添加笔记。")
            }
        } else {
            ContentUnavailableView {
                Label("暂无书签", systemImage: "bookmark")
            } description: {
                Text("阅读小说时可添加书签，看漫画时可收藏当前页。")
            }
        }
    }

    // MARK: - Book-Aggregated Group Card

    private func bookGroupCard(_ group: BookNotesGroup) -> some View {
        let previewLimit = 4
        let visibleItems = Array(group.items.prefix(previewLimit))

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                NavigationLink {
                    BookNotesDetailView(
                        bookId: group.bookId,
                        book: group.book,
                        onJumpToTarget: onJumpToTarget,
                        onToast: { msg in showToast(msg) }
                    )
                } label: {
                    HStack(spacing: 12) {
                        bookCoverThumbnail(book: group.book)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.book?.title ?? "未命名书籍")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Text(groupStatsSummary(for: group.items))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 4)

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Menu {
                    Button {
                        UIPasteboard.general.string = store.markdownForBook(group.bookId, items: group.items)
                        showToast("已复制 Markdown")
                    } label: {
                        Label("复制 Markdown", systemImage: "doc.on.doc")
                    }

                    Button {
                        if let url = store.exportBookMarkdownFile(group.bookId, items: group.items) {
                            sharePayload = SharePayload(items: [url])
                        }
                    } label: {
                        Label("导出 Markdown", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
            }

            switch selectedTab {
            case .excerpts:
                VStack(spacing: 10) {
                    ForEach(visibleItems) { item in
                        excerptRow(item)
                    }
                }
            case .bookmarks:
                let comicItems = visibleItems.filter { $0.kind.isComicClip }
                let novelBookmarks = visibleItems.filter { $0.kind == .bookmark }

                if !comicItems.isEmpty {
                    comicBookmarkGrid(items: comicItems)
                }

                if !novelBookmarks.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(novelBookmarks) { item in
                            novelBookmarkRow(item, book: group.book)
                        }
                    }
                }
            }

            if group.items.count > previewLimit {
                NavigationLink {
                    BookNotesDetailView(
                        bookId: group.bookId,
                        book: group.book,
                        onJumpToTarget: onJumpToTarget,
                        onToast: { msg in showToast(msg) }
                    )
                } label: {
                    HStack {
                        Text("查看全部 \(group.items.count) 条")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func bookCoverThumbnail(book: BookItem?) -> some View {
        Group {
            if let cover = store.coverImage(for: book?.coverImageName) {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.24), Color.accentColor.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: book?.isComicExperience == true ? "photo.stack" : "book.closed")
                        .font(.subheadline)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .frame(width: 38, height: 57)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    // MARK: - Excerpt Card (Left Color Bar + Quote + Note)

    private func excerptRow(_ item: AnnotationItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                jumpToAnnotation(item)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    if !item.quoteText.isEmpty {
                        Text(item.quoteText)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(item.color.swiftUIColor)
                                    .frame(width: 3)
                            }
                    }

                    if !item.note.isEmpty {
                        Text(item.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .padding(.leading, 10)
                    }

                    Text(item.locationSummary)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .padding(.leading, 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    jumpToAnnotation(item)
                } label: {
                    Label("直达原文", systemImage: "arrow.up.right.square")
                }

                if !item.quoteText.isEmpty {
                    Button {
                        shareQuoteAnnotation = item
                    } label: {
                        Label("生成分享图", systemImage: "photo")
                    }
                }

                Button {
                    editingAnnotation = item
                } label: {
                    Label("编辑笔记", systemImage: "pencil")
                }

                if !item.quoteText.isEmpty {
                    Button {
                        UIPasteboard.general.string = item.quoteText
                        showToast("已复制原文")
                    } label: {
                        Label("复制原文", systemImage: "doc.on.doc")
                    }
                }

                Divider()

                Button(role: .destructive) {
                    store.deleteAnnotation(item.id)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
        }
        .padding(12)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Novel Bookmark Card (Chapter + Progress + First Line Preview)

    private func novelBookmarkRow(_ item: AnnotationItem, book: BookItem?) -> some View {
        let chapterLabel = (item.chapterTitle?.isEmpty == false) ? item.chapterTitle! : item.locationSummary

        return HStack(alignment: .top, spacing: 10) {
            Button {
                jumpToAnnotation(item)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "bookmark.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)

                        Text(chapterLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 6)

                        if let progress = item.progressText(for: book) {
                            Text(progress)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !item.quoteText.isEmpty {
                        Text(item.quoteText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    if !item.note.isEmpty {
                        Text(item.note)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    jumpToAnnotation(item)
                } label: {
                    Label("直达原页", systemImage: "arrow.up.right.square")
                }

                Button {
                    editingAnnotation = item
                } label: {
                    Label("编辑备注", systemImage: "pencil")
                }

                Divider()

                Button(role: .destructive) {
                    store.deleteAnnotation(item.id)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
        }
        .padding(12)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Comic Bookmark Grid (Thumbnail + Page Number)

    private func comicBookmarkGrid(items: [AnnotationItem]) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]

        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(items) { item in
                comicBookmarkCard(item)
            }
        }
    }

    private func comicBookmarkCard(_ item: AnnotationItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                jumpToAnnotation(item)
            } label: {
                ZStack(alignment: .bottomLeading) {
                    if let img = store.clippedPanelImage(for: item.clippedImageName) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(minWidth: 0, maxWidth: .infinity)
                            .frame(height: 156)
                            .clipped()
                    } else {
                        Rectangle()
                            .fill(Color(uiColor: .tertiarySystemFill))
                            .frame(height: 156)
                            .overlay {
                                Image(systemName: "photo")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                            }
                    }

                    Text(item.locationSummary)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.65), in: Capsule())
                        .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .contextMenu {
                comicBookmarkMenuItems(item)
            }

            HStack(spacing: 6) {
                Text(item.note.isEmpty ? item.locationSummary : item.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                Menu {
                    comicBookmarkMenuItems(item)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(width: 24, height: 24)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    @ViewBuilder
    private func comicBookmarkMenuItems(_ item: AnnotationItem) -> some View {
        Button {
            jumpToAnnotation(item)
        } label: {
            Label("直达原页", systemImage: "arrow.up.right.square")
        }

        Button {
            lightboxClip = item
        } label: {
            Label("查看大图", systemImage: "arrow.up.left.and.arrow.down.right")
        }

        if let img = store.clippedPanelImage(for: item.clippedImageName) {
            Button {
                PhotoAlbumSaver.save(img) { ok in
                    showToast(ok ? "已保存到相册" : "保存失败，请检查相册权限")
                }
            } label: {
                Label("保存到相册", systemImage: "square.and.arrow.down")
            }
        }

        Button {
            editingAnnotation = item
        } label: {
            Label("编辑备注", systemImage: "pencil")
        }

        Divider()

        Button(role: .destructive) {
            store.deleteAnnotation(item.id)
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    private func groupStatsSummary(for items: [AnnotationItem]) -> String {
        switch selectedTab {
        case .excerpts:
            return "\(items.count) 条摘录"
        case .bookmarks:
            let comicCount = items.filter { $0.kind.isComicClip }.count
            let novelCount = items.count - comicCount
            if comicCount > 0 && novelCount == 0 {
                return "\(comicCount) 页收藏"
            }
            if novelCount > 0 && comicCount == 0 {
                return "\(novelCount) 个书签"
            }
            return "\(items.count) 项"
        }
    }

    private func jumpToAnnotation(_ item: AnnotationItem) {
        onJumpToTarget(
            ReaderLaunchTarget(
                bookId: item.bookId,
                chapterIndex: item.chapterIndex,
                pageIndex: item.pageIndex,
                charOffset: item.rangeLocation,
                highlightAnnotationId: item.id
            )
        )
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.0))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                toastMessage = nil
            }
        }
    }
}

// MARK: - Single Book Notes Detail View

private struct BookNotesDetailView: View {
    @Environment(LibraryStore.self) private var store
    let bookId: UUID
    let book: BookItem?
    let onJumpToTarget: (ReaderLaunchTarget) -> Void
    let onToast: (String) -> Void

    @State private var editingAnnotation: AnnotationItem?
    @State private var lightboxClip: AnnotationItem?
    @State private var shareQuoteAnnotation: AnnotationItem?
    @State private var sharePayload: SharePayload?

    private var bookItems: [AnnotationItem] {
        store.annotations(for: bookId).sorted { $0.updatedAt > $1.updatedAt }
    }

    private var comicItems: [AnnotationItem] {
        bookItems.filter { $0.kind.isComicClip }.sorted { ($0.pageIndex ?? 0) < ($1.pageIndex ?? 0) }
    }

    private var novelItems: [AnnotationItem] {
        bookItems.filter { !$0.kind.isComicClip }
    }

    private var chapterGroupedNovelItems: [(heading: String, items: [AnnotationItem])] {
        let grouped = Dictionary(grouping: novelItems, by: { $0.chapterIndex ?? Int.max })
        return grouped.keys.sorted().map { chapterIdx in
            let list = (grouped[chapterIdx] ?? []).sorted {
                let locA = $0.rangeLocation ?? $0.pageIndex ?? 0
                let locB = $1.rangeLocation ?? $1.pageIndex ?? 0
                if locA != locB { return locA < locB }
                return $0.createdAt < $1.createdAt
            }
            let heading = list.first(where: { !($0.chapterTitle ?? "").isEmpty })?.chapterTitle
                ?? (chapterIdx == Int.max ? "阅读位置" : "第 \(chapterIdx + 1) 章")
            return (heading, list)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                bookBanner

                if !comicItems.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("漫画收藏 (\(comicItems.count))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)

                        let columns = [
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)
                        ]
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(comicItems) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Button {
                                        jump(item)
                                    } label: {
                                        ZStack(alignment: .bottomLeading) {
                                            if let img = store.clippedPanelImage(for: item.clippedImageName) {
                                                Image(uiImage: img)
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(minWidth: 0, maxWidth: .infinity)
                                                    .frame(height: 168)
                                                    .clipped()
                                            } else {
                                                Rectangle()
                                                    .fill(Color(uiColor: .tertiarySystemFill))
                                                    .frame(height: 168)
                                            }

                                            Text(item.locationSummary)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(Color.black.opacity(0.65), in: Capsule())
                                                .padding(8)
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button {
                                            jump(item)
                                        } label: {
                                            Label("直达原页", systemImage: "arrow.up.right.square")
                                        }
                                        Button {
                                            lightboxClip = item
                                        } label: {
                                            Label("查看大图", systemImage: "arrow.up.left.and.arrow.down.right")
                                        }
                                        Button(role: .destructive) {
                                            store.deleteAnnotation(item.id)
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }

                                    Text(item.note.isEmpty ? item.locationSummary : item.note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }

                ForEach(chapterGroupedNovelItems, id: \.heading) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.heading)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ForEach(section.items) { item in
                            detailNovelCard(item)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(book?.title ?? "书籍笔记")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = store.markdownForBook(bookId)
                        onToast("已复制 Markdown")
                    } label: {
                        Label("复制 Markdown", systemImage: "doc.on.doc")
                    }

                    Button {
                        if let url = store.exportBookMarkdownFile(bookId) {
                            sharePayload = SharePayload(items: [url])
                        }
                    } label: {
                        Label("导出 Markdown", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .sheet(item: $editingAnnotation) { item in
            AnnotationEditorSheet(annotation: item)
        }
        .sheet(item: $shareQuoteAnnotation) { item in
            QuoteShareCardSheet(
                annotation: item,
                bookTitle: book?.title ?? "未命名书籍",
                onToast: onToast
            )
        }
        .fullScreenCover(item: $lightboxClip) { item in
            ComicClipLightboxView(
                annotation: item,
                bookTitle: book?.title ?? "漫画页",
                image: store.clippedPanelImage(for: item.clippedImageName),
                onJumpToPage: {
                    lightboxClip = nil
                    jump(item)
                },
                onEditNote: {
                    lightboxClip = nil
                    editingAnnotation = item
                },
                onDelete: {
                    store.deleteAnnotation(item.id)
                    lightboxClip = nil
                },
                onToast: onToast,
                onDismiss: { lightboxClip = nil }
            )
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(items: payload.items)
        }
    }

    private var bookBanner: some View {
        HStack(spacing: 14) {
            Group {
                if let cover = store.coverImage(for: book?.coverImageName) {
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color.accentColor.opacity(0.15)
                        Image(systemName: "book.closed")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .frame(width: 52, height: 78)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                Text(book?.title ?? "未命名书籍")
                    .font(.headline)
                if let author = book?.author, !author.isEmpty {
                    Text(author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("共 \(bookItems.count) 条记录")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            }
            Spacer()
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func detailNovelCard(_ item: AnnotationItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                jump(item)
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    if item.kind == .bookmark {
                        HStack(spacing: 6) {
                            Image(systemName: "bookmark.fill")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Text("书签")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            if let progress = item.progressText(for: book) {
                                Text(progress)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !item.quoteText.isEmpty {
                        Text(item.quoteText)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(item.kind == .bookmark ? Color.accentColor : item.color.swiftUIColor)
                                    .frame(width: 3)
                            }
                    }

                    if !item.note.isEmpty {
                        Text(item.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .padding(.leading, 10)
                    }

                    Text(item.updatedAt, style: .date)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button { jump(item) } label: {
                    Label("直达原文", systemImage: "arrow.up.right.square")
                }
                if !item.quoteText.isEmpty && item.kind != .bookmark {
                    Button { shareQuoteAnnotation = item } label: {
                        Label("生成分享图", systemImage: "photo")
                    }
                }
                Button { editingAnnotation = item } label: {
                    Label("编辑笔记", systemImage: "pencil")
                }
                Divider()
                Button(role: .destructive) { store.deleteAnnotation(item.id) } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func jump(_ item: AnnotationItem) {
        onJumpToTarget(
            ReaderLaunchTarget(
                bookId: item.bookId,
                chapterIndex: item.chapterIndex,
                pageIndex: item.pageIndex,
                charOffset: item.rangeLocation,
                highlightAnnotationId: item.id
            )
        )
    }
}

// MARK: - Comic Clip Fullscreen Lightbox

private struct ComicClipLightboxView: View {
    let annotation: AnnotationItem
    let bookTitle: String
    let image: UIImage?
    let onJumpToPage: () -> Void
    let onEditNote: () -> Void
    let onDelete: () -> Void
    let onToast: (String) -> Void
    let onDismiss: () -> Void

    @State private var sharePayload: SharePayload?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(12)
                } else {
                    ContentUnavailableView("图片无法加载", systemImage: "photo")
                }

                VStack {
                    Spacer()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("\(bookTitle) · \(annotation.locationSummary)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.9))
                            Spacer()
                        }

                        if !annotation.note.isEmpty {
                            Text(annotation.note)
                                .font(.subheadline)
                                .foregroundStyle(.white)
                        }

                        HStack(spacing: 10) {
                            Button(action: onJumpToPage) {
                                Label("直达原页", systemImage: "arrow.up.right.square")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            if let image {
                                Button {
                                    PhotoAlbumSaver.save(image) { ok in
                                        onToast(ok ? "已保存到相册" : "保存失败，请检查相册权限")
                                    }
                                } label: {
                                    Label("保存到相册", systemImage: "square.and.arrow.down")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(.white)

                                Button {
                                    sharePayload = SharePayload(items: [image])
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(.white)
                            }

                            Spacer()

                            Button(action: onEditNote) {
                                Image(systemName: "pencil")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(.white)
                        }
                    }
                    .padding(16)
                    .background(.ultraThinMaterial)
                }
            }
            .navigationTitle(annotation.locationSummary)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onDismiss)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                    }
                }
            }
            .preferredColorScheme(.dark)
            .sheet(item: $sharePayload) { payload in
                ShareSheet(items: payload.items)
            }
        }
    }
}

// MARK: - Single Quote Share Image Generator

private enum QuoteCardTheme: String, CaseIterable, Identifiable {
    case paper
    case warm
    case ink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paper: return "纸白"
        case .warm: return "暖笺"
        case .ink: return "墨夜"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .paper: return Color(red: 0.98, green: 0.98, blue: 0.97)
        case .warm: return Color(red: 0.97, green: 0.94, blue: 0.87)
        case .ink: return Color(red: 0.11, green: 0.12, blue: 0.15)
        }
    }

    var primaryText: Color {
        switch self {
        case .paper, .warm: return Color(red: 0.14, green: 0.14, blue: 0.16)
        case .ink: return Color(red: 0.93, green: 0.93, blue: 0.95)
        }
    }

    var secondaryText: Color {
        switch self {
        case .paper, .warm: return Color(red: 0.44, green: 0.44, blue: 0.48)
        case .ink: return Color(red: 0.62, green: 0.64, blue: 0.70)
        }
    }
}

private struct QuoteShareCardSheet: View {
    @Environment(\.dismiss) private var dismiss
    let annotation: AnnotationItem
    let bookTitle: String
    let onToast: (String) -> Void

    @State private var theme: QuoteCardTheme = .warm
    @State private var sharePayload: SharePayload?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    cardCanvas
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                    Picker("卡片风格", selection: $theme) {
                        ForEach(QuoteCardTheme.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 24)

                    HStack(spacing: 12) {
                        Button {
                            if let rendered = renderCardImage() {
                                PhotoAlbumSaver.save(rendered) { ok in
                                    onToast(ok ? "已保存到相册" : "保存失败，请检查相册权限")
                                    if ok { dismiss() }
                                }
                            }
                        } label: {
                            Label("保存到相册", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)

                        Button {
                            if let rendered = renderCardImage() {
                                sharePayload = SharePayload(items: [rendered])
                            }
                        } label: {
                            Label("分享图片", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 24)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("分享卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(item: $sharePayload) { payload in
                ShareSheet(items: payload.items)
            }
        }
    }

    private var cardCanvas: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                Circle()
                    .fill(annotation.color.swiftUIColor)
                    .frame(width: 9, height: 9)
                Spacer()
                Text("阅匣")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(theme.secondaryText.opacity(0.75))
            }

            Text(annotation.quoteText)
                .font(.system(size: 18, weight: .regular, design: .serif))
                .lineSpacing(7)
                .foregroundStyle(theme.primaryText)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(annotation.color.swiftUIColor)
                        .frame(width: 4)
                }

            if !annotation.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(annotation.note)
                    .font(.subheadline)
                    .lineSpacing(4)
                    .foregroundStyle(theme.secondaryText)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.primaryText.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Divider()
                .overlay(theme.primaryText.opacity(0.10))

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("《\(bookTitle)》")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                    Text(annotation.locationSummary)
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                }
                Spacer()
            }
        }
        .padding(24)
        .frame(width: 360, alignment: .leading)
        .background(theme.backgroundColor)
    }

    @MainActor
    private func renderCardImage() -> UIImage? {
        let renderer = ImageRenderer(content: cardCanvas)
        renderer.scale = 3.0
        return renderer.uiImage
    }
}

// MARK: - Photo Album Saver Helper

@MainActor
private final class PhotoAlbumSaver: NSObject {
    private static var activeSavers: [UUID: PhotoAlbumSaver] = [:]
    private let token = UUID()
    private let completion: (Bool) -> Void

    private init(completion: @escaping (Bool) -> Void) {
        self.completion = completion
    }

    static func save(_ image: UIImage, completion: @escaping (Bool) -> Void) {
        let saver = PhotoAlbumSaver(completion: completion)
        activeSavers[saver.token] = saver
        UIImageWriteToSavedPhotosAlbum(
            image,
            saver,
            #selector(PhotoAlbumSaver.image(_:didFinishSavingWithError:contextInfo:)),
            nil
        )
    }

    @objc private func image(_ image: UIImage, didFinishSavingWithError error: NSError?, contextInfo: UnsafeMutableRawPointer?) {
        let success = (error == nil)
        Task { @MainActor in
            self.completion(success)
            Self.activeSavers.removeValue(forKey: self.token)
        }
    }
}
