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
    @AppStorage("yuexia.lastNotesTab") private var storedNotesTabRawValue: String = NotesTab.excerpts.rawValue
    @State private var selectedTab: AppTab = .bookshelf
    @State private var selectedBookshelfCategory: BookshelfCategory = .all
    @State private var selectedNotesTab: NotesTab = .excerpts
    @State private var activePressMetrics: TabBarPressMetrics?
    @State private var isTabMenuVisible = false
    @State private var highlightedMenuItem: MenuSelectionItem?
    @State private var menuRowFrames: [MenuSelectionItem: CGRect] = [:]
    @State private var hasSyncedInitialCategory = false
    @Namespace private var zoomNamespace
    @Namespace private var lensNS
    @State private var selectionFeedback = UISelectionFeedbackGenerator()

    private var availableCategories: [BookshelfCategory] {
        BookshelfCategory.availableCategoriesTopToBottom(for: store.books)
    }

    private var activeMenuItems: [MenuSelectionItem] {
        guard let target = activePressMetrics?.target else { return [] }
        switch target {
        case .bookshelf:
            return availableCategories.map { .bookshelf($0) }
        case .notes:
            return NotesTab.menuOrderTopToBottom.map { .notes($0) }
        }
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
        .overlay {
            tabCategoryMenuOverlay
        }
        .onPreferenceChange(TabMenuRowFramesKey.self) { frames in
            menuRowFrames = frames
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
            .applyZoomTransition(sourceID: target.bookId, in: zoomNamespace)
        }
    }

    @ViewBuilder
    private var tabCategoryMenuOverlay: some View {
        GeometryReader { proxy in
            let overlayFrame = proxy.frame(in: .global)
            let menuWidth: CGFloat = 148
            let rowHeight: CGFloat = 46
            let menuPadding: CGFloat = 6
            let items = activeMenuItems
            let menuHeight = CGFloat(items.count) * rowHeight + menuPadding * 2

            ZStack(alignment: .topLeading) {
                if isTabMenuVisible, let metrics = activePressMetrics, !items.isEmpty {
                    let rawCenterX = metrics.targetCenterX - overlayFrame.minX
                    let minCenterX = 12 + menuWidth / 2
                    let maxCenterX = max(minCenterX, proxy.size.width - 12 - menuWidth / 2)
                    let centerX = min(max(rawCenterX, minCenterX), maxCenterX)
                    let bottomY = (metrics.tabBarFrame.minY - overlayFrame.minY) + 2
                    let topY = max(proxy.safeAreaInsets.top + 12, bottomY - menuHeight)
                    let centerY = topY + menuHeight / 2

                    menuContainer(items: items, menuWidth: menuWidth, menuPadding: menuPadding)
                        .position(x: centerX, y: centerY)
                        .transition(.scale(scale: 0.78, anchor: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func menuContainer(items: [MenuSelectionItem], menuWidth: CGFloat, menuPadding: CGFloat) -> some View {
        let content = VStack(spacing: 0) {
            ForEach(items) { item in
                menuRow(item)
            }
        }
        .padding(menuPadding)
        .frame(width: menuWidth)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 8) {
                content
                    .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        } else {
            fallbackMenuContainer(content)
        }
        #else
        fallbackMenuContainer(content)
        #endif
    }

    private func fallbackMenuContainer<Content: View>(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(
                        colorScheme == .dark ? Color.white.opacity(0.24) : Color.white.opacity(0.65),
                        lineWidth: 0.75
                    )
            )
            .shadow(
                color: .black.opacity(colorScheme == .light ? 0.12 : 0.30),
                radius: 18,
                x: 0,
                y: 8
            )
    }

    private func menuRow(_ item: MenuSelectionItem) -> some View {
        let isHighlighted = highlightedMenuItem == item
        let isSelected: Bool = switch item {
        case .bookshelf(let category):
            selectedBookshelfCategory == category
        case .notes(let tab):
            selectedNotesTab == tab
        }

        return HStack(spacing: 8) {
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .frame(width: 14)
                .opacity(isSelected ? 1 : 0)

            Image(systemName: item.systemImage)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 20)

            Text(item.title)
                .font(.system(size: 15, weight: isHighlighted ? .semibold : .medium))
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .foregroundStyle(
            isHighlighted
                ? (colorScheme == .dark ? Color.white : Color.accentColor)
                : Color.primary.opacity(0.68)
        )
        .scaleEffect(isHighlighted ? 1.07 : 1.0)
        .animation(.spring(response: 0.22, dampingFraction: 0.82), value: isHighlighted)
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background {
            if isHighlighted {
                menuLensBackground
                    .matchedGeometryEffect(id: "activeTabLens", in: lensNS)
            }
        }
        .background(
            GeometryReader { rowProxy in
                Color.clear.preference(
                    key: TabMenuRowFramesKey.self,
                    value: [item: rowProxy.frame(in: .global)]
                )
            }
        )
    }

    @ViewBuilder
    private var menuLensBackground: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Capsule()
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.accentColor.opacity(0.08))
                .glassEffect(.regular.interactive(), in: Capsule())
        } else {
            fallbackLensBackground
        }
        #else
        fallbackLensBackground
        #endif
    }

    private var fallbackLensBackground: some View {
        Capsule()
            .fill(colorScheme == .dark ? Color.white.opacity(0.22) : Color.white.opacity(0.66))
            .overlay(
                Capsule()
                    .stroke(
                        colorScheme == .dark ? Color.white.opacity(0.26) : Color.black.opacity(0.06),
                        lineWidth: 0.6
                    )
            )
    }

    private func handleMenuBegan(metrics: TabBarPressMetrics, globalPoint: CGPoint) {
        selectionFeedback.prepare()
        menuRowFrames = [:]
        activePressMetrics = metrics
        switch metrics.target {
        case .bookshelf:
            highlightedMenuItem = .bookshelf(selectedBookshelfCategory)
        case .notes:
            highlightedMenuItem = .notes(selectedNotesTab)
        }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
            isTabMenuVisible = true
        }
    }

    private func handleMenuChanged(globalPoint: CGPoint) {
        let fallbackCenterX = activePressMetrics?.targetCenterX ?? globalPoint.x
        let menuMinX = menuRowFrames.values.map(\.minX).min() ?? (fallbackCenterX - 74)
        let menuMaxX = menuRowFrames.values.map(\.maxX).max() ?? (fallbackCenterX + 74)
        let menuMinY = menuRowFrames.values.map(\.minY).min() ?? 0

        if globalPoint.x < menuMinX - 64 || globalPoint.x > menuMaxX + 64 || globalPoint.y < menuMinY - 48 {
            if highlightedMenuItem != nil {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                    highlightedMenuItem = nil
                }
            }
            return
        }

        if let matched = menuRowFrames.first(where: { $0.value.minY <= globalPoint.y && globalPoint.y <= $0.value.maxY })?.key {
            if highlightedMenuItem != matched {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                    highlightedMenuItem = matched
                }
                selectionFeedback.selectionChanged()
            }
        }
    }

    private func handleMenuEnded(globalPoint: CGPoint) {
        if let target = highlightedMenuItem {
            switch target {
            case .bookshelf(let category):
                selectedTab = .bookshelf
                withAnimation(.easeInOut(duration: 0.18)) {
                    selectedBookshelfCategory = category
                }
                if store.preferences.lastBookshelfCategory != category {
                    store.preferences.lastBookshelfCategory = category
                    store.saveDatabase()
                }
            case .notes(let tab):
                selectedTab = .notes
                withAnimation(.easeInOut(duration: 0.18)) {
                    selectedNotesTab = tab
                }
                if storedNotesTabRawValue != tab.rawValue {
                    storedNotesTabRawValue = tab.rawValue
                }
            }
        }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            isTabMenuVisible = false
        }
        highlightedMenuItem = nil
        menuRowFrames = [:]
    }

    private func handleMenuCancelled() {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            isTabMenuVisible = false
        }
        highlightedMenuItem = nil
        menuRowFrames = [:]
    }
}

