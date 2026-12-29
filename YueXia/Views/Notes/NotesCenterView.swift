import SwiftUI
import UIKit

enum NotesTab: String, CaseIterable, Identifiable {
    case excerpts
    case bookmarks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .excerpts: return "摘录"
        case .bookmarks: return "书签"
        }
    }

    var systemImage: String {
        switch self {
        case .excerpts: return "highlighter"
        case .bookmarks: return "bookmark"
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

private struct NoteSharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

private func comicPageBadgeText(for item: AnnotationItem) -> String {
    if let pageIndex = item.pageIndex {
        return "P.\(pageIndex + 1)"
    }
    return item.locationSummary
}

struct NotesCenterView: View {
    @Environment(LibraryStore.self) private var store
    @Binding var selectedTab: NotesTab
    let onJumpToTarget: (ReaderLaunchTarget) -> Void

    @State private var searchText = ""
    @State private var editingAnnotation: AnnotationItem?
    @State private var pendingEditAnnotation: AnnotationItem?
    @State private var pendingJumpAnnotation: AnnotationItem?
    @State private var lightboxClip: AnnotationItem?
    @State private var sharePayload: NoteSharePayload?
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?

    private var bookLookup: [UUID: BookItem] {
        Dictionary(uniqueKeysWithValues: store.books.map { ($0.id, $0) })
    }

    private var filteredAnnotations: [AnnotationItem] {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lookup = bookLookup
        return store.annotations.filter { item in
            switch selectedTab {
            case .excerpts:
                if !item.kind.isNovelExcerpt { return false }
            case .bookmarks:
                if !item.kind.isBookmarkCollection { return false }
            }

            if !trimmedQuery.isEmpty {
                let title = lookup[item.bookId]?.title.lowercased() ?? ""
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
        let lookup = bookLookup
        return grouped.map { bookId, list in
            let sorted = list.sorted { $0.updatedAt > $1.updatedAt }
            return BookNotesGroup(
                bookId: bookId,
                book: lookup[bookId],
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
                    if bookGroups.isEmpty {
                        emptyStateView
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 24) {
                                ForEach(bookGroups) { group in
                                    bookGroupSection(group)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 28)
                        }
                    }
                }
                .background(Color(uiColor: .systemBackground).ignoresSafeArea())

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
            .navigationTitle(selectedTab.title)
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, prompt: "搜索摘录、笔记或书名")
            .sheet(item: $editingAnnotation) { item in
                AnnotationEditorSheet(annotation: item)
            }
            .sheet(item: $sharePayload) { payload in
                ShareSheet(items: payload.items)
            }
            .fullScreenCover(item: $lightboxClip, onDismiss: {
                if let pendingJump = pendingJumpAnnotation {
                    pendingJumpAnnotation = nil
                    jumpToAnnotation(pendingJump)
                } else if let pending = pendingEditAnnotation {
                    pendingEditAnnotation = nil
                    editingAnnotation = pending
                }
            }) { item in
                let currentBook = bookLookup[item.bookId]
                ComicClipLightboxView(
                    annotation: item,
                    book: currentBook,
                    bookTitle: currentBook?.title ?? "漫画页",
                    image: store.clippedPanelImage(for: item.clippedImageName),
                    onJumpToPage: {
                        pendingJumpAnnotation = item
                        lightboxClip = nil
                    },
                    onEditNote: {
                        pendingEditAnnotation = item
                        lightboxClip = nil
                    },
                    onDelete: {
                        store.deleteAnnotation(item.id)
                        lightboxClip = nil
                    },
                    onToast: { msg in showToast(msg) },
                    onDismiss: { lightboxClip = nil }
                )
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

    // MARK: - Lightweight Book Group

    private func bookGroupSection(_ group: BookNotesGroup) -> some View {
        let visibleItems = Array(group.items.prefix(4))

        return VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                BookNotesDetailView(
                    bookId: group.bookId,
                    book: group.book,
                    onJumpToTarget: onJumpToTarget,
                    onToast: { msg in showToast(msg) }
                )
            } label: {
                HStack(spacing: 8) {
                    Text(group.book?.title ?? "未命名书籍")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text("\(group.items.count)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            switch selectedTab {
            case .excerpts:
                VStack(spacing: 0) {
                    ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                        ExcerptRowView(
                            item: item,
                            onTap: { jumpToAnnotation(item) },
                            onEdit: { editingAnnotation = item },
                            onCopy: { text in
                                UIPasteboard.general.string = text
                                showToast("已复制")
                            },
                            onShare: { text in
                                sharePayload = NoteSharePayload(items: [text])
                            },
                            onDelete: { store.deleteAnnotation(item.id) }
                        )

                        if index < visibleItems.count - 1 {
                            Divider()
                        }
                    }
                }
            case .bookmarks:
                let isComicBook = group.book?.isComicExperience == true
                let comicItems = visibleItems.filter { isComicBook || $0.kind.isComicClip }
                let novelBookmarks = visibleItems.filter { !isComicBook && $0.kind == .bookmark }

                if !comicItems.isEmpty {
                    ComicBookmarkGridView(
                        items: comicItems,
                        book: group.book,
                        onPreview: { lightboxClip = $0 },
                        onJump: { jumpToAnnotation($0) },
                        onCopy: { image in
                            UIPasteboard.general.image = image
                            showToast("已复制")
                        },
                        onShare: { image in
                            sharePayload = NoteSharePayload(items: [image])
                        },
                        onEdit: { editingAnnotation = $0 },
                        onDelete: { store.deleteAnnotation($0.id) }
                    )
                }

                if !novelBookmarks.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(novelBookmarks.enumerated()), id: \.element.id) { index, item in
                            NovelBookmarkRowView(
                                item: item,
                                book: group.book,
                                onTap: { jumpToAnnotation(item) },
                                onEdit: { editingAnnotation = item },
                                onCopy: { text in
                                    UIPasteboard.general.string = text
                                    showToast("已复制")
                                },
                                onShare: { text in
                                    sharePayload = NoteSharePayload(items: [text])
                                },
                                onDelete: { store.deleteAnnotation(item.id) }
                            )

                            if index < novelBookmarks.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func jumpToAnnotation(_ item: AnnotationItem) {
        guard item.needsRelocation != true else { showToast("原文已变化，这条摘录待定位"); return }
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

// MARK: - Shared Minimalist Row & Grid Components

private struct ExcerptRowView: View {
    let item: AnnotationItem
    let onTap: () -> Void
    let onEdit: () -> Void
    let onCopy: (String) -> Void
    let onShare: (String) -> Void
    let onDelete: () -> Void

    private var trimmedNote: String {
        item.note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var copyableText: String {
        let quote = item.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        return quote.isEmpty ? trimmedNote : quote
    }

    private var shareableText: String {
        let quote = item.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        return [quote, trimmedNote].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                if !item.quoteText.isEmpty {
                    Text(item.quoteText)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(item.color.swiftUIColor)
                                .frame(width: 3)
                        }
                }

                if !trimmedNote.isEmpty {
                    Text(trimmedNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(.leading, 10)
                }

                Text(item.locationSummary)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .padding(.leading, 10)
            }
            .overlay(alignment: .leading) {
                if item.quoteText.isEmpty {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(item.color.swiftUIColor)
                        .frame(width: 3)
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onEdit) {
                Label("编辑", systemImage: "pencil")
            }

            Button(action: onTap) {
                Label("跳转", systemImage: "arrow.up.right.square")
            }

            if !copyableText.isEmpty {
                Button {
                    onCopy(copyableText)
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }
            }

            if !shareableText.isEmpty {
                Button {
                    onShare(shareableText)
                } label: {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            }

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("删除", systemImage: "trash")
            }
        }
    }
}

private struct NovelBookmarkRowView: View {
    let item: AnnotationItem
    let book: BookItem?
    let onTap: () -> Void
    let onEdit: () -> Void
    let onCopy: (String) -> Void
    let onShare: (String) -> Void
    let onDelete: () -> Void

    private let bookmarkRed = Color(red: 0.85, green: 0.34, blue: 0.30)

    private var chapterLabel: String {
        if item.needsRelocation == true { return item.locationSummary }
        if let chapterTitle = item.chapterTitle, !chapterTitle.isEmpty {
            return chapterTitle
        }
        return item.locationSummary
    }

    private var snippetText: String {
        item.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var shareableText: String {
        let parts = [item.trimmedNote, snippetText.isEmpty ? nil : snippetText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        if !parts.isEmpty {
            return parts.joined(separator: "\n")
        }
        return chapterLabel
    }

    private var progressLabel: String? {
        guard item.needsRelocation != true else { return nil }
        if let raw = item.progressText(for: book), !raw.isEmpty, raw != chapterLabel {
            return raw
        }
        if let total = book?.totalUnits, total > 0 {
            if let chapterIndex = item.chapterIndex {
                let pct = Int(round(min(1.0, max(0.0, Double(chapterIndex + 1) / Double(total))) * 100.0))
                return "\(pct)%"
            }
            if let pageIndex = item.pageIndex {
                let pct = Int(round(min(1.0, max(0.0, Double(pageIndex + 1) / Double(total))) * 100.0))
                return "\(pct)%"
            }
        }
        return nil
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    if let note = item.trimmedNote {
                        Text(note)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if !snippetText.isEmpty {
                            Text(snippetText)
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    } else {
                        Text(snippetText.isEmpty ? chapterLabel : snippetText)
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(bookmarkRed)
                        .frame(width: 3)
                }

                HStack(spacing: 4) {
                    Text(chapterLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let progress = progressLabel {
                        Text("· \(progress)")
                            .monospacedDigit()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onEdit) {
                Label("编辑", systemImage: "pencil")
            }

            Button(action: onTap) {
                Label("跳转", systemImage: "arrow.up.right.square")
            }

            if !shareableText.isEmpty {
                Button {
                    onCopy(shareableText)
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }

                Button {
                    onShare(shareableText)
                } label: {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            }

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("删除", systemImage: "trash")
            }
        }
    }
}

private struct ComicBookmarkGridView: View {
    let items: [AnnotationItem]
    let book: BookItem?
    let onPreview: (AnnotationItem) -> Void
    let onJump: (AnnotationItem) -> Void
    let onCopy: (UIImage) -> Void
    let onShare: (UIImage) -> Void
    let onEdit: (AnnotationItem) -> Void
    let onDelete: (AnnotationItem) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(items) { item in
                ComicBookmarkGridCard(
                    item: item,
                    book: book,
                    onPreview: { onPreview(item) },
                    onJump: { onJump(item) },
                    onCopy: onCopy,
                    onShare: onShare,
                    onEdit: { onEdit(item) },
                    onDelete: { onDelete(item) }
                )
            }
        }
    }
}

private struct ComicBookmarkGridCard: View {
    @Environment(LibraryStore.self) private var store
    let item: AnnotationItem
    let book: BookItem?
    let onPreview: () -> Void
    let onJump: () -> Void
    let onCopy: (UIImage) -> Void
    let onShare: (UIImage) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private let thumbnailMaxDimension: CGFloat = 480
    @State private var loadedImage: UIImage?
    @State private var loadedImageName: String?

    private var displayedImage: UIImage? {
        if let name = item.clippedImageName, !name.isEmpty {
            if let cached = store.cachedClippedPanelImage(for: name, maxDimension: thumbnailMaxDimension) {
                return cached
            }
            if loadedImageName == name {
                return loadedImage
            }
            return nil
        }
        return loadedImage
    }

    var body: some View {
        Button(action: onPreview) {
            Color.clear
                .aspectRatio(0.72, contentMode: .fit)
                .overlay {
                    if let image = displayedImage {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
                            .fill(Color(uiColor: .tertiarySystemFill))
                            .overlay {
                                Image(systemName: "photo")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    Text(comicPageBadgeText(for: item))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .padding(6)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onEdit) {
                Label("编辑", systemImage: "pencil")
            }

            Button(action: onJump) {
                Label("跳转", systemImage: "arrow.up.right.square")
            }

            if let image = displayedImage {
                Button {
                    onCopy(store.clippedPanelImage(for: item.clippedImageName) ?? image)
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }

                Button {
                    onShare(store.clippedPanelImage(for: item.clippedImageName) ?? image)
                } label: {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            }

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("删除", systemImage: "trash")
            }
        }
        .task(id: item.clippedImageName) {
            if let clipName = item.clippedImageName, !clipName.isEmpty {
                if let cached = store.cachedClippedPanelImage(for: clipName, maxDimension: thumbnailMaxDimension) {
                    loadedImageName = clipName
                    loadedImage = cached
                    return
                }
                if let img = await store.loadClippedPanelImage(for: clipName, maxDimension: thumbnailMaxDimension) {
                    guard !Task.isCancelled else { return }
                    loadedImageName = clipName
                    loadedImage = img
                    return
                }
            }

            guard !Task.isCancelled,
                  let book,
                  let pageIndex = item.pageIndex else {
                return
            }
            let fileURL = store.fileURL(for: book)
            let loaded: UIImage? = await Task.detached(priority: .utility) {
                guard !Task.isCancelled,
                      let engine = try? ComicImageEngine(book: book, fileURL: fileURL) else {
                    return nil
                }
                let vPage = VirtualComicPage(index: pageIndex, physicalPageIndex: pageIndex, half: .full)
                return await engine.loadImage(for: vPage, autoCrop: false)
            }.value
            guard !Task.isCancelled, let loaded else { return }
            loadedImage = loaded
            loadedImageName = item.clippedImageName
            guard store.annotations.contains(where: { $0.id == item.id }) else { return }
            if let fileName = await store.saveClippedPanelImageAsync(
                loaded,
                annotationId: item.id,
                bookTitle: book.title,
                pageIndex: item.pageIndex
            ) {
                guard !Task.isCancelled else { return }
                if store.attachClippedImageIfStillExists(annotationId: item.id, fileName: fileName) {
                    loadedImageName = fileName
                }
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
    @State private var pendingEditAnnotation: AnnotationItem?
    @State private var pendingJumpAnnotation: AnnotationItem?
    @State private var lightboxClip: AnnotationItem?
    @State private var sharePayload: NoteSharePayload?

    private var bookItems: [AnnotationItem] {
        store.annotations(for: bookId).sorted { $0.updatedAt > $1.updatedAt }
    }

    private var isComicBook: Bool {
        book?.isComicExperience == true
    }

    private var comicItems: [AnnotationItem] {
        bookItems.filter { isComicBook || $0.kind.isComicClip }.sorted { ($0.pageIndex ?? 0) < ($1.pageIndex ?? 0) }
    }

    private var novelItems: [AnnotationItem] {
        bookItems.filter { !isComicBook && !$0.kind.isComicClip }
    }

    private var chapterGroupedNovelItems: [(chapterIdx: Int, heading: String, items: [AnnotationItem])] {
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
            return (chapterIdx, heading, list)
        }
    }

    var body: some View {
        Group {
            if bookItems.isEmpty {
                ContentUnavailableView("暂无笔记", systemImage: "note.text")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if !comicItems.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("漫画收藏 · \(comicItems.count)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                ComicBookmarkGridView(
                                    items: comicItems,
                                    book: book,
                                    onPreview: { lightboxClip = $0 },
                                    onJump: { jump($0) },
                                    onCopy: { image in
                                        UIPasteboard.general.image = image
                                        onToast("已复制")
                                    },
                                    onShare: { image in
                                        sharePayload = NoteSharePayload(items: [image])
                                    },
                                    onEdit: { editingAnnotation = $0 },
                                    onDelete: { store.deleteAnnotation($0.id) }
                                )
                            }
                        }

                        ForEach(chapterGroupedNovelItems, id: \.chapterIdx) { section in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(section.heading)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                VStack(spacing: 0) {
                                    ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                                        if item.kind == .bookmark {
                                            NovelBookmarkRowView(
                                                item: item,
                                                book: book,
                                                onTap: { jump(item) },
                                                onEdit: { editingAnnotation = item },
                                                onCopy: { text in
                                                    UIPasteboard.general.string = text
                                                    onToast("已复制")
                                                },
                                                onShare: { text in
                                                    sharePayload = NoteSharePayload(items: [text])
                                                },
                                                onDelete: { store.deleteAnnotation(item.id) }
                                            )
                                        } else {
                                            ExcerptRowView(
                                                item: item,
                                                onTap: { jump(item) },
                                                onEdit: { editingAnnotation = item },
                                                onCopy: { text in
                                                    UIPasteboard.general.string = text
                                                    onToast("已复制")
                                                },
                                                onShare: { text in
                                                    sharePayload = NoteSharePayload(items: [text])
                                                },
                                                onDelete: { store.deleteAnnotation(item.id) }
                                            )
                                        }

                                        if index < section.items.count - 1 {
                                            Divider()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(book?.title ?? "书籍笔记")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingAnnotation) { item in
            AnnotationEditorSheet(annotation: item)
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(items: payload.items)
        }
        .fullScreenCover(item: $lightboxClip, onDismiss: {
            if let pendingJump = pendingJumpAnnotation {
                pendingJumpAnnotation = nil
                jump(pendingJump)
            } else if let pending = pendingEditAnnotation {
                pendingEditAnnotation = nil
                editingAnnotation = pending
            }
        }) { item in
            ComicClipLightboxView(
                annotation: item,
                book: book,
                bookTitle: book?.title ?? "漫画页",
                image: store.clippedPanelImage(for: item.clippedImageName),
                onJumpToPage: {
                    pendingJumpAnnotation = item
                    lightboxClip = nil
                },
                onEditNote: {
                    pendingEditAnnotation = item
                    lightboxClip = nil
                },
                onDelete: {
                    store.deleteAnnotation(item.id)
                    lightboxClip = nil
                },
                onToast: onToast,
                onDismiss: { lightboxClip = nil }
            )
        }
    }

    private func jump(_ item: AnnotationItem) {
        guard item.needsRelocation != true else { onToast("原文已变化，这条摘录待定位"); return }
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
    @Environment(LibraryStore.self) private var store
    let annotation: AnnotationItem
    let book: BookItem?
    let bookTitle: String
    let image: UIImage?
    let onJumpToPage: () -> Void
    let onEditNote: () -> Void
    let onDelete: () -> Void
    let onToast: (String) -> Void
    let onDismiss: () -> Void

    @State private var fallbackImage: UIImage?
    @State private var showChrome = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var dismissDragOffset: CGSize = .zero
    @State private var isDismissDragging = false
    @State private var isDismissing = false
    @State private var isPinching = false
    @State private var localToast: String?
    @State private var localToastTask: Task<Void, Never>?

    private var activeImage: UIImage? {
        image ?? fallbackImage
    }

    private var trimmedNote: String {
        annotation.note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var dragProgress: CGFloat {
        min(1.0, max(0.0, dismissDragOffset.height / 260.0))
    }

    private var dragScale: CGFloat {
        max(0.86, 1.0 - dragProgress * 0.14)
    }

    private var backgroundOpacity: Double {
        isDismissing ? 0.0 : max(0.0, 1.0 - Double(dragProgress) * 0.85)
    }

    private var chromeVisible: Bool {
        showChrome && !isDismissDragging && !isDismissing
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(backgroundOpacity)
                .ignoresSafeArea()

            GeometryReader { proxy in
                Group {
                    if let activeImage {
                        Image(uiImage: activeImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: proxy.size.width, maxHeight: proxy.size.height)
                    } else {
                        ContentUnavailableView("图片无法加载", systemImage: "photo")
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                .scaleEffect(zoomScale * dragScale)
                .offset(
                    x: zoomScale > 1.01 ? panOffset.width : dismissDragOffset.width,
                    y: zoomScale > 1.01 ? panOffset.height : dismissDragOffset.height
                )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                        if zoomScale > 1.01 {
                            zoomScale = 1.0
                            lastZoomScale = 1.0
                            panOffset = .zero
                            lastPanOffset = .zero
                        } else {
                            zoomScale = 2.2
                            lastZoomScale = 2.2
                        }
                    }
                }
                .onTapGesture(count: 1) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showChrome.toggle()
                    }
                }
                .gesture(dragGesture(in: proxy.size))
                .simultaneousGesture(magnifyGesture)
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            VStack(spacing: 10) {
                LiquidGlassGroup {
                    HStack {
                        GlassCloseButton(foregroundColor: .white, action: onDismiss)
                        Spacer()
                        GlassDeleteButton(action: onDelete)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if let localToast {
                    Text(localToast)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.75), in: Capsule())
                        .transition(.opacity)
                }
            }
            .opacity(chromeVisible ? 1 : 0)
            .allowsHitTesting(chromeVisible)
            .animation(.easeInOut(duration: 0.2), value: chromeVisible)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    Text("\(bookTitle) · \(comicPageBadgeText(for: annotation))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)

                    if !trimmedNote.isEmpty {
                        Text(trimmedNote)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                }

                LiquidGlassGroup {
                    HStack(spacing: 28) {
                        lightboxCircleButton(systemImage: "book.pages", label: "直达原页") {
                            onJumpToPage()
                        }

                        if let activeImage {
                            lightboxCircleButton(systemImage: "arrow.down.to.line", label: "保存到相册") {
                                PhotoAlbumSaver.save(activeImage) { ok in
                                    let message = ok ? "已保存到相册" : "保存失败，请检查相册权限"
                                    showLocalToast(message)
                                    onToast(message)
                                }
                            }
                        }

                        lightboxCircleButton(systemImage: "pencil", label: "编辑备注") {
                            onEditNote()
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .liquidGlassDarkCard(cornerRadius: 26)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .opacity(chromeVisible ? 1 : 0)
            .allowsHitTesting(chromeVisible)
            .animation(.easeInOut(duration: 0.2), value: chromeVisible)
        }
        .presentationBackground(.clear)
        .preferredColorScheme(.dark)
        .statusBarHidden(!showChrome)
        .task(id: annotation.id) {
            guard image == nil,
                  fallbackImage == nil,
                  let book,
                  let pageIndex = annotation.pageIndex else {
                return
            }
            let fileURL = store.fileURL(for: book)
            let loaded: UIImage? = await Task.detached(priority: .utility) {
                guard let engine = try? ComicImageEngine(book: book, fileURL: fileURL) else { return nil }
                let vPage = VirtualComicPage(index: pageIndex, physicalPageIndex: pageIndex, half: .full)
                return await engine.loadImage(for: vPage, autoCrop: false)
            }.value
            guard !Task.isCancelled, let loaded else { return }
            fallbackImage = loaded
        }
    }

    private func lightboxCircleButton(
        systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .liquidGlassCircle(interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                isPinching = true
                let nextScale = min(4.0, max(1.0, lastZoomScale * value.magnification))
                zoomScale = nextScale
                if nextScale <= 1.01 {
                    panOffset = .zero
                    lastPanOffset = .zero
                }
            }
            .onEnded { _ in
                isPinching = false
                if zoomScale <= 1.01 {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        zoomScale = 1.0
                        lastZoomScale = 1.0
                        panOffset = .zero
                        lastPanOffset = .zero
                    }
                } else {
                    lastZoomScale = zoomScale
                }
            }
    }

    private func dragGesture(in containerSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard !isPinching, !isDismissing else { return }
                if zoomScale > 1.01 {
                    let maxX = containerSize.width * (zoomScale - 1) / 2
                    let maxY = containerSize.height * (zoomScale - 1) / 2
                    let rawX = lastPanOffset.width + value.translation.width
                    let rawY = lastPanOffset.height + value.translation.height
                    panOffset = CGSize(
                        width: min(maxX, max(-maxX, rawX)),
                        height: min(maxY, max(-maxY, rawY))
                    )
                } else if value.translation.height > 0 || isDismissDragging {
                    isDismissDragging = true
                    dismissDragOffset = CGSize(
                        width: value.translation.width * 0.35,
                        height: max(0, value.translation.height)
                    )
                }
            }
            .onEnded { value in
                guard !isDismissing else { return }
                if zoomScale > 1.01 {
                    lastPanOffset = panOffset
                    return
                }
                guard isDismissDragging else { return }

                let pullY = max(0, value.translation.height)
                let predictedY = value.predictedEndTranslation.height
                let isFastFlick = (predictedY - value.translation.height) > 120 && pullY > 24

                if pullY > 90 || isFastFlick {
                    isDismissing = true
                    withAnimation(.easeOut(duration: 0.18)) {
                        dismissDragOffset.height = max(pullY + 180, containerSize.height * 0.55)
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(160))
                        onDismiss()
                    }
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        dismissDragOffset = .zero
                        isDismissDragging = false
                    }
                }
            }
    }

    private func showLocalToast(_ message: String) {
        localToastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            localToast = message
        }
        localToastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                localToast = nil
            }
        }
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
