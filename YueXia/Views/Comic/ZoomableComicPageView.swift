import SwiftUI
import UIKit

struct ZoomableComicPageView: UIViewRepresentable {
    let image: UIImage
    let fitMode: ComicFitMode
    let tapZonesEnabled: Bool
    let isAnnotationMode: Bool
    let annotations: [AnnotationItem]
    let showAnnotations: Bool

    let onTapLeftEdge: () -> Void
    let onTapRightEdge: () -> Void
    let onTapCenter: () -> Void
    let onLoupeChanged: ((CGPoint, CGPoint)?) -> Void // (normalizedPoint, screenPoint)
    let onCreatePin: (CGPoint) -> Void
    let onCreateBox: (NormalizedRect) -> Void
    let onTapAnnotation: (AnnotationItem) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ComicZoomContainerView {
        let view = ComicZoomContainerView()
        view.coordinator = context.coordinator
        view.configure(
            image: image,
            fitMode: fitMode,
            tapZonesEnabled: tapZonesEnabled,
            isAnnotationMode: isAnnotationMode,
            annotations: annotations,
            showAnnotations: showAnnotations
        )
        return view
    }

    func updateUIView(_ uiView: ComicZoomContainerView, context: Context) {
        context.coordinator.parent = self
        uiView.coordinator = context.coordinator
        uiView.configure(
            image: image,
            fitMode: fitMode,
            tapZonesEnabled: tapZonesEnabled,
            isAnnotationMode: isAnnotationMode,
            annotations: annotations,
            showAnnotations: showAnnotations
        )
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomableComicPageView

        init(parent: ZoomableComicPageView) {
            self.parent = parent
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? ComicZoomContainerView)?.contentHolder
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? ComicZoomContainerView)?.centerContentIfNeeded()
        }
    }
}

final class ComicZoomContainerView: UIScrollView {
    weak var coordinator: ZoomableComicPageView.Coordinator?

    let contentHolder = UIView()
    private let imageView = UIImageView()
    private let overlayHost = UIHostingController<AnyView>(rootView: AnyView(EmptyView()))

    private var currentImage: UIImage?
    private var currentFitMode: ComicFitMode = .fitScreen
    private var lastBoundsSize: CGSize = .zero
    private var tapZonesEnabled = true
    private var isAnnotationMode = false

    private var singleTapGesture: UITapGestureRecognizer!
    private var doubleTapGesture: UITapGestureRecognizer!
    private var loupeGesture: UILongPressGestureRecognizer!

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = .clear
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        bouncesZoom = true
        minimumZoomScale = 1.0
        maximumZoomScale = 5.0
        contentInsetAdjustmentBehavior = .never
        isMultipleTouchEnabled = true

        contentHolder.backgroundColor = .clear
        addSubview(contentHolder)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = false
        contentHolder.addSubview(imageView)

        overlayHost.view.backgroundColor = .clear
        contentHolder.addSubview(overlayHost.view)

        singleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        doubleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTapGesture.numberOfTapsRequired = 2
        singleTapGesture.require(toFail: doubleTapGesture)

        loupeGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        loupeGesture.minimumPressDuration = 0.28

