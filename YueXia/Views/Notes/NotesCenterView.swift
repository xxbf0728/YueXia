import SwiftUI

struct NotesCenterView: View {
    @Environment(LibraryStore.self) private var store
    let onJumpToTarget: (ReaderLaunchTarget) -> Void

    @State private var searchText = ""
    @State private var selectedTag: String?
    @State private var selectedKind: AnnotationKind?
    @State private var selectedColor: HighlightColor?
    @State private var selectedBookId: UUID?
    @State private var editingAnnotation: AnnotationItem?
    @State private var exportShareURL: URL?

    private var bookLookup: [UUID: BookItem] {
        Dictionary(uniqueKeysWithValues: store.books.map { ($0.id, $0) })
    }

    private var filteredAnnotations: [AnnotationItem] {
        store.annotations.filter { item in
            if let selectedBookId, item.bookId != selectedBookId { return false }
            if let selectedKind, item.kind != selectedKind { return false }
            if let selectedColor, item.color != selectedColor { return false }
            if let selectedTag, !item.tags.contains(selectedTag) { return false }
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let q = searchText.lowercased()
                let title = bookLookup[item.bookId]?.title.lowercased() ?? ""
                return item.quoteText.lowercased().contains(q)
                    || item.note.lowercased().contains(q)
                    || item.locationSummary.lowercased().contains(q)
                    || title.contains(q)
                    || item.tags.contains(where: { $0.lowercased().contains(q) })
            }
            return true
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var activeAnnotationTags: [String] {
        let used = Set(store.annotations.flatMap { $0.tags })
        return store.tags.filter { used.contains($0) } + used.filter { !store.tags.contains($0) }.sorted()
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.annotations.isEmpty {
                    ContentUnavailableView {
                        Label("还没有任何标注或笔记", systemImage: "highlighter")
                    } description: {
                        Text("在阅读小说时选中文字即可高亮/批注/打标签；在看漫画时点击工具栏「标注」即可画面打点或框选注释。")
                    }
                } else {
                    List {
                        filterHeaderSection

                        Section("共 \(filteredAnnotations.count) 条记录") {
                            ForEach(filteredAnnotations) { item in
                                annotationCard(item)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("笔记中心")
            .searchable(text: $searchText, prompt: "搜索摘录、批注、书名或标签")
            .toolbar {
                if !filteredAnnotations.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                exportShareURL = store.exportNotesMarkdown(filteredBy: filteredAnnotations)
                            } label: {
                                Label("导出当前列表为 Markdown", systemImage: "doc.richtext")
                            }
                            Button {
                                exportShareURL = store.exportFullBackupJSON()
                            } label: {
                                Label("导出全部数据为 JSON", systemImage: "curlybraces")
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
            .sheet(isPresented: Binding(
                get: { exportShareURL != nil },
                set: { if !$0 { exportShareURL = nil } }
            )) {
                if let url = exportShareURL {
                    ShareSheet(items: [url])
                }
            }
        }
    }

    private var filterHeaderSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Menu {
                        Button("全部书籍") { selectedBookId = nil }
                        ForEach(store.books) { book in
                            Button(book.title) { selectedBookId = book.id }
                        }
                    } label: {
                        chipLabel(
                            selectedBookId.flatMap { bookLookup[$0]?.title } ?? "全部书籍",
                            isActive: selectedBookId != nil,
                            icon: "book.closed"
                        )
                    }

                    Menu {
                        Button("全部类型") { selectedKind = nil }
                        ForEach(AnnotationKind.allCases) { kind in
                            Button {
                                selectedKind = kind
                            } label: {
                                Label(kind.title, systemImage: kind.systemImage)
                            }
                        }
                    } label: {
                        chipLabel(
                            selectedKind?.title ?? "全部类型",
                            isActive: selectedKind != nil,
                            icon: "line.3.horizontal.decrease.circle"
                        )
                    }

                    Menu {
                        Button("全部颜色") { selectedColor = nil }
                        ForEach(HighlightColor.allCases) { c in
                            Button(c.title) { selectedColor = c }
                        }
                    } label: {
                        chipLabel(
                            selectedColor?.title ?? "全部颜色",
                            isActive: selectedColor != nil,
                            icon: "paintpalette"
                        )
                    }
                }
                .padding(.vertical, 2)
            }

            if !activeAnnotationTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(activeAnnotationTags, id: \.self) { tag in
                            let active = selectedTag == tag
                            Button {
                                selectedTag = active ? nil : tag
                            } label: {
                                Text("#\(tag)")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(active ? Color.accentColor : Color(uiColor: .tertiarySystemFill), in: Capsule())
                                    .foregroundStyle(active ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func chipLabel(_ text: String, isActive: Bool, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isActive ? Color.accentColor.opacity(0.18) : Color(uiColor: .tertiarySystemFill), in: Capsule())
        .foregroundStyle(isActive ? Color.accentColor : .primary)
    }

    private func annotationCard(_ item: AnnotationItem) -> some View {
        let book = bookLookup[item.bookId]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(item.color.swiftUIColor)
                    .frame(width: 10, height: 10)
                Label(item.kind.title, systemImage: item.kind.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(item.updatedAt, style: .date)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if let book {
                Text("《\(book.title)》 · \(item.locationSummary)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }

            if !item.quoteText.isEmpty {
                Text(item.quoteText)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(4)
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(item.color.swiftUIColor)
                            .frame(width: 3)
                    }
            }

            if !item.note.isEmpty {
                Text(item.note)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if !item.tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(item.tags, id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }

            HStack {
                Button {
                    onJumpToTarget(
                        ReaderLaunchTarget(
                            bookId: item.bookId,
                            chapterIndex: item.chapterIndex,
                            pageIndex: item.pageIndex,
                            charOffset: item.rangeLocation,
                            highlightAnnotationId: item.id
                        )
                    )
                } label: {
                    Label("跳转原文", systemImage: "arrow.up.right.square")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Spacer()

                Button {
                    editingAnnotation = item
                } label: {
                    Label("编辑", systemImage: "pencil")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                store.deleteAnnotation(item.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}
