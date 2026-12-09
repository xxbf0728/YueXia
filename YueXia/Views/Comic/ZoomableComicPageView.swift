import SwiftUI
import UIKit

struct ZoomableComicPageView: UIViewRepresentable {
    let image: UIImage
    let fitMode: ComicFitMode
    let tapZonesEnabled: Bool

    let onTapLeftEdge: () -> Void
    let onTapRightEdge: () -> Void
    let onTapCenter: () -> Void
    let onLoupeChanged: ((CGPoint, CGPoint)?) -> Void // (normalizedPoint, screenPoint)

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ComicZoomContainerView {
        let view = ComicZoomContainerView()
        view.coordinator = context.coordinator
        view.configure(
            image: image,
            fitMode: fitMode,
            tapZonesEnabled: tapZonesEnabled
        )
        return view
    }

    func updateUIView(_ uiView: ComicZoomContainerView, context: Context) {
        context.coordinator.parent = self
        uiView.coordinator = context.coordinator
        uiView.configure(
            image: image,
            fitMode: fitMode,
            tapZonesEnabled: tapZonesEnabled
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
            guard let container = scrollView as? ComicZoomContainerView else { return }
            container.centerContentIfNeeded()
            container.updateScrollInteractionState()
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            guard let container = scrollView as? ComicZoomContainerView else { return }
            container.centerContentIfNeeded()
            container.updateScrollInteractionState()
        }
    }
}

final class ComicZoomContainerView: UIScrollView {
    weak var coordinator: ZoomableComicPageView.Coordinator?

    let contentHolder = UIView()
    private let imageView = UIImageView()

    private var currentImage: UIImage?
    private var currentFitMode: ComicFitMode = .fitScreen
    private var lastBoundsSize: CGSize = .zero
    private var tapZonesEnabled = true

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
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        isDirectionalLockEnabled = true
        bounces = false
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
        guard bounds.width > 10, bounds.height > 10 else { return }
        if abs(bounds.size.width - lastBoundsSize.width) > 1 || abs(bounds.size.height - lastBoundsSize.height) > 1 {
            lastBoundsSize = bounds.size
            layoutImageToFit()
        }
    }

    func configure(
        image: UIImage,
        fitMode: ComicFitMode,
        tapZonesEnabled: Bool
    ) {
        self.tapZonesEnabled = tapZonesEnabled

        let imageChanged = (imageView.image !== image) || (currentImage !== image)
        let fitChanged = (currentFitMode != fitMode)
        let boundsChanged = abs(bounds.size.width - lastBoundsSize.width) > 1 || abs(bounds.size.height - lastBoundsSize.height) > 1
        guard imageChanged || fitChanged || boundsChanged else {
            return
        }

        self.currentImage = image
        self.currentFitMode = fitMode
        if imageChanged {
            imageView.image = image
        }
        loupeGesture.isEnabled = true
        singleTapGesture.isEnabled = true
        isScrollEnabled = true

        if imageChanged || fitChanged {
            setZoomScale(1.0, animated: false)
        }
        if bounds.width > 10, bounds.height > 10 {
            lastBoundsSize = bounds.size
        }
        layoutImageToFit()
    }

    func updateScrollInteractionState() {
        let isZoomed = zoomScale > 1.01
        let canScrollVertically = isZoomed || (contentSize.height > bounds.height + 1.0)
        let canScrollHorizontally = isZoomed || (contentSize.width > bounds.width + 1.0)
        bounces = isZoomed
        panGestureRecognizer.isEnabled = canScrollVertically || canScrollHorizontally
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer, zoomScale <= 1.01 {
            let velocity = panGestureRecognizer.velocity(in: self)
            let canScrollVertically = contentSize.height > bounds.height + 1.0
            let canScrollHorizontally = contentSize.width > bounds.width + 1.0

            if abs(velocity.y) > abs(velocity.x) * 1.1 {
                if !canScrollVertically || (velocity.y > 0 && contentOffset.y <= 1.0) {
                    return false
                }
            } else {
                let maxOffsetX = max(0, contentSize.width - bounds.width)
                if !canScrollHorizontally ||
                    (velocity.x > 0 && contentOffset.x <= 1.0) ||
                    (velocity.x < 0 && contentOffset.x >= maxOffsetX - 1.0) {
                    return false
                }
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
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
        contentSize = targetSize
        centerContentIfNeeded()
        updateScrollInteractionState()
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