private enum LongPressMenuTarget: Equatable {
    case bookshelf
    case notes
}

private struct TabBarPressMetrics: Equatable {
    let target: LongPressMenuTarget
    let tabBarFrame: CGRect
    let targetCenterX: CGFloat
}

private enum MenuSelectionItem: Hashable, Identifiable {
    case bookshelf(BookshelfCategory)
    case notes(NotesTab)

    var id: String {
        switch self {
        case .bookshelf(let category):
            return "bookshelf-\(String(describing: category.id))"
        case .notes(let tab):
            return "notes-\(tab.rawValue)"
        }
    }

    var title: String {
        switch self {
        case .bookshelf(let category):
            return category.menuTitle
        case .notes(let tab):
            return tab.title
        }
    }

    var systemImage: String {
        switch self {
        case .bookshelf(let category):
            return category.systemImage
        case .notes(let tab):
            return tab.systemImage
        }
    }
}

private struct TabMenuRowFramesKey: PreferenceKey {
    static let defaultValue: [MenuSelectionItem: CGRect] = [:]

    static func reduce(value: inout [MenuSelectionItem: CGRect], nextValue: () -> [MenuSelectionItem: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct TabBarLongPressBridge: UIViewControllerRepresentable {
    let onBegan: (TabBarPressMetrics, CGPoint) -> Void
    let onChanged: (CGPoint) -> Void
    let onEnded: (CGPoint) -> Void
    let onCancelled: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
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
        var onBegan: (TabBarPressMetrics, CGPoint) -> Void
        var onChanged: (CGPoint) -> Void
        var onEnded: (CGPoint) -> Void
        var onCancelled: () -> Void

        private weak var attachedTabBar: UITabBar?
        private var longPressRecognizer: UILongPressGestureRecognizer?

        init(
            onBegan: @escaping (TabBarPressMetrics, CGPoint) -> Void,
            onChanged: @escaping (CGPoint) -> Void,
            onEnded: @escaping (CGPoint) -> Void,
            onCancelled: @escaping () -> Void
        ) {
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

        private func collectTabButtonFrames(in tabBar: UITabBar, rawTabBarFrame: CGRect) -> [CGRect] {
            var candidates: [CGRect] = []

            func traverse(_ view: UIView) {
                guard !view.isHidden, view.alpha > 0.01 else { return }
                let typeName = String(describing: type(of: view))
                let isButtonType = (view is UIControl)
                    || typeName.contains("TabBarButton")
                    || typeName.contains("TabButton")
                if view !== tabBar && isButtonType {
                    let frameInWindow = view.convert(view.bounds, to: nil)
                    if frameInWindow.width > 20,
                       frameInWindow.height > 20,
                       frameInWindow.width < rawTabBarFrame.width * 0.6 {
                        candidates.append(frameInWindow)
                    }
                }
                for subview in view.subviews {
                    traverse(subview)
                }
            }

            traverse(tabBar)

            let sorted = candidates.sorted { $0.minX < $1.minX }
            var deduplicated: [CGRect] = []
            for frame in sorted {
                if let last = deduplicated.last, abs(last.midX - frame.midX) < 12 {
                    if frame.width > last.width {
                        deduplicated[deduplicated.count - 1] = frame
                    }
                } else {
                    deduplicated.append(frame)
                }
            }
            return deduplicated
        }

        private func resolvePressMetrics(in tabBar: UITabBar, localPoint: CGPoint) -> TabBarPressMetrics? {
            guard localPoint.y >= 0, localPoint.y <= tabBar.bounds.height else {
                return nil
            }

            let rawTabBarFrame = tabBar.convert(tabBar.bounds, to: nil)
            let globalPoint = tabBar.convert(localPoint, to: nil)
            let buttonFrames = collectTabButtonFrames(in: tabBar, rawTabBarFrame: rawTabBarFrame)

            let effectiveMinY: CGFloat
            if buttonFrames.count == 3 {
                effectiveMinY = max(
                    rawTabBarFrame.minY,
                    (buttonFrames.map(\.minY).min() ?? rawTabBarFrame.minY) - 6
                )
            } else {
                effectiveMinY = rawTabBarFrame.minY
            }

            let effectiveTabBarFrame = CGRect(
                x: rawTabBarFrame.minX,
                y: effectiveMinY,
                width: rawTabBarFrame.width,
                height: max(0, rawTabBarFrame.maxY - effectiveMinY)
            )

            if buttonFrames.count == 3 {
                let boundary01 = (buttonFrames[0].maxX + buttonFrames[1].minX) * 0.5
                let boundary12 = (buttonFrames[1].maxX + buttonFrames[2].minX) * 0.5
                if globalPoint.x <= boundary01 {
                    return TabBarPressMetrics(
                        target: .bookshelf,
                        tabBarFrame: effectiveTabBarFrame,
                        targetCenterX: buttonFrames[0].midX
                    )
                } else if globalPoint.x <= boundary12 {
                    return TabBarPressMetrics(
                        target: .notes,
                        tabBarFrame: effectiveTabBarFrame,
                        targetCenterX: buttonFrames[1].midX
                    )
                } else {
                    return nil
                }
            }

            let third = rawTabBarFrame.width / 3.0
            let relX = globalPoint.x - rawTabBarFrame.minX
            if relX >= 0 && relX < third {
                return TabBarPressMetrics(
                    target: .bookshelf,
                    tabBarFrame: effectiveTabBarFrame,
                    targetCenterX: rawTabBarFrame.minX + rawTabBarFrame.width / 6.0
                )
            } else if relX >= third && relX < third * 2.0 {
                return TabBarPressMetrics(
                    target: .notes,
                    tabBarFrame: effectiveTabBarFrame,
                    targetCenterX: rawTabBarFrame.minX + rawTabBarFrame.width / 2.0
                )
            } else {
                return nil
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let tabBar = attachedTabBar,
                  !tabBar.isHidden,
                  tabBar.alpha > 0.01,
                  tabBar.bounds.width > 0 else {
                return false
            }
            let pt = gestureRecognizer.location(in: tabBar)
            return resolvePressMetrics(in: tabBar, localPoint: pt) != nil
        }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard let tabBar = attachedTabBar else { return }
            let globalPoint = recognizer.location(in: tabBar.window)

            switch recognizer.state {
            case .began:
                let localPoint = recognizer.location(in: tabBar)
                guard let metrics = resolvePressMetrics(in: tabBar, localPoint: localPoint) else { return }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onBegan(metrics, globalPoint)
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
