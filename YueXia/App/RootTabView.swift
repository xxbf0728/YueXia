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
    @Environment(\.colorScheme) private var colorScheme
    @Binding var activeTarget: ReaderLaunchTarget?
    @State private var selectedTab: AppTab = .bookshelf
    @State private var selectedBookshelfCategory: BookshelfCategory = .all
    @State private var isCategoryMenuVisible = false
    @State private var highlightedCategory: BookshelfCategory?
    @State private var tabBarAnchorRect: CGRect = .zero
    @State private var menuRowFrames: [BookshelfCategory: CGRect] = [:]
    @State private var hasSyncedInitialCategory = false
    @Namespace private var zoomNamespace
    @Namespace private var menuHighlightNamespace
    @State private var selectionFeedback = UISelectionFeedbackGenerator()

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

    var body: some View {
        TabView(selection: $selectedTab) {
            BookshelfView(
                zoomNamespace: zoomNamespace,
                selectedCategory: bookshelfCategoryBinding
            ) { target in
                activeTarget = target
            }
            .background(
                TabBarLongPressBridge(
                    isBookshelfTabActive: { selectedTab == .bookshelf },
                    onBegan: handleMenuBegan,
                    onChanged: handleMenuChanged,
                    onEnded: handleMenuEnded,
                    onCancelled: handleMenuCancelled
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            )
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
        .overlay {
            bookshelfCategoryMenuOverlay
        }
        .onPreferenceChange(BookshelfMenuRowFramesKey.self) { frames in
            menuRowFrames = frames
        }
        .onAppear {
            guard !hasSyncedInitialCategory else { return }
            hasSyncedInitialCategory = true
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
            .applyZoomTransition(sourceID: target.bookId, in: zoomNamespace)
        }
    }

    @ViewBuilder
    private var bookshelfCategoryMenuOverlay: some View {
        GeometryReader { proxy in
            let overlayFrame = proxy.frame(in: .global)
            let menuWidth: CGFloat = 136
            let rowHeight: CGFloat = 44
            let menuPadding: CGFloat = 6
            let categories = availableCategories
            let menuHeight = CGFloat(categories.count) * rowHeight + menuPadding * 2
            let leadingX = max(
                16,
                min(tabBarAnchorRect.minX - overlayFrame.minX, proxy.size.width - menuWidth - 16)
            )
            let bottomY = tabBarAnchorRect.minY - overlayFrame.minY - 12
            let topY = max(proxy.safeAreaInsets.top + 12, bottomY - menuHeight)

            ZStack(alignment: .topLeading) {
                if isCategoryMenuVisible && tabBarAnchorRect != .zero {
                    VStack(spacing: 0) {
                        ForEach(categories) { category in
                            categoryMenuRow(category)
                        }
                    }
                    .padding(menuPadding)
                    .frame(width: menuWidth)
                    .liquidGlassCard(cornerRadius: 22)
                    .shadow(
                        color: .black.opacity(colorScheme == .light ? 0.12 : 0.30),
                        radius: 18,
                        x: 0,
                        y: 8
                    )
                    .position(x: leadingX + menuWidth / 2, y: topY + menuHeight / 2)
                    .transition(.scale(scale: 0.84, anchor: .bottomLeading).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func categoryMenuRow(_ category: BookshelfCategory) -> some View {
        let isHighlighted = highlightedCategory == category
        let isSelected = selectedBookshelfCategory == category

        return HStack(spacing: 8) {
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .frame(width: 14)
                .opacity(isSelected ? 1 : 0)

            Image(systemName: category.systemImage)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 20)

            Text(category.menuTitle)
                .font(.system(size: 15, weight: isHighlighted ? .semibold : .medium))
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background {
            if isHighlighted {
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.20) : Color.white.opacity(0.62))
                    .overlay(
                        Capsule()
                            .stroke(
                                colorScheme == .dark ? Color.white.opacity(0.22) : Color.black.opacity(0.06),
                                lineWidth: 0.6
                            )
                    )
                    .matchedGeometryEffect(id: "bookshelfMenuHighlight", in: menuHighlightNamespace)
            }
        }
        .background(
            GeometryReader { rowProxy in
                Color.clear.preference(
                    key: BookshelfMenuRowFramesKey.self,
                    value: [category: rowProxy.frame(in: .global)]
                )
            }
        )
    }

    private func handleMenuBegan(anchorRect: CGRect, globalPoint: CGPoint) {
        selectionFeedback.prepare()
        tabBarAnchorRect = anchorRect
        highlightedCategory = selectedBookshelfCategory
        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
            isCategoryMenuVisible = true
        }
    }

    private func handleMenuChanged(globalPoint: CGPoint) {
        let menuMinX = menuRowFrames.values.map(\.minX).min() ?? tabBarAnchorRect.minX
        let menuMaxX = menuRowFrames.values.map(\.maxX).max() ?? (tabBarAnchorRect.minX + 136)

        if globalPoint.x < menuMinX - 60 || globalPoint.x > menuMaxX + 80 {
            if highlightedCategory != nil {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                    highlightedCategory = nil
                }
            }
            return
        }

        if let matched = menuRowFrames.first(where: { $0.value.minY <= globalPoint.y && globalPoint.y <= $0.value.maxY })?.key {
            if highlightedCategory != matched {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                    highlightedCategory = matched
                }
                selectionFeedback.selectionChanged()
            }
        }
    }

    private func handleMenuEnded(globalPoint: CGPoint) {
        if let target = highlightedCategory {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedBookshelfCategory = target
            }
            if store.preferences.lastBookshelfCategory != target {
                store.preferences.lastBookshelfCategory = target
                store.saveDatabase()
            }
        }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            isCategoryMenuVisible = false
        }
        highlightedCategory = nil
    }

    private func handleMenuCancelled() {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            isCategoryMenuVisible = false
        }
        highlightedCategory = nil
    }
}

