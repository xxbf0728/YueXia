import SwiftUI
import PDFKit

struct PDFKitCanvasView: UIViewRepresentable {
    let document: PDFDocument
    @Binding var currentPageIndex: Int
    let annotations: [AnnotationItem]
    let horizontalPaging: Bool
    let invertColors: Bool
    let onTapCenter: () -> Void
    let onCreateSelectionAnnotation: (NovelSelectionAction, String, Int, [NormalizedRect]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> YueXiaPDFView {
        let pdfView = YueXiaPDFView()
        pdfView.autoScales = true
        pdfView.displayBox = .cropBox
        pdfView.backgroundColor = .systemBackground
        pdfView.document = document
        pdfView.onSelectionAction = onCreateSelectionAnnotation
        pdfView.onTapCenter = onTapCenter

        context.coordinator.observedPDFView = pdfView
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageDidChange(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )

        applySettings(to: pdfView, coordinator: context.coordinator)
        if let page = document.page(at: max(0, min(currentPageIndex, max(0, document.pageCount - 1)))) {
            pdfView.go(to: page)
        }
        syncAnnotations(to: pdfView, coordinator: context.coordinator)
        return pdfView
    }

    func updateUIView(_ uiView: YueXiaPDFView, context: Context) {
        context.coordinator.parent = self
        uiView.onSelectionAction = onCreateSelectionAnnotation
        uiView.onTapCenter = onTapCenter
        applySettings(to: uiView, coordinator: context.coordinator)
        syncAnnotations(to: uiView, coordinator: context.coordinator)

        if let current = uiView.currentPage,
           let displayedIndex = uiView.document?.index(for: current),
           displayedIndex != currentPageIndex,
           let target = uiView.document?.page(at: max(0, min(currentPageIndex, max(0, (uiView.document?.pageCount ?? 1) - 1)))) {
            uiView.go(to: target)
        }
    }

    static func dismantleUIView(_ uiView: YueXiaPDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator, name: .PDFViewPageChanged, object: uiView)
        uiView.onSelectionAction = nil
        uiView.onTapCenter = nil
    }

    private func applySettings(to pdfView: YueXiaPDFView, coordinator: Coordinator) {
        if coordinator.lastHorizontalPaging != horizontalPaging {
            coordinator.lastHorizontalPaging = horizontalPaging
            let desiredMode: PDFDisplayMode = horizontalPaging ? .singlePage : .singlePageContinuous
            if pdfView.displayMode != desiredMode {
                pdfView.displayMode = desiredMode
            }
            let desiredDirection: PDFDisplayDirection = horizontalPaging ? .horizontal : .vertical
            if pdfView.displayDirection != desiredDirection {
                pdfView.displayDirection = desiredDirection
            }
            pdfView.usePageViewController(horizontalPaging, withViewOptions: nil)
        }
        if coordinator.lastInvertColors != invertColors {
            coordinator.lastInvertColors = invertColors
            pdfView.layer.compositingFilter = invertColors ? "differenceBlendMode" : nil
            pdfView.backgroundColor = invertColors ? .black : .systemBackground
        }
    }

    private func syncAnnotations(to pdfView: YueXiaPDFView, coordinator: Coordinator) {
        guard let doc = pdfView.document else { return }
        let selectionAnnotations = annotations.filter { $0.pdfSelectionRects != nil }
        if coordinator.lastSyncedExcerpts == selectionAnnotations {
            return
        }
        coordinator.lastSyncedExcerpts = selectionAnnotations

        let annotationsByPage = Dictionary(grouping: selectionAnnotations, by: { $0.pageIndex ?? -1 })
        for pageIdx in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIdx) else { continue }
            let existing = page.annotations.filter { $0.userName == "YueXia" }
            existing.forEach { page.removeAnnotation($0) }

