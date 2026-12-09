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
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                segmentedTabs
                mergedSearchAndOrderRow
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 10)

            Divider().opacity(0.22)

            switch activeTab {
            case .toc:
                chapterList
            case .bookmarks:
                annotationList(filteredAnnotations(bookmarkOnly: true), emptyTitle: "本书暂无书签", emptyIcon: "bookmark")
            case .annotations:
                annotationList(filteredAnnotations(bookmarkOnly: false), emptyTitle: "本书暂无高亮与批注", emptyIcon: "highlighter")
            }

            // Spacious Safe Footer above bottom rounded corners
            HStack {
                Text("共 \(chapters.count) 章")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                if book.format == .txt, let onOpenRulesSheet {
                    Button {
                        onClose()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onOpenRulesSheet()
                        }
                    } label: {
                        Label("分章规则", systemImage: "text.alignleft")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 10)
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
        .preferredColorScheme(store.preferences.isActiveThemeDark ? .dark : .light)
    }

    // MARK: - Subviews

    private var segmentedTabs: some View {
        HStack(spacing: 3) {
            ForEach(DrawerTab.allCases) { tab in
                let isActive = activeTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        activeTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 13.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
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
    }

    private var mergedSearchAndOrderRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13.5))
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
            .frame(height: 38)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isDescending.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isDescending ? "arrow.down" : "arrow.up")
                        .font(.system(size: 12, weight: .semibold))
                    Text(isDescending ? "倒序" : "正序")
                        .font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.primary)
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
                        HStack(spacing: 12) {
                            Text("\(chapter.index + 1)")
                                .font(.system(size: 12.5, weight: isCurrent ? .bold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                                .frame(width: 30, alignment: .trailing)

                            Text(chapter.title)
                                .font(.system(size: 15, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                .lineLimit(1)

                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                    .listRowBackground(
                        ZStack(alignment: .leading) {
                            isCurrent ? Color.accentColor.opacity(0.14) : Color.clear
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
