import SwiftUI

enum DrawerTab: String, CaseIterable, Identifiable {
    case toc = "目录"
    case bookmarks = "书签"
    case annotations = "标注"
    var id: String { rawValue }
}

struct TxtChapterDrawerView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let book: BookItem
    @Binding var chapters: [ChapterItem]
    let currentChapterIndex: Int
    let onSelectChapter: (Int) -> Void
    let onSelectAnnotation: (AnnotationItem) -> Void
    let onOpenRulesSheet: (() -> Void)?

    @State private var activeTab: DrawerTab = .toc
    @State private var renamingChapter: ChapterItem?
    @State private var renameText = ""

    private var bookAnnotations: [AnnotationItem] {
        store.annotations(for: book.id)
    }

    private var bookmarks: [AnnotationItem] {
        bookAnnotations.filter { $0.kind == .bookmark }
    }

    private var highlights: [AnnotationItem] {
        bookAnnotations.filter { $0.kind != .bookmark }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("视图", selection: $activeTab) {
                    ForEach(DrawerTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                switch activeTab {
                case .toc:
                    tocList
                case .bookmarks:
                    annotationList(bookmarks, emptyTitle: "暂无书签", emptyIcon: "bookmark")
                case .annotations:
                    annotationList(highlights, emptyTitle: "暂无高亮与批注", emptyIcon: "highlighter")
                }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if book.format == .txt, let onOpenRulesSheet {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("分章规则") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                onOpenRulesSheet()
                            }
                        }
                    }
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
    }

    private var tocList: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(chapters) { chapter in
                    let isCurrent = chapter.index == currentChapterIndex
                    Button {
                        onSelectChapter(chapter.index)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(chapter.title)
                                    .font(.subheadline.weight(isCurrent ? .bold : .regular))
                                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                    .lineLimit(2)
                                if book.format == .txt {
                                    Text("\(chapter.charLength) 字")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if isCurrent {
                                Image(systemName: "book.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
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
                            dismiss()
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
            }
        }
    }
}