private struct BookshelfMenuRowFramesKey: PreferenceKey {
    static let defaultValue: [BookshelfCategory: CGRect] = [:]

    static func reduce(value: inout [BookshelfCategory: CGRect], nextValue: () -> [BookshelfCategory: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct TabBarLongPressBridge: UIViewControllerRepresentable {
    let isBookshelfTabActive: () -> Bool
    let onBegan: (CGRect, CGPoint) -> Void
    let onChanged: (CGPoint) -> Void
    let onEnded: (CGPoint) -> Void
    let onCancelled: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isBookshelfTabActive: isBookshelfTabActive,
            onBegan: onBegan,
            onChanged: onChanged,
            onEnded: onEnded,
            onCancelled: onCancelled
        )
    }

    func makeUIViewController(context: Context) -> BridgeViewController {
        let controller = BridgeViewController()
        controller.coordinator = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: BridgeViewController, context: Context) {
        context.coordinator.isBookshelfTabActive = isBookshelfTabActive
        context.coordinator.onBegan = onBegan
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.onCancelled = onCancelled
        context.coordinator.attachIfNeeded(from: uiViewController)
    }

    static func dismantleUIViewController(_ uiViewController: BridgeViewController, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeViewController: UIViewController {
        weak var coordinator: Coordinator?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            coordinator?.attachIfNeeded(from: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            coordinator?.attachIfNeeded(from: self)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isBookshelfTabActive: () -> Bool
        var onBegan: (CGRect, CGPoint) -> Void
        var onChanged: (CGPoint) -> Void
        var onEnded: (CGPoint) -> Void
        var onCancelled: () -> Void

        private weak var attachedTabBar: UITabBar?
        private var longPressRecognizer: UILongPressGestureRecognizer?

        init(
            isBookshelfTabActive: @escaping () -> Bool,
            onBegan: @escaping (CGRect, CGPoint) -> Void,
            onChanged: @escaping (CGPoint) -> Void,
            onEnded: @escaping (CGPoint) -> Void,
            onCancelled: @escaping () -> Void
        ) {
            self.isBookshelfTabActive = isBookshelfTabActive
            self.onBegan = onBegan
            self.onChanged = onChanged
            self.onEnded = onEnded
            self.onCancelled = onCancelled
        }

        func attachIfNeeded(from viewController: UIViewController) {
            guard let tabBar = resolveTabBar(from: viewController) else { return }
            if attachedTabBar === tabBar, longPressRecognizer != nil {
                return
            }

            detach()

            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            recognizer.minimumPressDuration = 0.25
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.allowableMovement = 20
            recognizer.delegate = self
            tabBar.addGestureRecognizer(recognizer)

            attachedTabBar = tabBar
            longPressRecognizer = recognizer
        }

        func detach() {
            if let recognizer = longPressRecognizer, let tabBar = attachedTabBar {
                tabBar.removeGestureRecognizer(recognizer)
            }
            longPressRecognizer = nil
            attachedTabBar = nil
        }

        private func resolveTabBar(from viewController: UIViewController) -> UITabBar? {
            if let tabBar = viewController.tabBarController?.tabBar {
                return tabBar
            }
            var parent = viewController.parent
            while let current = parent {
                if let tbc = current as? UITabBarController {
                    return tbc.tabBar
                }
                parent = current.parent
            }
            return findTabBarController(in: viewController.view.window?.rootViewController)?.tabBar
        }

        private func findTabBarController(in root: UIViewController?) -> UITabBarController? {
            guard let root else { return nil }
            if let tbc = root as? UITabBarController {
                return tbc
            }
            for child in root.children {
                if let found = findTabBarController(in: child) {
                    return found
                }
            }
            if let presented = root.presentedViewController {
                return findTabBarController(in: presented)
            }
            return nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isBookshelfTabActive(),
                  let tabBar = attachedTabBar,
                  !tabBar.isHidden,
                  tabBar.alpha > 0.01,
                  tabBar.bounds.width > 0 else {
                return false
            }
            let pt = gestureRecognizer.location(in: tabBar)
            return pt.y >= 0 && pt.y <= tabBar.bounds.height && pt.x >= 0 && pt.x <= tabBar.bounds.width / 3.0
        }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard let tabBar = attachedTabBar else { return }
            let globalPoint = recognizer.location(in: tabBar.window)
            let tabBarFrameInWindow = tabBar.convert(tabBar.bounds, to: nil)

            switch recognizer.state {
            case .began:
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onBegan(tabBarFrameInWindow, globalPoint)
            case .changed:
                onChanged(globalPoint)
            case .ended:
                onEnded(globalPoint)
            case .cancelled, .failed:
                onCancelled()
            default:
                break
            }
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
