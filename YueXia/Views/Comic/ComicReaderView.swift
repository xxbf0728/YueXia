import SwiftUI
import UIKit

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
    @State private var isAnnotationMode = false
    @State private var showAnnotationsLayer = true
    @State private var loupeState: (image: UIImage, normalized: CGPoint, screen: CGPoint)?
    @State private var editingAnnotation: AnnotationItem?
    @State private var showingAnnotationsDrawer = false
    @State private var bookForMetadata: BookItem?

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

    var body: some View {
        GeometryReader { geo in
            let isPortrait = geo.size.height >= geo.size.width

            ZStack {
                Color.black.ignoresSafeArea()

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
                            containerSize: geo.size
                        )
                    }

                    if isAnnotationMode {
                        VStack {
                            Text("标注模式：轻点画面打点 · 拖动拉框注释")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(.top, showControls ? 58 : 14)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }

                    if isLastPage, let nextVolume {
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
                            .padding(.bottom, showControls ? 168 : 34)
                        }
                    }

                    if showControls {
                        controlsOverlay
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
        .onAppear {
            if store.preferences.keepScreenAwakeWhileReading {
                UIApplication.shared.isIdleTimerDisabled = true
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            engine?.clearCaches()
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
                                Color.black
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

    // MARK: - Controls Overlay

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onClose) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(book.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let cur = currentVirtualPage {
                        let halfSuffix = cur.half.badgeText.map { " · \($0)" } ?? ""
                        Text("第 \(cur.physicalPageIndex + 1) / \(engine?.physicalPageCount ?? virtualPages.count) 页\(halfSuffix)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if let onSwitchToPDFDocument {
                    Button {
                        onSwitchToPDFDocument()
                    } label: {
                        Text("文档模式")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                }

                Button {
                    showAnnotationsLayer.toggle()
                    store.preferences.showComicAnnotations = showAnnotationsLayer
                    store.saveDatabase()
                } label: {
                    Image(systemName: showAnnotationsLayer ? "eye.fill" : "eye.slash")
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                }

                Button {
                    isAnnotationMode.toggle()
                } label: {
                    Image(systemName: isAnnotationMode ? "mappin.and.ellipse.circle.fill" : "mappin.and.ellipse")
                        .foregroundStyle(isAnnotationMode ? Color.accentColor : .primary)
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                }

                Button {
                    createPageNote()
                } label: {
                    Image(systemName: "note.text.badge.plus")
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                }

                Menu {
                    Button {
                        showingAnnotationsDrawer = true
                    } label: {
                        Label("本漫标注列表", systemImage: "list.bullet.rectangle")
                    }
                    Button {
                        bookForMetadata = store.books.first(where: { $0.id == book.id }) ?? book
                    } label: {
                        Label("书目信息与标签", systemImage: "tag")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            Spacer()

            bottomControlCard
        }
        .transition(.opacity)
    }

    private var bottomControlCard: some View {
        VStack(spacing: 12) {
            // Thumbnail Preview Strip
            if let engine, engine.physicalPageCount > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(0..<engine.physicalPageCount, id: \.self) { physIdx in
                            let isCurrent = currentVirtualPage?.physicalPageIndex == physIdx
                            Button {
                                if let targetIdx = virtualPages.firstIndex(where: { $0.physicalPageIndex == physIdx }) {
                                    selectVirtualPage(targetIdx)
                                }
                            } label: {
                                ComicThumbCell(engine: engine, physicalIndex: physIdx, isCurrent: isCurrent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .frame(height: 62)
            }

            // Page Slider
            HStack(spacing: 10) {
                Text("\(currentVirtualIndex + 1)")
                    .font(.caption.monospacedDigit())
                    .frame(width: 30)

                Slider(
                    value: Binding(
                        get: { Double(currentVirtualIndex) },
                        set: { selectVirtualPage(Int(round($0))) }
                    ),
                    in: 0...Double(max(1, virtualPages.count - 1)),
                    step: 1
                )

                Text("\(virtualPages.count)")
                    .font(.caption.monospacedDigit())
                    .frame(width: 32)
            }

            // Brightness Slider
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
                            store.saveDatabase()
                        }
                    ),
                    in: 0.05...1.0
                )
                .tint(.white)
                Image(systemName: "sun.max.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Direction / Fit / Crop / Split Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ComicReadingDirection.allCases) { dir in
                        comicPill(dir.shortTitle, active: direction == dir) {
                            direction = dir
                            persistBookComicPrefs()
                            Task { await rebuildVirtualPages(isPortrait: true) }
                        }
                    }

                    Divider().frame(height: 18)

                    ForEach(ComicFitMode.allCases) { mode in
                        comicPill(mode.title, active: fitMode == mode) {
                            fitMode = mode
                            persistBookComicPrefs()
                        }
                    }

                    Divider().frame(height: 18)

                    comicPill("切白边", active: autoCrop) {
                        autoCrop.toggle()
                        loadedImages.removeAll()
                        persistBookComicPrefs()
                        if let cur = currentVirtualPage { ensureImageLoaded(for: cur) }
                    }

                    comicPill("双页拆分", active: splitDoublePage) {
                        splitDoublePage.toggle()
                        persistBookComicPrefs()
                        Task { await rebuildVirtualPages(isPortrait: true) }
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func comicPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(active ? Color.accentColor : Color.white.opacity(0.18), lineWidth: 1))
        }
        .buttonStyle(.plain)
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
    @State private var thumb: UIImage?

    var body: some View {
        ZStack(alignment: .bottom) {
            if let thumb {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 56)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 40, height: 56)
            }
            Text("\(physicalIndex + 1)")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(.bottom, 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isCurrent ? Color.accentColor : Color.white.opacity(0.2), lineWidth: isCurrent ? 2 : 1)
        )
        .task {
            thumb = await engine.loadThumbnail(physicalIndex: physicalIndex)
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
                            .onTapGesture {
                                if !isAnnotationMode { onTapCenter() }
                            }
                            .gesture(
                                LongPressGesture(minimumDuration: 0.28)
                                    .sequenced(before: DragGesture(minimumDistance: 0))
                                    .onChanged { value in
                                        guard !isAnnotationMode else { return }
                                        if case .second(true, let drag?) = value {
                                            let nx = max(0, min(1, drag.location.x / max(1, geo.size.width)))
                                            let ny = max(0, min(1, drag.location.y / max(1, geo.size.height)))
                                            onLoupeChanged((CGPoint(x: nx, y: ny), drag.location))
                                        }
                                    }
                                    .onEnded { _ in
                                        onLoupeChanged(nil)
                                    }
                            )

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
                    .fill(Color.black)
                    .frame(height: 460)
                    .overlay(ProgressView().tint(.white))
            }
        }
        .onAppear(perform: onAppear)
    }
}
