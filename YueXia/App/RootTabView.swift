import SwiftUI
import UIKit

struct ReaderLaunchTarget: Identifiable, Hashable {
    let id = UUID()
    let bookId: UUID
    var chapterIndex: Int?
    var pageIndex: Int?
    var charOffset: Int?
    var highlightAnnotationId: UUID?
}

enum AppTab: Hashable {
    case bookshelf
    case notes
    case settings
}

struct RootTabView: View {
    @Environment(LibraryStore.self) private var store
    @Binding var activeTarget: ReaderLaunchTarget?
    @AppStorage("yuexia.lastNotesTab") private var storedNotesTabRawValue: String = NotesTab.excerpts.rawValue
    @State private var selectedTab: AppTab = .bookshelf
    @State private var selectedBookshelfCategory: BookshelfCategory = .all
    @State private var selectedNotesTab: NotesTab = .excerpts
    @State private var hasSyncedInitialCategory = false
    @State private var isBookshelfTabBarHidden = false

    private var availableCategories: [BookshelfCategory] {
        BookshelfCategory.availableCategoriesTopToBottom(for: store.books)
    }

    private var bookshelfCategoryBinding: Binding<BookshelfCategory> {
        Binding(
            get: { selectedBookshelfCategory },
            set: { newValue in
                selectedBookshelfCategory = newValue
                if store.preferences.lastBookshelfCategory != newValue {
                    store.preferences.lastBookshelfCategory = newValue
                    store.saveDatabase()
                }
            }
        )
    }

    private var notesTabBinding: Binding<NotesTab> {
        Binding(
            get: { selectedNotesTab },
            set: { newValue in
                selectedNotesTab = newValue
                if storedNotesTabRawValue != newValue.rawValue {
                    storedNotesTabRawValue = newValue.rawValue
                }
            }
        )
    }

    private var tabSelectionBinding: Binding<AppTab> {
        Binding(
            get: { selectedTab },
            set: { newTab in
                if newTab == selectedTab {
                    if newTab == .bookshelf {
                        cycleBookshelfCategory()
                    } else if newTab == .notes {
                        toggleNotesCategory()
                    }
                } else {
                    selectedTab = newTab
                }
            }
        )
    }

    var body: some View {
        TabView(selection: tabSelectionBinding) {
            BookshelfView(
                selectedCategory: bookshelfCategoryBinding,
                isTabBarHidden: $isBookshelfTabBarHidden
            ) { target in
                activeTarget = target
            }
            .toolbar(isBookshelfTabBarHidden ? .hidden : .automatic, for: .tabBar)
            .tabItem {
                Label("书架", systemImage: "books.vertical")
            }
            .tag(AppTab.bookshelf)

            NotesCenterView(selectedTab: notesTabBinding) { target in
                activeTarget = target
            }
            .tabItem {
                Label("笔记", systemImage: "bookmark")
            }
            .tag(AppTab.notes)

            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
        .tint(Color.accentColor)
        .applyTabBarMinimizeBehavior()
        .overlay(alignment: .bottom) {
            compressionStatusPill
        }
        .onAppear {
            guard !hasSyncedInitialCategory else { return }
            hasSyncedInitialCategory = true
            selectedNotesTab = NotesTab(rawValue: storedNotesTabRawValue) ?? .excerpts
            let saved = store.preferences.lastBookshelfCategory
            if availableCategories.contains(saved) {
                selectedBookshelfCategory = saved
            } else {
                selectedBookshelfCategory = .all
                if saved != .all {
                    store.preferences.lastBookshelfCategory = .all
                    store.saveDatabase()
                }
            }
        }
        .onChange(of: store.books) { _, _ in
            if selectedBookshelfCategory != .all && !availableCategories.contains(selectedBookshelfCategory) {
                selectedBookshelfCategory = .all
                if store.preferences.lastBookshelfCategory != .all {
                    store.preferences.lastBookshelfCategory = .all
                    store.saveDatabase()
                }
            }
        }
        .fullScreenCover(item: $activeTarget) { target in
            ReaderDestinationRouter(target: target) { nextTarget in
                activeTarget = nextTarget
            } onClose: {
                activeTarget = nil
            }
            .environment(store)
        }
    }

    private func cycleBookshelfCategory() {
        let baseOrder: [BookshelfCategory] = [.all, .novel, .comic, .pdf]
        let availableSet = Set(availableCategories)
        let order = baseOrder.filter { availableSet.contains($0) }
        guard order.count > 1 else { return }
        let currentIdx = order.firstIndex(of: selectedBookshelfCategory) ?? 0
        let nextCategory = order[(currentIdx + 1) % order.count]
        bookshelfCategoryBinding.wrappedValue = nextCategory
        if store.preferences.enableHapticFeedback {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func toggleNotesCategory() {
        let nextTab: NotesTab = (selectedNotesTab == .excerpts) ? .bookmarks : .excerpts
        notesTabBinding.wrappedValue = nextTab
        if store.preferences.enableHapticFeedback {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    @ViewBuilder
    private var compressionStatusPill: some View {
        let showPill = activeTarget == nil
            && store.activeReadingBookID == nil
            && (store.isCompressingComics || store.compressionFinishedBanner != nil)

        Group {
            if showPill {
                HStack(spacing: 6) {
                    if store.isCompressingComics {
                        ProgressView()
                            .controlSize(.mini)
                        Text("优化漫画 \(store.compressionCompletedCount)/\(store.compressionTotalCount) · 已省 \(ComicCompressionService.formatMB(store.compressionSavedBytes))")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    } else if let banner = store.compressionFinishedBanner {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.green)
                        Text(banner)
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.6)
                )
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .padding(.bottom, 62)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.25), value: showPill)
        .animation(.easeInOut(duration: 0.2), value: store.isCompressingComics)
    }
}

private extension View {
    @ViewBuilder
    func applyTabBarMinimizeBehavior() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

private struct ReaderDestinationRouter: View {
    @Environment(LibraryStore.self) private var store
    let target: ReaderLaunchTarget
    let onSwitchTarget: (ReaderLaunchTarget) -> Void
    let onClose: () -> Void

    var body: some View {
        if let book = store.books.first(where: { $0.id == target.bookId }) {
            if book.isComicExperience {
                ComicReaderView(
                    book: book,
                    initialPageIndex: target.pageIndex,
                    focusAnnotationId: target.highlightAnnotationId,
                    onOpenNextVolume: { nextBook in
                        onSwitchTarget(ReaderLaunchTarget(bookId: nextBook.id))
                    },
                    onClose: onClose
                )
            } else if book.format == .pdf {
                PDFDocumentReaderView(
                    book: book,
                    initialPageIndex: target.pageIndex,
                    onSwitchToComicMode: {
                        var updated = book
                        updated.pdfMode = .comic
                        store.updateBook(updated)
                        onSwitchTarget(ReaderLaunchTarget(bookId: book.id, pageIndex: updated.currentPageIndex))
                    },
                    onClose: onClose
                )
            } else {
                NovelReaderView(
                    book: book,
                    initialChapterIndex: target.chapterIndex,
                    initialCharOffset: target.charOffset,
                    focusAnnotationId: target.highlightAnnotationId,
                    onClose: onClose
                )
            }
        } else {
            ContentUnavailableView {
                Label("未找到书籍", systemImage: "book.closed")
            } description: {
                Text("该文件可能已被移除。")
            } actions: {
                Button("返回书架", action: onClose)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
