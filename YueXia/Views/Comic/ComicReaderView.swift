import SwiftUI
import UIKit
import Combine

struct ComicReaderView: View {
    @Environment(LibraryStore.self) private var store

    let book: BookItem
    let initialPageIndex: Int?
    let focusAnnotationId: UUID?
    let onSwitchToPDFDocument: (() -> Void)?
    let onOpenNextVolume: (BookItem) -> Void
    let onClose: () -> Void

    @State private var engine: ComicImageEngine?
    @State private var virtualPages: [VirtualComicPage] = []
    @State private var currentVirtualIndex: Int = 0
    @State private var loadedImages: [String: UIImage] = [:]
    @State private var loadError: String?

    @State private var direction: ComicReadingDirection = .rightToLeft
    @State private var fitMode: ComicFitMode = .fitScreen
    @State private var autoCrop: Bool = false
    @State private var splitDoublePage: Bool = false

    @State private var showControls = false
    @State private var isThumbGridExpanded = false
    @State private var isAnnotationMode = false
    @State private var showAnnotationsLayer = true
    @State private var loupeState: (image: UIImage, normalized: CGPoint, screen: CGPoint)?

    @State private var editingAnnotation: AnnotationItem?
    @State private var showingConfigSheet = false
    @State private var showingReaderSettingsSheet = false
    @State private var showingAnnotationsDrawer = false
    @State private var bookForMetadata: BookItem?

    @State private var elapsedSeconds: Int = 0
    @State private var currentIsPortrait: Bool = true
    private let readingTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var currentVirtualPage: VirtualComicPage? {
        guard currentVirtualIndex >= 0 && currentVirtualIndex < virtualPages.count else { return nil }
        return virtualPages[currentVirtualIndex]
    }

    private var nextVolume: BookItem? {
        store.nextVolume(after: book)
    }

    private var isLastPage: Bool {
        !virtualPages.isEmpty && currentVirtualIndex >= virtualPages.count - 1
    }