        addGestureRecognizer(singleTapGesture)
        addGestureRecognizer(doubleTapGesture)
        addGestureRecognizer(loupeGesture)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.delegate = coordinator
        if abs(bounds.size.width - lastBoundsSize.width) > 1 || abs(bounds.size.height - lastBoundsSize.height) > 1 {
            lastBoundsSize = bounds.size
            layoutImageToFit()
        }
    }

    func configure(
        image: UIImage,
        fitMode: ComicFitMode,
        tapZonesEnabled: Bool,
        isAnnotationMode: Bool,
        annotations: [AnnotationItem],
        showAnnotations: Bool
    ) {
        let imageChanged = (currentImage !== image)
        let fitChanged = (currentFitMode != fitMode)
        self.currentImage = image
        self.currentFitMode = fitMode
        self.tapZonesEnabled = tapZonesEnabled
        self.isAnnotationMode = isAnnotationMode

        imageView.image = image
        loupeGesture.isEnabled = !isAnnotationMode
        singleTapGesture.isEnabled = !isAnnotationMode
        isScrollEnabled = !isAnnotationMode

        if imageChanged || fitChanged {
            setZoomScale(1.0, animated: false)
            layoutImageToFit()
        }

        let displayRect = imageView.frame
        let visibleAnnotations = showAnnotations ? annotations : []
        overlayHost.rootView = AnyView(
            ComicAnnotationOverlay(
                annotations: visibleAnnotations,
                imageDisplayRect: CGRect(origin: .zero, size: displayRect.size),
                isAnnotationMode: isAnnotationMode,
                activeColor: .rose,
                onCreatePin: { [weak self] pt in
                    self?.coordinator?.parent.onCreatePin(pt)
                },
                onCreateBox: { [weak self] rect in
                    self?.coordinator?.parent.onCreateBox(rect)
                },
                onTapAnnotation: { [weak self] item in
                    self?.coordinator?.parent.onTapAnnotation(item)
                }
            )
        )
        overlayHost.view.frame = displayRect
    }

    private func layoutImageToFit() {
        guard let image = currentImage, bounds.width > 10, bounds.height > 10 else { return }
        let imgSize = image.size
        guard imgSize.width > 0, imgSize.height > 0 else { return }

        let targetSize: CGSize
        switch currentFitMode {
        case .fitScreen:
            let scale = min(bounds.width / imgSize.width, bounds.height / imgSize.height)
            targetSize = CGSize(width: imgSize.width * scale, height: imgSize.height * scale)
        case .fitWidth:
            let scale = bounds.width / imgSize.width
            targetSize = CGSize(width: bounds.width, height: imgSize.height * scale)
        case .fitHeight:
            let scale = bounds.height / imgSize.height
            targetSize = CGSize(width: imgSize.width * scale, height: bounds.height)
        }

        contentHolder.frame = CGRect(origin: .zero, size: targetSize)
        imageView.frame = CGRect(origin: .zero, size: targetSize)
        overlayHost.view.frame = imageView.frame
        contentSize = targetSize
        centerContentIfNeeded()
    }

    func centerContentIfNeeded() {
        let holderSize = contentHolder.frame.size
        let offsetX = max((bounds.width - holderSize.width) * 0.5, 0)
        let offsetY = max((bounds.height - holderSize.height) * 0.5, 0)
        contentHolder.center = CGPoint(
            x: holderSize.width * 0.5 + offsetX,
            y: holderSize.height * 0.5 + offsetY
        )
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard !isAnnotationMode else { return }
        let pt = gesture.location(in: self)
        let localX = pt.x - contentOffset.x
        let localY = pt.y - contentOffset.y
        let width = max(1, bounds.width)
        let height = max(1, bounds.height)
        let nx = localX / width
        let ny = localY / height

        if tapZonesEnabled && ny > 0.15 && ny < 0.85 {
            if nx < 0.26 {
                coordinator?.parent.onTapLeftEdge()
                return
            } else if nx > 0.74 {
                coordinator?.parent.onTapRightEdge()
                return
            }
        }
        if nx >= 0.30 && nx <= 0.70 && ny >= 0.28 && ny <= 0.72 {
            coordinator?.parent.onTapCenter()
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1.05 {
            setZoomScale(1.0, animated: true)
        } else {
            let pt = gesture.location(in: contentHolder)
            let targetScale: CGFloat = 2.4
            let w = bounds.width / targetScale
            let h = bounds.height / targetScale
            let rect = CGRect(x: pt.x - w / 2, y: pt.y - h / 2, width: w, height: h)
            zoom(to: rect, animated: true)
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            let ptInImage = gesture.location(in: imageView)
            let ptInContainer = gesture.location(in: superview ?? self)
            let w = max(1, imageView.bounds.width)
            let h = max(1, imageView.bounds.height)
            let nx = max(0, min(1, ptInImage.x / w))
            let ny = max(0, min(1, ptInImage.y / h))
            coordinator?.parent.onLoupeChanged((CGPoint(x: nx, y: ny), ptInContainer))
        default:
            coordinator?.parent.onLoupeChanged(nil)
        }
    }
}
