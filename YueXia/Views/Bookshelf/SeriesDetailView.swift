import SwiftUI

struct SeriesDetailView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let series: BookSeries
    let onOpenBook: (BookItem) -> Void

    @State private var editingBook: BookItem?
    @State private var showingRenameAlert = false
    @State private var editedTitle = ""

    private var liveSeries: BookSeries {
        store.series.first(where: { $0.id == series.id }) ?? series
    }

    private var books: [BookItem] {
        store.booksInSeries(liveSeries)
    }

    private var nextToRead: BookItem? {
        books.first(where: { $0.progress > 0 && $0.progress < 0.99 }) ?? books.first
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    SeriesCoverCardView(series: liveSeries, books: books)
                        .frame(width: 84)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(liveSeries.title)
                            .font(.title3.weight(.bold))
                        Text("共 \(books.count) 册 / 话")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        if let next = nextToRead {
                            Button {
                                onOpenBook(next)
                            } label: {
                                Label("继续阅读 · \(next.title)", systemImage: "play.fill")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            Section("阅读顺序（支持拖动调整）") {
                ForEach(books) { book in
                    Button {
                        onOpenBook(book)
                    } label: {
                        HStack(spacing: 12) {
                            BookCoverCardView(book: book, showProgress: false)
                                .frame(width: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(book.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                HStack(spacing: 8) {
                                    Text(book.formatDisplayBadge)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                    Text(book.formattedProgress)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                    }
                    .contextMenu {
                        Button {
                            editingBook = book
                        } label: {
                            Label("编辑详情", systemImage: "pencil")
                        }
                        Button {
                            store.assignBook(book.id, toSeries: nil)
                        } label: {
                            Label("移出本系列", systemImage: "folder.badge.minus")
                        }
                    }
                }
                .onMove(perform: moveBooks)
            }
        }
        .navigationTitle(liveSeries.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                EditButton()
                Menu {
                    Button {
                        editedTitle = liveSeries.title
                        showingRenameAlert = true
                    } label: {
                        Label("重命名系列", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        store.deleteSeries(liveSeries, deleteBooks: false)
                        dismiss()
                    } label: {
                        Label("解散系列（保留单册）", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("重命名系列", isPresented: $showingRenameAlert) {
            TextField("系列名称", text: $editedTitle)
            Button("保存") {
                let clean = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty, let idx = store.series.firstIndex(where: { $0.id == liveSeries.id }) {
                    store.series[idx].title = clean
                    store.saveDatabase()
                }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: $editingBook) { book in
            BookMetadataEditorSheet(book: book)
        }
    }

    private func moveBooks(from source: IndexSet, to destination: Int) {
        var reordered = books
        reordered.move(fromOffsets: source, toOffset: destination)
        guard let sIdx = store.series.firstIndex(where: { $0.id == liveSeries.id }) else { return }
        store.series[sIdx].bookIds = reordered.map { $0.id }
        for (order, book) in reordered.enumerated() {
            if let bIdx = store.books.firstIndex(where: { $0.id == book.id }) {
                store.books[bIdx].seriesOrder = order
            }
        }
        store.saveDatabase()
    }
}