    private var formattedTimer: String {
        let m = elapsedSeconds / 60
        let s = elapsedSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    var body: some View {
        GeometryReader { geo in
            let isPortrait = geo.size.height >= geo.size.width

            ZStack {
                ColorHexHelper.color(from: store.preferences.comicBackgroundHex)
                    .ignoresSafeArea()

                if let loadError {
                    ContentUnavailableView {
                        Label("无法打开漫画", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("返回", action: onClose)
                            .buttonStyle(.borderedProminent)
                    }
                } else if virtualPages.isEmpty {
                    ProgressView("正在解析漫画页面...")
                        .tint(.white)
                        .foregroundStyle(.white)
                } else {
                    comicCanvas(size: geo.size)

                    if let loupeState {
                        ComicLoupeView(
                            image: loupeState.image,
                            normalizedPoint: loupeState.normalized,
                            screenPoint: loupeState.screen,
                            containerSize: geo.size,
                            magnification: CGFloat(store.preferences.comicLoupeMagnification)
                        )

                        loupeMagnificationBar
                    }

                    if isAnnotationMode {
                        VStack {
                            Text("标注模式：轻点画面打点 · 拖动拉框注释")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .liquidGlassCapsule(interactive: false)
                                .padding(.top, showControls ? 58 : 14)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }

                    if isLastPage, let nextVolume, !showControls, loupeState == nil {
                        VStack {
                            Spacer()
                            Button {
                                onOpenNextVolume(nextVolume)
                            } label: {
                                Label("继续阅读下一话：\(nextVolume.title)", systemImage: "arrow.right.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 11)
                                    .background(Color.accentColor, in: Capsule())
                                    .foregroundStyle(.white)
                                    .shadow(radius: 8)
                            }
                            .padding(.bottom, 34)
                        }
                    }

                    if showControls && loupeState == nil && !showingConfigSheet {
                        panelsControlsOverlay(containerHeight: geo.size.height)
                    }
                }
            }
            .onChange(of: isPortrait) { _, newPortrait in
                currentIsPortrait = newPortrait
                Task {
                    await rebuildVirtualPages(isPortrait: newPortrait)
                }
            }
            .task {
                currentIsPortrait = isPortrait
                await initializeReader(isPortrait: isPortrait)
            }
        }
        .statusBarHidden(!showControls)
        .onReceive(readingTimer) { _ in
            elapsedSeconds += 1
        }
        .onAppear {
            if store.preferences.keepScreenAwakeWhileReading {
                UIApplication.shared.isIdleTimerDisabled = true
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            engine?.clearCaches()
        }
        .sheet(isPresented: $showingConfigSheet) {
            panelsConfigSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
                .presentationBackgroundInteraction(.enabled)
        }
        .sheet(isPresented: $showingReaderSettingsSheet) {
            panelsReaderSettingsSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $editingAnnotation) { item in
            AnnotationEditorSheet(annotation: item)
        }
        .sheet(isPresented: $showingAnnotationsDrawer) {
            comicAnnotationsSheet
        }
        .sheet(item: $bookForMetadata) { b in
            BookMetadataEditorSheet(book: b)
        }
    }

    // MARK: - Canvas

    @ViewBuilder
    private func comicCanvas(size: CGSize) -> some View {
        if direction == .verticalWebtoon {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(virtualPages) { vPage in
                            ComicWebtoonPageCell(
                                vPage: vPage,
                                image: loadedImages[vPage.id],
                                annotations: annotationsForPhysicalPage(vPage.physicalPageIndex),
                                showAnnotations: showAnnotationsLayer,
                                isAnnotationMode: isAnnotationMode,
                                onAppear: {
                                    ensureImageLoaded(for: vPage)
                                    currentVirtualIndex = vPage.index
                                    saveComicProgress(virtualIndex: vPage.index)
                                },
                                onTapCenter: { toggleControls() },
                                onLoupeChanged: { info in
                                    if let info, let img = loadedImages[vPage.id] {
                                        loupeState = (img, info.0, info.1)
                                    } else {
                                        loupeState = nil
                                    }
                                },
                                onCreatePin: { pt in
                                    createComicPin(at: pt, physicalPage: vPage.physicalPageIndex)
                                },
                                onCreateBox: { rect in
                                    createComicBox(rect: rect, physicalPage: vPage.physicalPageIndex)
                                },
                                onTapAnnotation: { ann in
                                    editingAnnotation = ann
                                }
                            )
                            .id(vPage.index)
                        }
                    }
                }
                .onAppear {
                    proxy.scrollTo(currentVirtualIndex, anchor: .top)
                }
            }
        } else {
            let pagesToDisplay = (direction == .rightToLeft) ? Array(virtualPages.reversed()) : virtualPages
            let selectedTagId = currentVirtualPage?.id ?? ""

            TabView(selection: Binding(
                get: { selectedTagId },
                set: { newId in
                    if let target = virtualPages.first(where: { $0.id == newId }) {
                        selectVirtualPage(target.index)
                    }
                }
            )) {
                ForEach(pagesToDisplay) { vPage in
                    Group {
                        if let img = loadedImages[vPage.id] {
                            ZoomableComicPageView(
                                image: img,
                                fitMode: fitMode,
                                tapZonesEnabled: store.preferences.comicTapZonesEnabled,
                                isAnnotationMode: isAnnotationMode,
                                annotations: annotationsForPhysicalPage(vPage.physicalPageIndex),
                                showAnnotations: showAnnotationsLayer,
                                onTapLeftEdge: {
                                    if direction == .rightToLeft { goNextPage() } else { goPreviousPage() }
                                },
                                onTapRightEdge: {
                                    if direction == .rightToLeft { goPreviousPage() } else { goNextPage() }
                                },
                                onTapCenter: { toggleControls() },
                                onLoupeChanged: { info in
                                    if let info {
                                        loupeState = (img, info.0, info.1)
                                    } else {
                                        loupeState = nil
                                    }
                                },
                                onCreatePin: { pt in
                                    createComicPin(at: pt, physicalPage: vPage.physicalPageIndex)
                                },
                                onCreateBox: { rect in
                                    createComicBox(rect: rect, physicalPage: vPage.physicalPageIndex)
                                },
                                onTapAnnotation: { ann in
                                    editingAnnotation = ann
                                }
                            )
                        } else {
                            ZStack {
                                Color.clear
                                ProgressView().tint(.white)
                            }
                            .onTapGesture { toggleControls() }
                        }
                    }
                    .tag(vPage.id)
                    .task {
                        ensureImageLoaded(for: vPage)
                    }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }

    // MARK: - Live Loupe Magnification Bar

    private var loupeMagnificationBar: some View {
        VStack {
            Spacer()
            VStack(spacing: 8) {
                HStack {
                    Text("放大镜倍率")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f×", store.preferences.comicLoupeMagnification))
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                }

                HStack(spacing: 8) {
                    ForEach([1.5, 2.5, 3.5, 5.0], id: \.self) { preset in
                        let isSelected = abs(store.preferences.comicLoupeMagnification - preset) < 0.15
                        Button {
                            store.preferences.comicLoupeMagnification = preset
                            store.saveDatabase()
                        } label: {
                            Text(preset == 5.0 ? "5×" : String(format: "%.1f×", preset))
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .foregroundStyle(isSelected ? Color.accentColor : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Slider(
                    value: Binding(
                        get: { store.preferences.comicLoupeMagnification },
                        set: { val in
                            store.preferences.comicLoupeMagnification = val
                            store.saveDatabase()
                        }
                    ),
                    in: 1.5...5.0,
                    step: 0.1
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .liquidGlassCard(cornerRadius: 26)
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - Panels-Style Controls Overlay

    private func panelsControlsOverlay(containerHeight: CGFloat) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { toggleControls() }

            VStack(spacing: 0) {
                panelsTopBar
                Spacer()
                PanelsThumbnailDock(
                    engine: engine,
                    virtualPages: virtualPages,
                    currentVirtualIndex: currentVirtualIndex,
                    isExpanded: $isThumbGridExpanded,
                    formattedTimer: formattedTimer,
                    showReadingTimer: store.preferences.showComicReadingTimer,
                    containerHeight: containerHeight,
                    onSelectVirtualPage: { idx in
                        selectVirtualPage(idx)
                    }
                )
            }
        }
        .environment(\.colorScheme, .dark)
        .transition(.opacity)
    }

    private var panelsTopBar: some View {
        LiquidGlassGroup {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .liquidGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 6)

                Button {
                    bookForMetadata = store.books.first(where: { $0.id == book.id }) ?? book
                } label: {
                    HStack(spacing: 6) {
                        Text(book.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Image(systemName: "chevron.down.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 6)

                Menu {
                    Section(direction.shortTitle) {
                        Button {
                            showingConfigSheet = true
                        } label: {
                            Label("配置阅读器", systemImage: "slider.horizontal.3")
                        }

                        Button {
                            cycleReadingDirection()
                        } label: {
                            Label("快速切换方向", systemImage: "arrow.left.arrow.right")
                        }
                    }

                    Section {
                        Button {
                            isAnnotationMode.toggle()
                        } label: {
                            Label(
                                isAnnotationMode ? "退出标注模式" : "标注模式",
                                systemImage: isAnnotationMode ? "mappin.and.ellipse.circle.fill" : "mappin.and.ellipse"
                            )
                        }

                        Button {
                            showAnnotationsLayer.toggle()
                            store.preferences.showComicAnnotations = showAnnotationsLayer
                            store.saveDatabase()
                        } label: {
                            Label(
                                showAnnotationsLayer ? "隐藏现有标注" : "显示标注",
                                systemImage: showAnnotationsLayer ? "eye.slash" : "eye"
                            )
                        }

                        Button {
                            createPageNote()
                        } label: {
                            Label("记当前页笔记", systemImage: "note.text.badge.plus")
                        }

                        Button {
                            showingAnnotationsDrawer = true
                        } label: {
                            Label("本漫标注列表", systemImage: "list.bullet.rectangle")
                        }
                    }

                    if let onSwitchToPDFDocument {
                        Section {
                            Button(action: onSwitchToPDFDocument) {
                                Label("切换文档模式", systemImage: "doc.text")
                            }
                        }
                    }

                    Section {
                        Button {
                            showingReaderSettingsSheet = true
                        } label: {
                            Label("阅读器设置", systemImage: "gearshape")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .liquidGlassCircle(interactive: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .background(
            LinearGradient(
                colors: [.black.opacity(0.85), .black.opacity(0.45), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    // MARK: - Panels Half-Screen Configure Reader Sheet (No Progress Bar; Compact Switches)

    private var panelsConfigSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 0) {
                        HStack {
                            Text("阅读方向")
                            Spacer()
                            Picker("阅读方向", selection: Binding(
                                get: { direction },
                                set: { newDir in
                                    direction = newDir
                                    persistBookComicPrefs()
                                    Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
                                }
                            )) {
                                Label("日漫 右→左", systemImage: "arrow.left.to.line").tag(ComicReadingDirection.rightToLeft)
                                Label("美漫 左→右", systemImage: "arrow.right.to.line").tag(ComicReadingDirection.leftToRight)
                                Label("条漫 上下", systemImage: "arrow.up.and.down").tag(ComicReadingDirection.verticalWebtoon)
                            }
                            .pickerStyle(.menu)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        Divider().padding(.leading, 16)

                        HStack {
                            Text("画面适配")
                            Spacer()
                            Picker("画面适配", selection: Binding(
                                get: { fitMode },
                                set: { newFit in
                                    fitMode = newFit
                                    persistBookComicPrefs()
                                }
                            )) {
                                Label("适屏", systemImage: "rectangle.arrowtriangle.2.inward").tag(ComicFitMode.fitScreen)
                                Label("适宽", systemImage: "arrow.left.and.right").tag(ComicFitMode.fitWidth)
                                Label("适高", systemImage: "arrow.up.and.down").tag(ComicFitMode.fitHeight)
                            }
                            .pickerStyle(.menu)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        Divider().padding(.leading, 16)

                        HStack {
                            Text("背景颜色")
                            Spacer()
                            Picker("背景颜色", selection: Binding(
                                get: { store.preferences.comicBackgroundHex },
                                set: { hex in
                                    store.preferences.comicBackgroundHex = hex
                                    store.saveDatabase()
                                }
                            )) {
                                Label("黑色", systemImage: "circle.fill").tag("#000000")
                                Label("深灰", systemImage: "circle.lefthalf.filled").tag("#1C1D22")
                                Label("白色", systemImage: "circle").tag("#F5F5F5")
                            }
                            .pickerStyle(.menu)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    // Compact Side-by-Side Toggles: 切白边 | 双页拆分
                    HStack(spacing: 10) {
                        HStack {
                            Text("切白边")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { autoCrop },
                                set: { newVal in
                                    autoCrop = newVal
                                    loadedImages.removeAll()
                                    persistBookComicPrefs()
                                    if let cur = currentVirtualPage { ensureImageLoaded(for: cur) }
                                }
                            ))
                            .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                        HStack {
                            Text("双页拆分")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { splitDoublePage },
                                set: { newVal in
                                    splitDoublePage = newVal
                                    persistBookComicPrefs()
                                    Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
                                }
                            ))
                            .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("配置阅读器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        showingConfigSheet = false
                    } label: {
                        Image(systemName: "xmark")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        showingConfigSheet = false
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .tint(Color.accentColor)
                }
            }
        }
    }

    // MARK: - Panels Reader Settings Sheet

    private var panelsReaderSettingsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("阅读时保持屏幕开启", isOn: Binding(
                        get: { store.preferences.keepScreenAwakeWhileReading },
                        set: { newVal in
                            store.preferences.keepScreenAwakeWhileReading = newVal
                            UIApplication.shared.isIdleTimerDisabled = newVal
                            store.saveDatabase()
                        }
                    ))

                    Toggle("显示阅读时间", isOn: Binding(
                        get: { store.preferences.showComicReadingTimer },
                        set: { newVal in
                            store.preferences.showComicReadingTimer = newVal
                            store.saveDatabase()
                        }
                    ))

                    Toggle("点击左右边缘翻页", isOn: Binding(
                        get: { store.preferences.comicTapZonesEnabled },
                        set: { newVal in
                            store.preferences.comicTapZonesEnabled = newVal
                            store.saveDatabase()
                        }
                    ))
                }

                Section("放大镜") {
                    LabeledContent("默认倍率", value: String(format: "%.1f×", store.preferences.comicLoupeMagnification))
                    Slider(
                        value: Binding(
                            get: { store.preferences.comicLoupeMagnification },
                            set: { val in
                                store.preferences.comicLoupeMagnification = val
                                store.saveDatabase()
                            }
                        ),
                        in: 1.5...5.0,
                        step: 0.1
                    )
                }
            }
            .navigationTitle("阅读器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        showingReaderSettingsSheet = false
                    } label: {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }

    // MARK: - Annotations Drawer

    private var comicAnnotationsSheet: some View {
        NavigationStack {
            let list = store.annotations(for: book.id)
            Group {
                if list.isEmpty {
                    ContentUnavailableView("暂无漫画标注", systemImage: "mappin.and.ellipse")
                } else {
                    List(list) { item in
                        Button {
                            if let phys = item.pageIndex,
                               let vIdx = virtualPages.firstIndex(where: { $0.physicalPageIndex == phys }) {
                                selectVirtualPage(vIdx)
                            }
                            showingAnnotationsDrawer = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Circle().fill(item.color.swiftUIColor).frame(width: 8, height: 8)
                                    Text("\(item.kind.title) · \(item.locationSummary)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                                if !item.note.isEmpty {
                                    Text(item.note)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("漫画标注 (\(list.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showingAnnotationsDrawer = false }
                }
            }
        }
    }

    // MARK: - Engine & State Helpers

    private func cycleReadingDirection() {
        let all = ComicReadingDirection.allCases
        if let idx = all.firstIndex(of: direction) {
            direction = all[(idx + 1) % all.count]
            persistBookComicPrefs()
            Task { await rebuildVirtualPages(isPortrait: currentIsPortrait) }
        }
    }

    private func initializeReader(isPortrait: Bool) async {
        direction = book.comicDirection ?? store.preferences.defaultComicDirection
        fitMode = book.comicFitMode ?? store.preferences.defaultComicFitMode
        autoCrop = book.comicAutoCrop ?? store.preferences.comicAutoCropMargins
        splitDoublePage = book.comicSplitDoublePage ?? store.preferences.comicSplitDoublePageInPortrait
        showAnnotationsLayer = store.preferences.showComicAnnotations

        do {
            let created = try ComicImageEngine(book: book, fileURL: store.fileURL(for: book))
            self.engine = created
            await rebuildVirtualPages(isPortrait: isPortrait)

            let targetPhysical = initialPageIndex ?? book.currentPageIndex
            if let vIdx = virtualPages.firstIndex(where: { $0.physicalPageIndex == targetPhysical }) {
                selectVirtualPage(vIdx)
            } else if !virtualPages.isEmpty {
                selectVirtualPage(0)
            }

            if let focusAnnotationId,
               let targetAnn = store.annotations(for: book.id).first(where: { $0.id == focusAnnotationId }),
               let phys = targetAnn.pageIndex,
               let vIdx = virtualPages.firstIndex(where: { $0.physicalPageIndex == phys }) {
                selectVirtualPage(vIdx)
            }
        } catch {
            self.loadError = error.localizedDescription
        }
    }

    private func rebuildVirtualPages(isPortrait: Bool) async {
        guard let engine else { return }
        let prevPhysical = currentVirtualPage?.physicalPageIndex ?? book.currentPageIndex
        let pages = await engine.buildVirtualPages(
            splitDoublePages: splitDoublePage,
            direction: direction,
            isPortrait: isPortrait
        )
        self.virtualPages = pages
        if let match = pages.firstIndex(where: { $0.physicalPageIndex == prevPhysical }) {
            currentVirtualIndex = match
        } else {
            currentVirtualIndex = 0
        }
        if let cur = currentVirtualPage {
            ensureImageLoaded(for: cur)
        }
    }

    private func selectVirtualPage(_ index: Int) {
        guard !virtualPages.isEmpty else { return }
        let clamped = max(0, min(index, virtualPages.count - 1))
        currentVirtualIndex = clamped
        let vPage = virtualPages[clamped]
        ensureImageLoaded(for: vPage)
        engine?.prefetchAround(virtualIndex: clamped, in: virtualPages, autoCrop: autoCrop)
        saveComicProgress(virtualIndex: clamped)
    }

    private func ensureImageLoaded(for vPage: VirtualComicPage) {
        guard loadedImages[vPage.id] == nil, let engine else { return }
        Task {
            if let img = await engine.loadImage(for: vPage, autoCrop: autoCrop) {
                await MainActor.run {
                    loadedImages[vPage.id] = img
                }
            }
        }
    }

    private func saveComicProgress(virtualIndex: Int) {
        guard let engine, virtualIndex < virtualPages.count else { return }
        let phys = virtualPages[virtualIndex].physicalPageIndex
        let total = max(1, virtualPages.count)
        let pct = Double(virtualIndex + 1) / Double(total)
        store.updateProgress(
            bookId: book.id,
            progress: pct,
            pageIndex: phys,
            totalUnits: engine.physicalPageCount
        )
    }

    private func persistBookComicPrefs() {
        var updated = store.books.first(where: { $0.id == book.id }) ?? book
        updated.comicDirection = direction
        updated.comicFitMode = fitMode
        updated.comicAutoCrop = autoCrop
        updated.comicSplitDoublePage = splitDoublePage
        store.updateBook(updated)
    }

    private func goNextPage() {
        if currentVirtualIndex + 1 < virtualPages.count {
            selectVirtualPage(currentVirtualIndex + 1)
        }
    }

    private func goPreviousPage() {
        if currentVirtualIndex > 0 {
            selectVirtualPage(currentVirtualIndex - 1)
        }
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
            if !showControls {
                isThumbGridExpanded = false
            }
        }
    }

    private func annotationsForPhysicalPage(_ physicalPage: Int) -> [AnnotationItem] {
        store.annotations(for: book.id).filter {
            $0.pageIndex == physicalPage && ($0.kind == .comicPin || $0.kind == .comicBox)
        }
    }

    private func createComicPin(at normalizedPoint: CGPoint, physicalPage: Int) {
        let item = AnnotationItem(
            bookId: book.id,
            kind: .comicPin,
            color: .rose,
            pageIndex: physicalPage,
            normalizedX: Double(normalizedPoint.x),
            normalizedY: Double(normalizedPoint.y)
        )
        editingAnnotation = item
    }

    private func createComicBox(rect: NormalizedRect, physicalPage: Int) {
        let item = AnnotationItem(
            bookId: book.id,
            kind: .comicBox,
            color: .amber,
            pageIndex: physicalPage,
            normalizedRect: rect
        )
        editingAnnotation = item
    }

    private func createPageNote() {
        let phys = currentVirtualPage?.physicalPageIndex ?? 0
        let item = AnnotationItem(
            bookId: book.id,
            kind: .comicPageNote,
            color: .sky,
            pageIndex: phys
        )
        editingAnnotation = item
    }
}

private struct ComicWebtoonPageCell: View {
    let vPage: VirtualComicPage
    let image: UIImage?
    let annotations: [AnnotationItem]
    let showAnnotations: Bool
    let isAnnotationMode: Bool
    let onAppear: () -> Void
    let onTapCenter: () -> Void
    let onLoupeChanged: ((CGPoint, CGPoint)?) -> Void
    let onCreatePin: (CGPoint) -> Void
    let onCreateBox: (NormalizedRect) -> Void
    let onTapAnnotation: (AnnotationItem) -> Void

    var body: some View {
        Group {
            if let image {
                let aspect = image.size.width / max(1, image.size.height)
                GeometryReader { geo in
                    let displayRect = CGRect(origin: .zero, size: geo.size)
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)

                        if !isAnnotationMode {
                            WebtoonTouchOverlay(
                                onTapCenter: onTapCenter,
                                onLoupeChanged: onLoupeChanged
                            )
                        }

                        if showAnnotations || isAnnotationMode {
                            ComicAnnotationOverlay(
                                annotations: showAnnotations ? annotations : [],
                                imageDisplayRect: displayRect,
                                isAnnotationMode: isAnnotationMode,
                                activeColor: .rose,
                                onCreatePin: onCreatePin,
                                onCreateBox: onCreateBox,
                                onTapAnnotation: onTapAnnotation
                            )
                        }
                    }
                }
                .aspectRatio(aspect, contentMode: .fit)
            } else {
                Rectangle()
                    .fill(Color.clear)
                    .frame(height: 460)
                    .overlay(ProgressView().tint(.white))
            }
        }
        .onAppear(perform: onAppear)
    }
}

/// UIKit gesture overlay for Webtoon mode so ScrollView vertical scrolling is never blocked
/// by SwiftUI DragGesture(minimumDistance: 0), while supporting 40%x44% tap zone and long-press loupe.
private struct WebtoonTouchOverlay: UIViewRepresentable {
    let onTapCenter: () -> Void
    let onLoupeChanged: ((CGPoint, CGPoint)?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.32
        longPress.cancelsTouchesInView = false
        longPress.delegate = context.coordinator
        view.addGestureRecognizer(longPress)

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: WebtoonTouchOverlay

        init(parent: WebtoonTouchOverlay) {
            self.parent = parent
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            let screenBounds = view.window?.bounds ?? view.bounds
            let ptInWindow = gesture.location(in: view.window)
            let nx = ptInWindow.x / max(1, screenBounds.width)
            let ny = ptInWindow.y / max(1, screenBounds.height)
            if nx >= 0.30 && nx <= 0.70 && ny >= 0.28 && ny <= 0.72 {
                parent.onTapCenter()
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began, .changed:
                let pt = gesture.location(in: view)
                let ptInWin = gesture.location(in: view.window)
                let nx = max(0, min(1, pt.x / max(1, view.bounds.width)))
                let ny = max(0, min(1, pt.y / max(1, view.bounds.height)))
                parent.onLoupeChanged((CGPoint(x: nx, y: ny), ptInWin))
            default:
                parent.onLoupeChanged(nil)
            }
        }
    }
}
