import SwiftUI

enum DrawerTab: String, CaseIterable, Identifiable {
    case toc = "章节"
    case bookmarks = "书签"
    case annotations = "标注"
    var id: String { rawValue }
}

struct TxtChapterDrawerView: View {
    @Environment(LibraryStore.self) private var store

    let book: BookItem
    @Binding var chapters: [ChapterItem]
    let currentChapterIndex: Int
    let onSelectChapter: (Int) -> Void
    let onSelectAnnotation: (AnnotationItem) -> Void
    let onOpenNotesOverview: () -> Void
    let onOpenRulesSheet: (() -> Void)?
    let onClose: () -> Void

    @State private var activeTab: DrawerTab = .toc
    @State private var searchQuery = ""
    @State private var isDescending = false
    @State private var renamingChapter: ChapterItem?
    @State private var renameText = ""

    private var bookAnnotations: [AnnotationItem] {
        store.annotations(for: book.id)
    }

    private var filteredChapters: [ChapterItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = q.isEmpty ? chapters : chapters.filter { $0.title.lowercased().contains(q) }
        return isDescending ? Array(base.reversed()) : base
    }

    private func filteredAnnotations(bookmarkOnly: Bool) -> [AnnotationItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let subset = bookAnnotations.filter { bookmarkOnly ? $0.kind == .bookmark : $0.kind != .bookmark }
        let matched = q.isEmpty ? subset : subset.filter {
            $0.quoteText.lowercased().contains(q)
                || $0.note.lowercased().contains(q)
                || $0.locationSummary.lowercased().contains(q)
        }
        return isDescending ? Array(matched.reversed()) : matched
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.black.opacity(0.42)
                    .ignoresSafeArea()
                    .onTapGesture {
                        onClose()
                    }

                VStack(spacing: 0) {
                    drawerHeader
                    segmentedTabs
                    searchBar
                    sortOrderSegmentedBar

                    Divider()
                        .opacity(0.25)

                    switch activeTab {
                    case .toc:
                        chapterList
                    case .bookmarks:
                        annotationList(filteredAnnotations(bookmarkOnly: true), emptyTitle: "本书暂无书签", emptyIcon: "bookmark")
                    case .annotations:
                        annotationList(filteredAnnotations(bookmarkOnly: false), emptyTitle: "本书暂无高亮与批注", emptyIcon: "highlighter")
                    }

                    if book.format == .txt, let onOpenRulesSheet {
                        HStack {
                            Text("共 \(chapters.count) 章")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                onClose()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                    onOpenRulesSheet()
                                }
                            } label: {
                                Label("分章规则", systemImage: "text.alignleft")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(Color(uiColor: .secondarySystemBackground).opacity(0.55))
                    }
                }
                .frame(width: min(360, geo.size.width * 0.85))
                .frame(maxHeight: .infinity)
                .background(.ultraThickMaterial)
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 24,
                        topTrailingRadius: 24,
                        style: .continuous
                    )
                )
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 24,
                        topTrailingRadius: 24,
                        style: .continuous
                    )
                    .stroke(.white.opacity(0.12), lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.45), radius: 24, x: 8, y: 0)
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .alert("重命名章节", isPresented: Binding(
            get: { renamingChapter != nil },
            set: { if !$0 { renamingChapter = nil } }
        )) {
            TextField("章节标题", text: $renameText)
            Button("保存") {
                if let target = renamingChapter,
                   let idx = chapters.firstIndex(where: { $0.id == target.id }) {
                    chapters[idx].title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    store.saveChapters(chapters, for: book.id)
                }
                renamingChapter = nil
            }
            Button("取消", role: .cancel) { renamingChapter = nil }
        }
    }

    // MARK: - Subviews

    private var drawerHeader: some View {
        HStack {
            Text("目录")
                .font(.system(size: 20, weight: .bold))

            Spacer()

            Button {
                onClose()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    onOpenNotesOverview()
                }
            } label: {
                Label("笔记总览", systemImage: "doc.plaintext")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var segmentedTabs: some View {
        HStack(spacing: 2) {
            ForEach(DrawerTab.allCases) { tab in
                let isActive = activeTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activeTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            isActive ? Color.accentColor.opacity(0.20) : Color.clear,
                            in: Capsule()
                        )
                        .foregroundStyle(isActive ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
            TextField("搜索目录", text: $searchQuery)
                .font(.system(size: 14))
                .textFieldStyle(.plain)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private var sortOrderSegmentedBar: some View {
        HStack(spacing: 2) {
            sortButton("正序", active: !isDescending) {
                isDescending = false
            }
            sortButton("倒序", active: isDescending) {
                isDescending = true
            }
        }
        .padding(3)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func sortButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    active ? Color(uiColor: .systemGray) : Color.clear,
                    in: Capsule()
                )
                .foregroundStyle(active ? .white : .secondary)
        }
        .buttonStyle(.plain)
    }

    private var chapterList: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(filteredChapters) { chapter in
                    let isCurrent = chapter.index == currentChapterIndex
                    Button {
                        onSelectChapter(chapter.index)
                        onClose()
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(chapter.index + 1)")
                                .font(.system(size: 12, weight: isCurrent ? .bold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                                .frame(width: 26, alignment: .trailing)

                            Text(chapter.title)
                                .font(.system(size: 14.5, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                .lineLimit(1)

                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                    .listRowBackground(
                        ZStack(alignment: .leading) {
                            isCurrent ? Color.accentColor.opacity(0.16) : Color.clear
                            if isCurrent {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(Color.accentColor)
                                    .frame(width: 3.5)
                                    .padding(.vertical, 5)
                                    .padding(.leading, 4)
                            }
                        }
                    )
                    .listRowSeparator(.hidden)
                    .id(chapter.index)
                    .swipeActions(edge: .trailing) {
                        if book.format == .txt {
                            Button {
                                renamingChapter = chapter
                                renameText = chapter.title
                            } label: {
                                Label("重命名", systemImage: "pencil")
                            }
                            .tint(.blue)

                            if chapter.index > 0 {
                                Button {
                                    chapters = TxtParserService.shared.mergeChapter(at: chapter.index, intoPreviousIn: chapters)
                                    store.saveChapters(chapters, for: book.id)
                                } label: {
                                    Label("并入上章", systemImage: "arrow.up.to.line")
                                }
                                .tint(.orange)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onAppear {
                DispatchQueue.main.async {
                    proxy.scrollTo(currentChapterIndex, anchor: .center)
                }
            }
        }
    }

    private func annotationList(_ items: [AnnotationItem], emptyTitle: String, emptyIcon: String) -> some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: emptyIcon)
            } else {
                List {
                    ForEach(items) { item in
                        Button {
                            onSelectAnnotation(item)
                            onClose()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Circle()
                                        .fill(item.color.swiftUIColor)
                                        .frame(width: 8, height: 8)
                                    Text(item.locationSummary)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                    Spacer()
                                    Text(item.createdAt, style: .date)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                if !item.quoteText.isEmpty {
                                    Text(item.quoteText)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(3)
                                }
                                if !item.note.isEmpty {
                                    Text(item.note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowBackground(Color.clear)
                        .swipeActions {
                            Button(role: .destructive) {
                                store.deleteAnnotation(item.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }
}

struct BookNotesOverviewSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let book: BookItem
    let onJumpToAnnotation: (AnnotationItem) -> Void
    @State private var shareURL: URL?

    private var list: [AnnotationItem] {
        store.annotations(for: book.id).sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        NavigationStack {
            Group {
                if list.isEmpty {
                    ContentUnavailableView("本书暂无标注或书签", systemImage: "highlighter")
                } else {
                    List(list) { item in
                        Button {
                            onJumpToAnnotation(item)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Circle().fill(item.color.swiftUIColor).frame(width: 8, height: 8)
                                    Text("\(item.kind.title) · \(item.locationSummary)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                    Spacer()
                                    Text(item.updatedAt, style: .date)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                if !item.quoteText.isEmpty {
                                    Text(item.quoteText)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(3)
                                }
                                if !item.note.isEmpty {
                                    Text(item.note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("笔记总览 (\(list.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if !list.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            shareURL = store.exportNotesMarkdown(filteredBy: list)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
            .sheet(isPresented: Binding(
                get: { shareURL != nil },
                set: { if !$0 { shareURL = nil } }
            )) {
                if let url = shareURL {
                    ShareSheet(items: [url])
                }
            }
        }
    }
}
