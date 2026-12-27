import SwiftUI
import UIKit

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
    var onChapterMerged: ((Int) -> Void)? = nil
    let onClose: () -> Void

    @State private var activeTab: DrawerTab = .toc
    @State private var searchQuery = ""
    @State private var isDescending = false
    @State private var renamingChapter: ChapterItem?
    @State private var renameText = ""
    @State private var editingBookmark: AnnotationItem?

    @State private var visibleTracker = VisibleRowTracker()
    @State private var isScrubbing = false
    @State private var scrubProgress: CGFloat = 0
    @State private var scrubbingChapterTitle = ""
    @State private var scrubbingPosition = 0
    @State private var lastScrubbedChapterIndex: Int?

    private let bookmarkRed = Color(red: 0.85, green: 0.34, blue: 0.30)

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

    private var bookmarksByChapter: [Int: [AnnotationItem]] {
        let grouped = Dictionary(
            grouping: bookAnnotations.filter { $0.kind == .bookmark && $0.chapterIndex != nil },
            by: { $0.chapterIndex! }
        )
        return grouped.mapValues { list in
            list.sorted { lhs, rhs in
                let lp = lhs.pageIndex ?? Int.max
                let rp = rhs.pageIndex ?? Int.max
                if lp != rp { return lp < rp }
                let ll = lhs.rangeLocation ?? 0
                let rl = rhs.rangeLocation ?? 0
                if ll != rl { return ll < rl }
                return lhs.createdAt < rhs.createdAt
            }
        }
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
                bookmarkList(filteredAnnotations(bookmarkOnly: true))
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

                if let onOpenRulesSheet {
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
                let clean = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty,
                   let target = renamingChapter,
                   let idx = chapters.firstIndex(where: { $0.id == target.id }) {
                    chapters[idx].title = clean
                    store.saveChapters(chapters, for: book.id)
                }
                renamingChapter = nil
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) { renamingChapter = nil }
        }
        .sheet(item: $editingBookmark) { item in
            AnnotationEditorSheet(annotation: item)
                .environment(store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(isDarkTheme ? .dark : .light)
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
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isDescending.toggle()
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isDescending ? Color.accentColor : secondaryTextColor)
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isDescending ? "切换为正序" : "切换为倒序")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 32)
        .background(surfaceFillColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var chapterList: some View {
        let items = filteredChapters
        let showFastScroller = items.count >= 8
        let chapterBookmarksMap = bookmarksByChapter

        return ScrollViewReader { proxy in
            List {
                ForEach(Array(items.enumerated()), id: \.element.id) { position, chapter in
                    let isCurrent = chapter.index == currentChapterIndex
                    let chapterBookmarks = chapterBookmarksMap[chapter.index] ?? []

                    HStack(spacing: 6) {
                        Button {
                            onSelectChapter(chapter.index)
                            onClose()
                        } label: {
                            Text(chapter.title)
                                .font(.system(size: 14, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? Color.accentColor : primaryTextColor)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if !chapterBookmarks.isEmpty {
                            chapterBookmarkBadge(bookmarks: chapterBookmarks)
                        }

                        if chapter.displayWordCount > 0 {
                            Text(formattedWordCount(chapter.displayWordCount))
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(secondaryTextColor)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, showFastScroller ? 18 : 14)
                    .padding(.vertical, 2)
                    .frame(minHeight: 38)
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
                    .onAppear {
                        visibleTracker.positions.insert(position)
                        if !isScrubbing {
                            syncScrubProgressFromVisibleRows(totalCount: items.count)
                        }
                    }
                    .onDisappear {
                        visibleTracker.positions.remove(position)
                        if !isScrubbing {
                            syncScrubProgressFromVisibleRows(totalCount: items.count)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button {
                            renamingChapter = chapter
                            renameText = chapter.title
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        .tint(.blue)

                        if chapter.index > 0 {
                            Button {
                                let mergedIndex = chapter.index
                                onChapterMerged?(mergedIndex)
                            } label: {
                                Label("并入上章", systemImage: "arrow.up.to.line")
                            }
                            .tint(.orange)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 38)
            .scrollContentBackground(.hidden)
            .scrollIndicators(showFastScroller ? .hidden : .automatic)
            .overlay(alignment: .trailing) {
                if showFastScroller {
                    fastScrollerOverlay(items: items, proxy: proxy)
                }
            }
            .onAppear {
                visibleTracker.positions.removeAll()
                syncInitialScrubProgress(items: items)
                DispatchQueue.main.async {
                    proxy.scrollTo(currentChapterIndex, anchor: .center)
                }
            }
            .onChange(of: activeTab) { _, newTab in
                if newTab == .toc {
                    visibleTracker.positions.removeAll()
                    syncInitialScrubProgress(items: items)
                    DispatchQueue.main.async {
                        proxy.scrollTo(currentChapterIndex, anchor: .center)
                    }
                }
            }
            .onChange(of: isDescending) { _, _ in
                visibleTracker.positions.removeAll()
                syncInitialScrubProgress(items: filteredChapters)
            }
            .onChange(of: searchQuery) { _, _ in
                visibleTracker.positions.removeAll()
                syncInitialScrubProgress(items: filteredChapters)
            }
        }
    }

    @ViewBuilder
    private func chapterBookmarkBadge(bookmarks: [AnnotationItem]) -> some View {
        if bookmarks.count == 1, let single = bookmarks.first {
            Button {
                onSelectAnnotation(single)
                onClose()
            } label: {
                bookmarkBadgeVisual(count: 1)
                    .frame(width: 20, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("跳转到该章书签")
        } else {
            Menu {
                ForEach(Array(bookmarks.enumerated()), id: \.element.id) { idx, bm in
                    Button {
                        onSelectAnnotation(bm)
                        onClose()
                    } label: {
                        Text(bookmarkMenuTitle(bm, fallbackIndex: idx))
                        if let preview = bookmarkMenuPreview(bm) {
                            Text(preview)
                        }
                    }
                }
            } label: {
                bookmarkBadgeVisual(count: bookmarks.count)
                    .frame(width: 20, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择该章 \(bookmarks.count) 个书签")
        }
    }

    private func bookmarkBadgeVisual(count: Int) -> some View {
        ZStack {
            Image(systemName: "bookmark.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 15, height: 19)
                .foregroundStyle(bookmarkRed)

            if count >= 2 {
                Text(count > 9 ? "9+" : "\(count)")
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .frame(width: 14)
                    .offset(y: -1.5)
            }
        }
    }

    private func bookmarkMenuTitle(_ bm: AnnotationItem, fallbackIndex: Int) -> String {
        if let pageIndex = bm.pageIndex {
            return "第 \(pageIndex + 1) 页"
        }
        return "书签 \(fallbackIndex + 1)"
    }

    private func bookmarkMenuPreview(_ bm: AnnotationItem) -> String? {
        let cleaned = bm.quoteText
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > 28 {
            return String(cleaned.prefix(28)) + "…"
        }
        return cleaned
    }

    private func formattedWordCount(_ count: Int) -> String {
        if count < 10_000 {
            return "\(count)字"
        }
        return String(format: "%.1f万字", Double(count) / 10_000.0)
    }

    private func fastScrollerOverlay(items: [ChapterItem], proxy: ScrollViewProxy) -> some View {
        GeometryReader { geo in
            let topPadding: CGFloat = 10
            let bottomPadding: CGFloat = 10
            let thumbHeight: CGFloat = isScrubbing ? 42 : 34
            let thumbWidth: CGFloat = isScrubbing ? 6 : 3.5
            let travel = max(1, geo.size.height - topPadding - bottomPadding - thumbHeight)
            let thumbCenterY = topPadding + thumbHeight / 2 + scrubProgress * travel
            let bubbleCenterY = min(max(24, thumbCenterY), max(24, geo.size.height - 24))

            ZStack(alignment: .trailing) {
                HStack(spacing: 6) {
                    Text(scrubbingChapterTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(primaryTextColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("\(scrubbingPosition + 1)/\(items.count)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(secondaryTextColor)
                        .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(dividerColor, lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(isDarkTheme ? 0.35 : 0.14), radius: 8, x: 0, y: 2)
                .frame(maxWidth: 190, alignment: .trailing)
                .padding(.trailing, 24)
                .frame(width: geo.size.width, alignment: .trailing)
                .position(x: geo.size.width / 2, y: bubbleCenterY)
                .opacity(isScrubbing && !scrubbingChapterTitle.isEmpty ? 1 : 0)
                .scaleEffect(isScrubbing ? 1 : 0.94, anchor: .trailing)
                .animation(.easeOut(duration: 0.18), value: isScrubbing)
                .allowsHitTesting(false)

                Capsule(style: .continuous)
                    .fill(isScrubbing ? Color.accentColor : secondaryTextColor.opacity(isDarkTheme ? 0.42 : 0.34))
                    .frame(width: thumbWidth, height: thumbHeight)
                    .shadow(color: isScrubbing ? Color.accentColor.opacity(0.35) : .clear, radius: 4, x: 0, y: 0)
                    .position(x: geo.size.width - thumbWidth / 2 - 3.5, y: thumbCenterY)
                    .animation(.easeOut(duration: 0.15), value: isScrubbing)
                    .allowsHitTesting(false)

                Color.clear
                    .frame(width: 22, height: geo.size.height)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { value in
                                guard !items.isEmpty else { return }
                                if !isScrubbing {
                                    if store.preferences.enableHapticFeedback {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    }
                                    isScrubbing = true
                                }

                                let minY = topPadding + thumbHeight / 2
                                let progress = min(1, max(0, (value.location.y - minY) / travel))
                                let targetPos = min(items.count - 1, max(0, Int(round(progress * CGFloat(items.count - 1)))))
                                let chapter = items[targetPos]

                                scrubProgress = progress
                                scrubbingPosition = targetPos
                                scrubbingChapterTitle = chapter.title

                                if lastScrubbedChapterIndex != chapter.index {
                                    lastScrubbedChapterIndex = chapter.index
                                    proxy.scrollTo(chapter.index, anchor: .center)
                                }
                            }
                            .onEnded { _ in
                                isScrubbing = false
                                lastScrubbedChapterIndex = nil
                            }
                    )
            }
        }
    }

    private func syncInitialScrubProgress(items: [ChapterItem]) {
        guard items.count > 1 else {
            scrubProgress = 0
            return
        }
        if let pos = items.firstIndex(where: { $0.index == currentChapterIndex }) {
            scrubProgress = CGFloat(pos) / CGFloat(items.count - 1)
        } else {
            scrubProgress = 0
        }
    }

    private func syncScrubProgressFromVisibleRows(totalCount: Int) {
        guard totalCount > 1, !visibleTracker.positions.isEmpty else { return }
        let minPos = visibleTracker.positions.min() ?? 0
        let maxPos = visibleTracker.positions.max() ?? 0
        let midPos = CGFloat(minPos + maxPos) * 0.5
        let newProgress = min(1, max(0, midPos / CGFloat(totalCount - 1)))
        if abs(newProgress - scrubProgress) > 0.015 {
            scrubProgress = newProgress
        }
    }

    private func bookmarkProgressText(for item: AnnotationItem) -> String? {
        if item.needsRelocation == true { return nil }
        let liveBook = store.books.first(where: { $0.id == book.id }) ?? book
        if let text = item.progressText(for: liveBook) {
            return text
        }
        let total = max(chapters.count, liveBook.totalUnits)
        guard total > 0 else { return nil }
        if let chapterIndex = item.chapterIndex {
            let pct = Int(round(min(1.0, max(0.0, Double(chapterIndex + 1) / Double(total))) * 100.0))
            return "\(pct)%"
        }
        if let pageIndex = item.pageIndex {
            let pct = Int(round(min(1.0, max(0.0, Double(pageIndex + 1) / Double(total))) * 100.0))
            return "\(pct)%"
        }
        return nil
    }

    private func bookmarkList(_ items: [AnnotationItem]) -> some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView("本书暂无书签", systemImage: "bookmark")
                    .foregroundStyle(secondaryTextColor)
            } else {
                List {
                    ForEach(items) { item in
                        let isUnrelocated = item.needsRelocation == true
                        let chapterLabel = (!isUnrelocated && item.chapterTitle?.isEmpty == false) ? item.chapterTitle! : item.locationSummary
                        let snippet = item.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)

                        Button {
                            guard !isUnrelocated else { return }
                            onSelectAnnotation(item)
                            onClose()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                VStack(alignment: .leading, spacing: 4) {
                                    if let note = item.trimmedNote {
                                        Text(note)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(primaryTextColor)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)

                                        if !snippet.isEmpty {
                                            Text(snippet)
                                                .font(.system(size: 13.5, weight: .regular))
                                                .foregroundStyle(secondaryTextColor)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                    } else {
                                        Text(snippet.isEmpty ? chapterLabel : snippet)
                                            .font(.system(size: 15, weight: .regular))
                                            .foregroundStyle(primaryTextColor)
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

                                    if let progress = bookmarkProgressText(for: item) {
                                        Text("· \(progress)")
                                            .monospacedDigit()
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                }
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(secondaryTextColor)
                                .padding(.leading, 10)
                            }
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .opacity(isUnrelocated ? 0.65 : 1.0)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isUnrelocated)
                        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(dividerColor)
                        .contextMenu {
                            Button {
                                editingBookmark = item
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }

                            Divider()

                            Button(role: .destructive) {
                                store.deleteAnnotation(item.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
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
                .scrollContentBackground(.hidden)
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
                        let isUnrelocated = item.needsRelocation == true
                        Button {
                            guard !isUnrelocated else { return }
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
                                        .foregroundStyle(isUnrelocated ? secondaryTextColor : Color.accentColor)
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
                            .opacity(isUnrelocated ? 0.65 : 1.0)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isUnrelocated)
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

private final class VisibleRowTracker {
    var positions: Set<Int> = []
}
