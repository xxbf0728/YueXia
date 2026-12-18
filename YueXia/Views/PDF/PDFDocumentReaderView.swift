import SwiftUI
import PDFKit

struct PDFOutlineEntry: Identifiable {
    let id = UUID()
    let title: String
    let pageIndex: Int
    let depth: Int
}

struct PDFDocumentReaderView: View {
    @Environment(LibraryStore.self) private var store

    let book: BookItem
    let initialPageIndex: Int?
    let onSwitchToComicMode: () -> Void
    let onClose: () -> Void

    @State private var document: PDFDocument?
    @State private var currentPageIndex: Int = 0
    @State private var showControls = false
    @State private var showingDrawer = false
    @State private var showingSearch = false
    @State private var editingAnnotation: AnnotationItem?
    @State private var bookForMetadata: BookItem?

    @State private var searchQuery = ""
    @State private var searchResults: [(pageIndex: Int, snippet: String)] = []
    @State private var searchTask: Task<Void, Never>?
    @State private var outlineEntries: [PDFOutlineEntry] = []

    private var liveBookTitle: String {
        store.books.first(where: { $0.id == book.id })?.title ?? book.title
    }

    private var totalPages: Int {
        max(1, document?.pageCount ?? 1)
    }

    private var isBookmarkedHere: Bool {
        store.annotations(for: book.id).contains {
            $0.kind == .bookmark && $0.pageIndex == currentPageIndex
        }
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            if let document {
                PDFKitCanvasView(
                    document: document,
                    currentPageIndex: $currentPageIndex,
                    annotations: store.annotations(for: book.id),
                    horizontalPaging: store.preferences.pdfHorizontalPaging,
                    invertColors: store.preferences.pdfInvertColors,
                    onTapCenter: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showControls.toggle()
                        }
                    },
                    onCreateSelectionAnnotation: { action, quote, pageIdx, rects in
                        handlePDFSelection(action: action, quote: quote, pageIndex: pageIdx, rects: rects)
                    }
                )
                .ignoresSafeArea()
            } else {
                ProgressView("正在加载 PDF...")
            }

            if showControls {
                controlsOverlay
            }
        }
        .statusBarHidden(!showControls)
        .keepScreenAwake(store.preferences.keepScreenAwakeWhileReading)
        .onAppear {
            loadPDF()
        }
        .onDisappear {
            searchTask?.cancel()
        }
        .onChange(of: currentPageIndex) { _, newValue in
            let pct = Double(newValue + 1) / Double(totalPages)
            store.updateProgress(
                bookId: book.id,
                progress: pct,
                pageIndex: newValue,
                totalUnits: totalPages
            )
        }
        .sheet(isPresented: $showingDrawer) {
            pdfDrawerSheet
        }
        .sheet(isPresented: $showingSearch) {
            pdfSearchSheet
        }
        .sheet(item: $editingAnnotation) { item in
            AnnotationEditorSheet(annotation: item)
        }
        .sheet(item: $bookForMetadata) { b in
            BookMetadataEditorSheet(book: b)
        }
    }

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            LiquidGlassGroup {
                HStack(spacing: 12) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .liquidGlassCircle(interactive: true)
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 6)

                    Button {
                        bookForMetadata = store.books.first(where: { $0.id == book.id }) ?? book
                    } label: {
                        HStack(spacing: 6) {
                            Text(liveBookTitle)
                                .font(.system(size: 16, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 6)

                    Menu {
                        Button {
                            toggleBookmark()
                        } label: {
                            Label(
                                isBookmarkedHere ? "取消收藏本页" : "收藏本页",
                                systemImage: isBookmarkedHere ? "bookmark.fill" : "bookmark"
                            )
                        }

                        Button {
                            showingDrawer = true
                        } label: {
                            Label("目录与标注", systemImage: "list.bullet")
                        }

                        Button {
                            showingSearch = true
                        } label: {
                            Label("全文搜索", systemImage: "magnifyingglass")
                        }

                        Divider()

                        Button {
                            onSwitchToComicMode()
                        } label: {
                            Label("切换为漫画模式", systemImage: "photo.stack")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .liquidGlassCircle(interactive: true)
                    }
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 12)

            Spacer()

            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Text("\(currentPageIndex + 1)")
                        .font(.caption.monospacedDigit())
                        .frame(width: 32)
                    Slider(
                        value: Binding(
                            get: { Double(currentPageIndex) },
                            set: { currentPageIndex = Int(round($0)) }
                        ),
                        in: 0...Double(max(1, totalPages - 1)),
                        step: 1
                    )
                    Text("\(totalPages)")
                        .font(.caption.monospacedDigit())
                        .frame(width: 34)
                }

                HStack(spacing: 10) {
                    Image(systemName: "sun.min")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { store.preferences.readerBrightness },
                            set: { val in
                                store.preferences.readerBrightness = val
                                BrightnessHelper.apply(val)
                                store.scheduleDebouncedSave()
                            }
                        ),
                        in: 0.05...1.0
                    )
                    Image(systemName: "sun.max.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button {
                        store.preferences.pdfHorizontalPaging.toggle()
                        store.saveDatabase()
                    } label: {
                        Label(
                            store.preferences.pdfHorizontalPaging ? "横向翻页" : "竖向连续",
                            systemImage: store.preferences.pdfHorizontalPaging ? "arrow.left.and.right" : "arrow.up.and.down"
                        )
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        store.preferences.pdfInvertColors.toggle()
                        store.saveDatabase()
                    } label: {
                        Label(
                            store.preferences.pdfInvertColors ? "暗色反显：开" : "暗色反显：关",
                            systemImage: "moon.circle"
                        )
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            store.preferences.pdfInvertColors ? Color.accentColor.opacity(0.24) : Color.white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        bookForMetadata = store.books.first(where: { $0.id == book.id }) ?? book
                    } label: {
                        Label("标签", systemImage: "tag")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .transition(.opacity)
    }

    private var pdfDrawerSheet: some View {
        NavigationStack {
            List {
                if !outlineEntries.isEmpty {
                    Section("PDF 目录") {
                        ForEach(outlineEntries) { entry in
                            Button {
                                currentPageIndex = entry.pageIndex
                                showingDrawer = false
                            } label: {
                                HStack {
                                    Text(entry.title)
                                        .padding(.leading, CGFloat(entry.depth * 14))
                                    Spacer()
                                    Text("P.\(entry.pageIndex + 1)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                let list = store.annotations(for: book.id)
                Section("书签与标注 (\(list.count))") {
                    if list.isEmpty {
                        Text("暂无书签或高亮标注")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(list) { item in
                            Button {
                                if let page = item.pageIndex {
                                    currentPageIndex = page
                                }
                                showingDrawer = false
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Circle().fill(item.color.swiftUIColor).frame(width: 8, height: 8)
                                        Text("\(item.kind.title) · \(item.locationSummary)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    if !item.quoteText.isEmpty {
                                        Text(item.quoteText).font(.subheadline).lineLimit(2)
                                    }
                                    if !item.note.isEmpty {
                                        Text(item.note).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("目录与标注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) { showingDrawer = false }
                }
            }
        }
    }

    private var pdfSearchSheet: some View {
        NavigationStack {
            List {
                ForEach(Array(searchResults.enumerated()), id: \.offset) { _, hit in
                    Button {
                        currentPageIndex = hit.pageIndex
                        showingSearch = false
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("第 \(hit.pageIndex + 1) 页")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                            Text(hit.snippet)
                                .font(.subheadline)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .navigationTitle("PDF 全文搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchQuery, prompt: "输入关键词")
            .onChange(of: searchQuery) { _, q in
                runPDFSearch(q)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) { showingSearch = false }
                }
            }
        }
    }

    // MARK: - Helpers

    private func loadPDF() {
        let url = store.fileURL(for: book)
        guard let doc = PDFDocument(url: url) else { return }
        self.document = doc
        self.currentPageIndex = max(0, min(initialPageIndex ?? book.currentPageIndex, max(0, doc.pageCount - 1)))

        var items: [PDFOutlineEntry] = []
        if let root = doc.outlineRoot {
            collectOutline(root, depth: -1, doc: doc, into: &items)
        }
        self.outlineEntries = items
    }

    private func collectOutline(_ node: PDFOutline, depth: Int, doc: PDFDocument, into out: inout [PDFOutlineEntry]) {
        if depth >= 0, let label = node.label, let destPage = node.destination?.page {
            let pageIdx = doc.index(for: destPage)
            out.append(PDFOutlineEntry(title: label, pageIndex: pageIdx, depth: depth))
        }
        for i in 0..<node.numberOfChildren {
            if let child = node.child(at: i) {
                collectOutline(child, depth: depth + 1, doc: doc, into: &out)
            }
        }
    }

    private func runPDFSearch(_ query: String) {
        searchTask?.cancel()
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let doc = document else {
            searchResults = []
            return
        }
        searchTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let matches = doc.findString(clean, withOptions: [.caseInsensitive])
            guard !Task.isCancelled else { return }
            searchResults = matches.prefix(80).compactMap { sel in
                guard let page = sel.pages.first else { return nil }
                let idx = doc.index(for: page)
                return (idx, sel.string ?? clean)
            }
        }
    }

    private func handlePDFSelection(action: NovelSelectionAction, quote: String, pageIndex: Int, rects: [NormalizedRect]) {
        let kind: AnnotationKind = (action == .underline) ? .textUnderline : .textHighlight
        let item = AnnotationItem(
            bookId: book.id,
            kind: kind,
            color: .amber,
            quoteText: quote,
            pageIndex: pageIndex,
            pdfSelectionRects: rects
        )
        if action == .highlight || action == .underline {
            store.upsertAnnotation(item)
        } else {
            editingAnnotation = item
        }
    }

    private func toggleBookmark() {
        if let existing = store.annotations(for: book.id).first(where: {
            $0.kind == .bookmark && $0.pageIndex == currentPageIndex
        }) {
            store.deleteAnnotation(existing.id)
        } else {
            let item = AnnotationItem(
                bookId: book.id,
                kind: .bookmark,
                color: .sky,
                pageIndex: currentPageIndex
            )
            store.upsertAnnotation(item)
        }
    }
}
