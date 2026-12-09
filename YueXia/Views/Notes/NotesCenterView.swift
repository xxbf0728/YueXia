import SwiftUI
import UIKit

private enum NotesFilterScope: String, CaseIterable, Identifiable {
    case all
    case novelExcerpts
    case comicClips

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .novelExcerpts: return "小说摘录"
        case .comicClips: return "漫画截格"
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
    @State private var selectedScope: NotesFilterScope = .all
    @State private var selectedColor: HighlightColor?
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
            switch selectedScope {
            case .all:
                break
            case .novelExcerpts:
                if item.kind.isComicClip { return false }
            case .comicClips:
                if !item.kind.isComicClip { return false }
            }

            if selectedScope != .comicClips, let selectedColor {
                if !item.kind.isNovelExcerpt || item.color != selectedColor {
                    return false
                }
            }

            if !trimmedQuery.isEmpty {
                let title = bookLookup[item.bookId]?.title.lowercased() ?? ""
                return item.quoteText.lowercased().contains(trimmedQuery)
                    || item.note.lowercased().contains(trimmedQuery)
                    || item.locationSummary.lowercased().contains(trimmedQuery)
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
                Group {
                    if store.annotations.isEmpty {
                        ContentUnavailableView {
                            Label("还没有任何笔记", systemImage: "highlighter")
                        } description: {
                            Text("阅读小说时选中文字点颜色即可静默划线；看漫画时点右上角「...」可截取名场面或收藏整页。")
                        }
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 16) {
                                filterHeaderBar

                                if bookGroups.isEmpty {
                                    ContentUnavailableView.search(text: searchText)
                                        .padding(.top, 40)
                                } else {
                                    ForEach(bookGroups) { group in
                                        bookGroupCard(group)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 28)
                        }
                        .background(Color(uiColor: .systemGroupedBackground))
                    }
                }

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
            .searchable(text: $searchText, prompt: "搜索摘录、短评或书名")
            .toolbar {
                if !filteredAnnotations.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                if let url = store.exportNotesMarkdown(filteredBy: filteredAnnotations) {
                                    sharePayload = SharePayload(items: [url])
                                }
                            } label: {
                                Label("导出当前筛选为 Markdown", systemImage: "doc.richtext")
                            }
                            Button {
                                if let url = store.exportFullBackupJSON() {
                                    sharePayload = SharePayload(items: [url])
                                }
                            } label: {
                                Label("导出全部备份为 JSON", systemImage: "curlybraces")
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
                    bookTitle: bookLookup[item.bookId]?.title ?? "未命名书目",
                    onToast: { msg in showToast(msg) }
                )
            }
            .fullScreenCover(item: $lightboxClip) { item in
                ComicClipLightboxView(
                    annotation: item,
                    bookTitle: bookLookup[item.bookId]?.title ?? "漫画截格",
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

    // MARK: - Filter Bar

    private var filterHeaderBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(NotesFilterScope.allCases) { scope in
                        let isSelected = selectedScope == scope
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                selectedScope = scope
                                if scope == .comicClips {
                                    selectedColor = nil
                                }
                            }
                        } label: {
                            Text(scope.title)
                                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(
                                    isSelected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if selectedScope != .comicClips {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(HighlightColor.allCases) { color in
                            let active = selectedColor == color
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedColor = active ? nil : color
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(color.swiftUIColor)
                                        .frame(width: 9, height: 9)
                                    Text(color.title)
                                        .font(.caption.weight(.medium))
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    active ? color.swiftUIColor.opacity(0.22) : Color(uiColor: .secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(active ? color.swiftUIColor : .clear, lineWidth: 1.2)
                                )
                                .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Book-Aggregated Group Card

    private func bookGroupCard(_ group: BookNotesGroup) -> some View {
        let previewLimit = 4
        let visibleItems = Array(group.items.prefix(previewLimit))
        let comicItems = visibleItems.filter { $0.kind.isComicClip }
        let novelItems = visibleItems.filter { !$0.kind.isComicClip }

        return VStack(alignment: .leading, spacing: 14) {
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
                            Text(group.book?.title ?? "未命名书目")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Text(bookStatsSummary(for: group.items))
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
                        showToast("已复制本书 Markdown 笔记")
                    } label: {
                        Label("复制本书 Markdown", systemImage: "doc.on.doc")
                    }

                    Button {
                        if let url = store.exportBookMarkdownFile(group.bookId, items: group.items) {
                            sharePayload = SharePayload(items: [url])
                        }
                    } label: {
                        Label("导出 Markdown 文件", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
            }

            if !comicItems.isEmpty {
                comicPhotoWallGrid(items: comicItems)
            }

            if !novelItems.isEmpty {
                VStack(spacing: 10) {
                    ForEach(novelItems) { item in
                        novelNoteRow(item)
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
                        Text("查看本书全部 \(group.items.count) 条笔记")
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
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
                        colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: book?.isComicExperience == true ? "photo.stack" : "book.closed")
                        .font(.subheadline)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .frame(width: 42, height: 58)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private func comicPhotoWallGrid(items: [AnnotationItem]) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]

        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(items) { item in
                comicWallCard(item)
            }
        }
    }

    private func comicWallCard(_ item: AnnotationItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                lightboxClip = item
            } label: {
                ZStack(alignment: .bottomLeading) {
                    if let img = store.clippedPanelImage(for: item.clippedImageName) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(minWidth: 0, maxWidth: .infinity)
                            .frame(height: 150)
                            .clipped()
                    } else {
                        Rectangle()
                            .fill(Color(uiColor: .tertiarySystemFill))
                            .frame(height: 150)
                            .overlay {
                                Image(systemName: item.kind.systemImage)
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                            }
                    }

                    Text(item.locationSummary)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                Button {
                    jumpToAnnotation(item)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.square")
                        Text(item.note.isEmpty ? "直达原页" : item.note)
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Menu {
                    Button {
                        jumpToAnnotation(item)
                    } label: {
                        Label("直达原页", systemImage: "arrow.up.right.square")
                    }
                    if let img = store.clippedPanelImage(for: item.clippedImageName) {
                        Button {
                            PhotoAlbumSaver.save(img) { result in
                                showToast(result ? "已保存到系统相册" : "保存相册失败，请检查相册权限")
                            }
                        } label: {
                            Label("保存到相册", systemImage: "square.and.arrow.down")
                        }
                    }
                    Button {
                        editingAnnotation = item
                    } label: {
                        Label("编辑短评", systemImage: "pencil")
                    }
                    Divider()
                    Button(role: .destructive) {
                        store.deleteAnnotation(item.id)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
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

    private func novelNoteRow(_ item: AnnotationItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                jumpToAnnotation(item)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if item.kind == .bookmark {
                            Label("书签", systemImage: "bookmark.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.red)
                        } else {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(item.color.swiftUIColor)
                                    .frame(width: 7, height: 7)
                                Text(item.color.title)
                                    .font(.caption2.weight(.semibold))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(item.color.swiftUIColor.opacity(0.16), in: Capsule())
                            .foregroundStyle(.primary)
                        }

                        Text(item.locationSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 0)
                    }

                    if !item.quoteText.isEmpty {
                        Text(item.quoteText)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .padding(.leading, 9)
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(item.kind == .bookmark ? Color.red.opacity(0.75) : item.color.swiftUIColor)
                                    .frame(width: 3)
                            }
                    }

                    if !item.note.isEmpty {
                        Text(item.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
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
                    Label("直达原文", systemImage: "arrow.up.right.square")
                }

                if !item.quoteText.isEmpty && item.kind != .bookmark {
                    Button {
                        shareQuoteAnnotation = item
                    } label: {
                        Label("生成金句分享图", systemImage: "photo")
                    }
                }

                Button {
                    editingAnnotation = item
                } label: {
                    Label("补写短评 / 换色", systemImage: "pencil")
                }

                if !item.quoteText.isEmpty {
                    Button {
                        UIPasteboard.general.string = item.quoteText
                        showToast("已复制摘录")
                    } label: {
                        Label("复制摘录", systemImage: "doc.on.doc")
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
        .padding(11)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func bookStatsSummary(for items: [AnnotationItem]) -> String {
        let clipCount = items.filter { $0.kind.isComicClip }.count
        let bookmarkCount = items.filter { $0.kind == .bookmark }.count
        let excerptCount = items.count - clipCount - bookmarkCount
        var parts: [String] = []
        if excerptCount > 0 { parts.append("\(excerptCount) 划线") }
        if bookmarkCount > 0 { parts.append("\(bookmarkCount) 书签") }
        if clipCount > 0 { parts.append("\(clipCount) 截格") }
        return parts.joined(separator: " · ")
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

    private var comicClips: [AnnotationItem] {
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
                ?? (chapterIdx == Int.max ? "定位记录" : "第 \(chapterIdx + 1) 章")
            return (heading, list)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                bookBanner

                if !comicClips.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("名场面截格墙 (\(comicClips.count))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)

                        let columns = [
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)
                        ]
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(comicClips) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Button {
                                        lightboxClip = item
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

                                    Button {
                                        jump(item)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "arrow.up.right.square")
                                            Text(item.note.isEmpty ? "直达原页" : item.note)
                                                .lineLimit(1)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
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
                        onToast("已复制本书 Markdown 笔记")
                    } label: {
                        Label("复制本书 Markdown", systemImage: "doc.on.doc")
                    }

                    Button {
                        if let url = store.exportBookMarkdownFile(bookId) {
                            sharePayload = SharePayload(items: [url])
                        }
                    } label: {
                        Label("导出 Markdown 文件", systemImage: "square.and.arrow.up")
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
                bookTitle: book?.title ?? "未命名书目",
                onToast: onToast
            )
        }
        .fullScreenCover(item: $lightboxClip) { item in
            ComicClipLightboxView(
                annotation: item,
                bookTitle: book?.title ?? "漫画截格",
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
            .frame(width: 56, height: 78)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                Text(book?.title ?? "未命名书目")
                    .font(.headline)
                if let author = book?.author, !author.isEmpty {
                    Text(author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("共 \(bookItems.count) 条笔记")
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
                    HStack(spacing: 6) {
                        if item.kind == .bookmark {
                            Label("书签", systemImage: "bookmark.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.red)
                        } else {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(item.color.swiftUIColor)
                                    .frame(width: 7, height: 7)
                                Text(item.color.title)
                                    .font(.caption2.weight(.semibold))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(item.color.swiftUIColor.opacity(0.16), in: Capsule())
                        }
                        Spacer()
                        Text(item.updatedAt, style: .date)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    if !item.quoteText.isEmpty {
                        Text(item.quoteText)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .padding(.leading, 9)
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(item.kind == .bookmark ? Color.red.opacity(0.75) : item.color.swiftUIColor)
                                    .frame(width: 3)
                            }
                    }

                    if !item.note.isEmpty {
                        Text(item.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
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
                        Label("生成金句分享图", systemImage: "photo")
                    }
                }
                Button { editingAnnotation = item } label: {
                    Label("补写短评 / 换色", systemImage: "pencil")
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
                    ContentUnavailableView("图片文件已丢失", systemImage: "photo")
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
                                        onToast(ok ? "已保存到系统相册" : "保存相册失败，请检查相册权限")
                                    }
                                } label: {
                                    Label("存相册", systemImage: "square.and.arrow.down")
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
            .navigationTitle(annotation.kind.title)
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
                                    onToast(ok ? "金句分享图已保存到相册" : "保存相册失败，请检查相册权限")
                                    if ok { dismiss() }
                                }
                            }
                        } label: {
                            Label("存相册", systemImage: "square.and.arrow.down")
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
            .navigationTitle("金句分享图")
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
                Text(annotation.color.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.secondaryText)
                Spacer()
                Text("阅匣 · YueXia")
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
