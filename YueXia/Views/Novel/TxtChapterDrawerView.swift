import SwiftUI

enum DrawerTab: String, CaseIterable, Identifiable {
    case toc = "章节"
    case bookmarks = "书签"
    case annotations = "摘录"
    var id: String { rawValue }
}

struct TxtChapterDrawerView: View {
    @Environment(LibraryStore.self) private var store

    let book: BookItem
    @Binding var chapters: [ChapterItem]
    let currentChapterIndex: Int
    let onSelectChapter: (Int) -> Void
    let onSelectAnnotation: (AnnotationItem) -> Void
    let onOpenRulesSheet: (() -> Void)?
    let onClose: () -> Void

    @State private var activeTab: DrawerTab = .toc
    @State private var searchQuery = ""
    @State private var isDescending = false
    @State private var renamingChapter: ChapterItem?
    @State private var renameText = ""

    private var isDarkTheme: Bool {
        store.preferences.isActiveThemeDark
    }

    private var drawerBackgroundColor: Color {
        store.preferences.activeBackgroundColor
    }

    private var primaryTextColor: Color {
        store.preferences.activeTextColor
    }

    private var secondaryTextColor: Color {
        store.preferences.activeHeaderFooterColor
    }

    private var surfaceFillColor: Color {
        store.preferences.activeTextColor.opacity(isDarkTheme ? 0.09 : 0.06)
    }

    private var dividerColor: Color {
        store.preferences.activeTextColor.opacity(isDarkTheme ? 0.14 : 0.10)
    }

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
        VStack(spacing: 0) {
            VStack(spacing: 7) {
                segmentedTabs
                mergedSearchAndOrderRow
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 8)

            Rectangle()
                .fill(dividerColor)
                .frame(height: 0.5)

            switch activeTab {
            case .toc:
                chapterList
            case .bookmarks:
                annotationList(filteredAnnotations(bookmarkOnly: true), emptyTitle: "本书暂无书签", emptyIcon: "bookmark")
            case .annotations:
                annotationList(filteredAnnotations(bookmarkOnly: false), emptyTitle: "本书暂无摘录", emptyIcon: "highlighter")
            }

            Rectangle()
                .fill(dividerColor)
                .frame(height: 0.5)

            HStack(spacing: 8) {
                Text("共 \(chapters.count) 章")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(secondaryTextColor)

                Spacer()

                if book.format == .txt, let onOpenRulesSheet {
                    Button {
                        onClose()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                            onOpenRulesSheet()
                        }
                    } label: {
                        Label("分章规则", systemImage: "text.alignleft")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background {
            drawerBackgroundColor
                .ignoresSafeArea(edges: .vertical)
                .shadow(color: .black.opacity(isDarkTheme ? 0.45 : 0.22), radius: 18, x: 4, y: 0)
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(dividerColor)
                .frame(width: 0.5)
                .ignoresSafeArea(edges: .vertical)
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
        .environment(\.colorScheme, isDarkTheme ? .dark : .light)
        .preferredColorScheme(isDarkTheme ? .dark : .light)
    }

    // MARK: - Subviews

    private var segmentedTabs: some View {
        HStack(spacing: 2) {
            ForEach(DrawerTab.allCases) { tab in
                let isActive = activeTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        activeTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5.5)
                        .background(
                            isActive ? Color.accentColor.opacity(isDarkTheme ? 0.24 : 0.16) : Color.clear,
                            in: Capsule()
                        )
                        .foregroundStyle(isActive ? Color.accentColor : secondaryTextColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .background(surfaceFillColor, in: Capsule())
    }

    private var mergedSearchAndOrderRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5))
                    .foregroundStyle(secondaryTextColor)
                TextField("搜索目录", text: $searchQuery)
                    .font(.system(size: 13))
                    .foregroundStyle(primaryTextColor)
                    .textFieldStyle(.plain)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(secondaryTextColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(surfaceFillColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isDescending.toggle()
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: isDescending ? "arrow.down" : "arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isDescending ? "倒序" : "正序")
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 9)
                .frame(height: 32)
                .background(surfaceFillColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .foregroundStyle(primaryTextColor)
            }
            .buttonStyle(.plain)
        }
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
                        HStack(spacing: 8) {
                            Text("\(chapter.index + 1)")
                                .font(.system(size: 11.5, weight: isCurrent ? .bold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(isCurrent ? Color.accentColor : secondaryTextColor)
                                .frame(minWidth: 24, alignment: .trailing)

                            Text(chapter.title)
                                .font(.system(size: 14, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? Color.accentColor : primaryTextColor)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6.5)
                        .frame(minHeight: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(
                        ZStack(alignment: .leading) {
                            isCurrent ? Color.accentColor.opacity(isDarkTheme ? 0.16 : 0.12) : Color.clear
                            if isCurrent {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(Color.accentColor)
                                    .frame(width: 3)
                                    .padding(.vertical, 6)
                                    .padding(.leading, 3)
                            }
                        }
                    )
                    .listRowSeparator(.hidden)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(dividerColor.opacity(0.45))
                            .frame(height: 0.5)
                            .padding(.leading, 14)
                    }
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
            .environment(\.defaultMinListRowHeight, 38)
            .scrollContentBackground(.hidden)
            .onAppear {
                DispatchQueue.main.async {
                    proxy.scrollTo(currentChapterIndex, anchor: .center)
                }
            }
            .onChange(of: activeTab) { _, newTab in
                if newTab == .toc {
                    DispatchQueue.main.async {
                        proxy.scrollTo(currentChapterIndex, anchor: .center)
                    }
                }
            }
        }
    }

    private func annotationList(_ items: [AnnotationItem], emptyTitle: String, emptyIcon: String) -> some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: emptyIcon)
                    .foregroundStyle(secondaryTextColor)
            } else {
                List {
                    ForEach(items) { item in
                        Button {
                            onSelectAnnotation(item)
                            onClose()
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Circle()
                                        .fill(item.color.swiftUIColor)
                                        .frame(width: 7, height: 7)
                                    Text(item.locationSummary)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(item.createdAt, style: .date)
                                        .font(.caption2)
                                        .foregroundStyle(secondaryTextColor)
                                }
                                if !item.quoteText.isEmpty {
                                    Text(item.quoteText)
                                        .font(.subheadline)
                                        .foregroundStyle(primaryTextColor)
                                        .lineLimit(3)
                                }
                                if !item.note.isEmpty {
                                    Text(item.note)
                                        .font(.caption)
                                        .foregroundStyle(secondaryTextColor)
                                }
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(dividerColor)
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
