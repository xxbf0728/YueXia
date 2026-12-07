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
                Task {
                    await rebuildVirtualPages(isPortrait: newPortrait)
                }
            }
            .task {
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
        VStack(spacing: 0) {
            panelsTopBar
            Spacer()
            panelsBottomDock(containerHeight: containerHeight)
        }
        .transition(.opacity)
    }

    private var panelsTopBar: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .liquidGlassCircle(interactive: true)
            }

            Spacer(minLength: 6)

            Button {
                bookForMetadata = store.books.first(where: { $0.id == book.id }) ?? book
            } label: {
                HStack(spacing: 6) {
                    Text(book.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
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
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .liquidGlassCircle(interactive: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private func panelsBottomDock(containerHeight: CGFloat) -> some View {
        let physicalCount = max(1, engine?.physicalPageCount ?? virtualPages.count)
        let currentPhys = currentVirtualPage?.physicalPageIndex ?? 0

        return VStack(spacing: 8) {
            // Grabber Handle (Tap or Drag up/down to expand 3-Column Grid)
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                    isThumbGridExpanded.toggle()
                }
            } label: {
                Capsule()
                    .fill(Color.white.opacity(0.42))
                    .frame(width: 42, height: 4.5)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .gesture(
                DragGesture(minimumDistance: 16)
                    .onEnded { val in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                            if val.translation.height < -24 {
                                isThumbGridExpanded = true
                            } else if val.translation.height > 24 {
                                isThumbGridExpanded = false
                            }
                        }
                    }
            )

            if let engine, engine.physicalPageCount > 0 {
                if isThumbGridExpanded {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(
                                columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
                                spacing: 14
                            ) {
                                ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                                    let isCurrent = currentPhys == physIdx
                                    Button {
                                        if let targetIdx = virtualPages.firstIndex(where: { $0.physicalPageIndex == physIdx }) {
                                            selectVirtualPage(targetIdx)
                                        }
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                            isThumbGridExpanded = false
                                        }
                                    } label: {
                                        VStack(spacing: 6) {
                                            ComicThumbCell(
                                                engine: engine,
                                                physicalIndex: physIdx,
                                                isCurrent: isCurrent,
                                                cellSize: CGSize(width: 96, height: 138)
                                            )
                                            if isCurrent {
                                                Text("\(physIdx + 1)")
                                                    .font(.system(size: 11, weight: .bold))
                                                    .foregroundStyle(.black)
                                                    .frame(width: 22, height: 22)
                                                    .background(Color.white, in: Circle())
                                            } else {
                                                Text("\(physIdx + 1)")
                                                    .font(.system(size: 11))
                                                    .monospacedDigit()
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .id(physIdx)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                        }
                        .frame(maxHeight: containerHeight * 0.56)
                        .onAppear {
                            DispatchQueue.main.async {
                                proxy.scrollTo(currentPhys, anchor: .center)
                            }
                        }
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .bottom, spacing: 10) {
                                ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                                    let isCurrent = currentPhys == physIdx
                                    Button {
                                        if let targetIdx = virtualPages.firstIndex(where: { $0.physicalPageIndex == physIdx }) {
                                            selectVirtualPage(targetIdx)
                                        }
                                    } label: {
                                        VStack(spacing: 4) {
                                            ComicThumbCell(
                                                engine: engine,
                                                physicalIndex: physIdx,
                                                isCurrent: isCurrent,
                                                cellSize: isCurrent ? CGSize(width: 68, height: 98) : CGSize(width: 54, height: 78)
                                            )
                                            Text("\(physIdx + 1)")
                                                .font(.system(size: 10.5, weight: isCurrent ? .bold : .regular))
                                                .monospacedDigit()
                                                .foregroundStyle(isCurrent ? .primary : .secondary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .id(physIdx)
                                }
                            }
                            .padding(.horizontal, 6)
                        }
                        .frame(height: 122)
                        .onAppear {
                            proxy.scrollTo(currentPhys, anchor: .center)
                        }
                        .onChange(of: currentPhys) { _, newPhys in
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(newPhys, anchor: .center)
                            }
                        }
                    }
                }
            }

            // Slim Progress Slider
            Slider(
                value: Binding(
                    get: { Double(currentVirtualIndex) },
                    set: { selectVirtualPage(Int(round($0))) }
                ),
                in: 0...Double(max(1, virtualPages.count - 1)),
                step: 1
            )
            .tint(.white)
            .padding(.horizontal, 4)

            // Bottom Timer & Page Count Row
            HStack {
                if store.preferences.showComicReadingTimer {
                    Text("阅读时间: \(formattedTimer)")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                let halfSuffix = currentVirtualPage?.half.badgeText.map { " · \($0)" } ?? ""
                Text("页码: \(currentPhys + 1) / \(physicalCount)\(halfSuffix)")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .background(.ultraThinMaterial, in: UnevenRoundedRectangle(
            topLeadingRadius: 26,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 26,
            style: .continuous
        ))
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 26,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 26,
                style: .continuous
            )
            .stroke(.white.opacity(0.14), lineWidth: 0.8)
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
                                    Task { await rebuildVirtualPages(isPortrait: true) }
                                }
                            )) {
                                ForEach(ComicReadingDirection.allCases) { dir in
                                    Text(dir.shortTitle).tag(dir)
                                }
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
                                ForEach(ComicFitMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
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
                                Text("黑色").tag("#000000")
                                Text("深灰").tag("#1C1D22")
                                Text("白色").tag("#F5F5F5")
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
                                    Task { await rebuildVirtualPages(isPortrait: true) }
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
            Task { await rebuildVirtualPages(isPortrait: true) }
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

private struct ComicThumbCell: View {
    let engine: ComicImageEngine
    let physicalIndex: Int
    let isCurrent: Bool
    var cellSize: CGSize = CGSize(width: 54, height: 78)
    @State private var thumb: UIImage?

    var body: some View {
        Group {
            if let thumb {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: cellSize.width, height: cellSize.height)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: cellSize.width, height: cellSize.height)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isCurrent ? Color.white : Color.white.opacity(0.22), lineWidth: isCurrent ? 2.5 : 1)
        )
        .task {
            if thumb == nil {
                thumb = await engine.loadThumbnail(physicalIndex: physicalIndex)
            }
        }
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