            let pageAnns = annotationsByPage[pageIdx] ?? []
            guard !pageAnns.isEmpty else { continue }
            let bounds = page.bounds(for: .mediaBox)
            for item in pageAnns {
                guard let rects = item.pdfSelectionRects else { continue }
                let subtype: PDFAnnotationSubtype = (item.kind == .textUnderline) ? .underline : .highlight
                for norm in rects {
                    let absRect = CGRect(
                        x: bounds.minX + CGFloat(norm.x) * bounds.width,
                        y: bounds.minY + CGFloat(norm.y) * bounds.height,
                        width: CGFloat(norm.width) * bounds.width,
                        height: CGFloat(norm.height) * bounds.height
                    )
                    let pdfAnn = PDFAnnotation(bounds: absRect, forType: subtype, withProperties: nil)
                    pdfAnn.color = item.color.uiColor.withAlphaComponent(subtype == .highlight ? 0.35 : 0.9)
                    pdfAnn.userName = "YueXia"
                    page.addAnnotation(pdfAnn)
                }
            }
        }
    }

    final class Coordinator: NSObject {
        var parent: PDFKitCanvasView
        var lastHorizontalPaging: Bool?
        var lastInvertColors: Bool?
        var lastSyncedExcerpts: [AnnotationItem]?
        weak var observedPDFView: PDFView?

        init(parent: PDFKitCanvasView) {
            self.parent = parent
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc func pageDidChange(_ notification: Notification) {
            guard let pdfView = notification.object as? PDFView,
                  let page = pdfView.currentPage,
                  let index = pdfView.document?.index(for: page) else { return }
            DispatchQueue.main.async {
                if self.parent.currentPageIndex != index {
                    self.parent.currentPageIndex = index
                }
            }
        }
    }
}

final class YueXiaPDFView: PDFView {
    var onSelectionAction: ((NovelSelectionAction, String, Int, [NormalizedRect]) -> Void)?
    var onTapCenter: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context,
              let selection = currentSelection,
              let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return }

        let highlight = UIAction(title: "高亮", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.emitSelection(.highlight)
        }
        let underline = UIAction(title: "下划线", image: UIImage(systemName: "underline")) { [weak self] _ in
            self?.emitSelection(.underline)
        }
        let note = UIAction(title: "批注", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
            self?.emitSelection(.note)
        }
        let tag = UIAction(title: "打标签", image: UIImage(systemName: "tag")) { [weak self] _ in
            self?.emitSelection(.tag)
        }
        let menu = UIMenu(title: "", options: .displayInline, children: [highlight, underline, note, tag])
        builder.insertChild(menu, atStartOfMenu: .standardEdit)
    }

    private func emitSelection(_ action: NovelSelectionAction) {
        guard let selection = currentSelection,
              let quote = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !quote.isEmpty,
              let doc = document,
              let firstPage = selection.pages.first else { return }

        let pageIndex = doc.index(for: firstPage)
        let pageBounds = firstPage.bounds(for: .mediaBox)
        let lineSelections = selection.selectionsByLine()
        let normRects: [NormalizedRect] = lineSelections.compactMap { line in
            let rect = line.bounds(for: firstPage)
            guard pageBounds.width > 0, pageBounds.height > 0 else { return nil }
            return NormalizedRect(
                x: Double((rect.minX - pageBounds.minX) / pageBounds.width),
                y: Double((rect.minY - pageBounds.minY) / pageBounds.height),
                width: Double(rect.width / pageBounds.width),
                height: Double(rect.height / pageBounds.height)
            )
        }
        onSelectionAction?(action, quote, pageIndex, normRects)
        clearSelection()
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        if currentSelection?.string?.isEmpty == false {
            return
        }
        let pt = gesture.location(in: self)
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        let nx = pt.x / w
        let ny = pt.y / h
        if nx >= 0.30 && nx <= 0.70 && ny >= 0.28 && ny <= 0.72 {
            onTapCenter?()
        }
    }
}
