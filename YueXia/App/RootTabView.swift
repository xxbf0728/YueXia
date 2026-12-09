import SwiftUI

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
    @State private var selectedTab: AppTab = .bookshelf
    @Namespace private var zoomNamespace

    var body: some View {
        TabView(selection: $selectedTab) {
            BookshelfView(zoomNamespace: zoomNamespace) { target in
                activeTarget = target
            }
            .tabItem {
                Label("书架", systemImage: "books.vertical")
            }
            .tag(AppTab.bookshelf)

            NotesCenterView { target in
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
        .fullScreenCover(item: $activeTarget) { target in
            ReaderDestinationRouter(target: target) { nextTarget in
                activeTarget = nextTarget
            } onClose: {
                activeTarget = nil
            }
            .environment(store)
            .applyZoomTransition(sourceID: target.bookId, in: zoomNamespace)
        }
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

    @ViewBuilder
    func applyZoomTransition(sourceID: UUID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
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
                    onSwitchToPDFDocument: book.format == .pdf ? {
                        var updated = book
                        updated.pdfMode = .document
                        store.updateBook(updated)
                        onSwitchTarget(ReaderLaunchTarget(bookId: book.id, pageIndex: updated.currentPageIndex))
                    } : nil,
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
