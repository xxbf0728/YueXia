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

    final class Coordinator: NSObject {
        var parent: ZoomableComicPageView

        init(parent: ZoomableComicPageView) {
            self.parent = parent
        }
    }
}

final class ComicZoomContainerView: UIScrollView, UIScrollViewDelegate {
    weak var coordinator: ZoomableComicPageView.Coordinator?
    weak var tapZoneReferenceView: UIView?

    var onTapLeftEdge: (() -> Void)?
    var onTapRightEdge: (() -> Void)?
    var onTapCenter: (() -> Void)?
    var onLoupeChanged: ((UIImage, (CGPoint, CGPoint)?) -> Void)?

    let contentHolder = UIView()
    private let imageView = UIImageView()

    private var currentImage: UIImage?
    private var currentFitMode: ComicFitMode = .fitScreen
    private var lastBoundsSize: CGSize = .zero
    private var tapZonesEnabled = true

    private let singleTapGesture = UITapGestureRecognizer()
    private let doubleTapGesture = UITapGestureRecognizer()
    private let loupeGesture = UILongPressGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        delegate = self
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

        singleTapGesture.addTarget(self, action: #selector(handleSingleTap(_:)))
        doubleTapGesture.addTarget(self, action: #selector(handleDoubleTap(_:)))
        doubleTapGesture.numberOfTapsRequired = 2
        singleTapGesture.require(toFail: doubleTapGesture)

        loupeGesture.addTarget(self, action: #selector(handleLongPress(_:)))
        loupeGesture.minimumPressDuration = 0.28

        addGestureRecognizer(singleTapGesture)
        addGestureRecognizer(doubleTapGesture)
        addGestureRecognizer(loupeGesture)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if delegate !== self {
            delegate = self
        }
        guard bounds.width > 10, bounds.height > 10 else { return }
        if abs(bounds.size.width - lastBoundsSize.width) > 1 || abs(bounds.size.height - lastBoundsSize.height) > 1 {
            lastBoundsSize = bounds.size
            layoutImageToFit()
        }
    }

    func resetForReuse() {
        currentImage = nil
        imageView.image = nil
        setZoomScale(1.0, animated: false)
        contentOffset = .zero
        contentSize = .zero
        lastBoundsSize = .zero
        contentHolder.frame = .zero
        imageView.frame = .zero
        panGestureRecognizer.isEnabled = false
        doubleTapGesture.isEnabled = false
        loupeGesture.isEnabled = false
    }

    func configure(
        image: UIImage?,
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

        let hasImage = (image != nil)
        loupeGesture.isEnabled = hasImage
        doubleTapGesture.isEnabled = hasImage
        singleTapGesture.isEnabled = true
        isScrollEnabled = true

        if imageChanged || fitChanged {
            setZoomScale(1.0, animated: false)
            contentOffset = .zero
        }
        if bounds.width > 10, bounds.height > 10 {
            lastBoundsSize = bounds.size
        }
        layoutImageToFit()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        currentImage == nil ? nil : contentHolder
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContentIfNeeded()
        updateScrollInteractionState()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        centerContentIfNeeded()
        updateScrollInteractionState()
    }

    func updateScrollInteractionState() {
        let isZoomed = zoomScale > 1.01
        let canScrollVertically = isZoomed || (contentSize.height > bounds.height + 1.0)
        let canScrollHorizontally = isZoomed || (contentSize.width > bounds.width + 1.0)
        bounces = false
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        panGestureRecognizer.isEnabled = canScrollVertically || canScrollHorizontally
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let velocity = panGestureRecognizer.velocity(in: self)
            let canScrollVertically = contentSize.height > bounds.height + 1.0
            let canScrollHorizontally = contentSize.width > bounds.width + 1.0
            let maxOffsetX = max(0, contentSize.width - bounds.width)
            let maxOffsetY = max(0, contentSize.height - bounds.height)

            if abs(velocity.y) > abs(velocity.x) * 1.1 {
                if !canScrollVertically ||
                    (velocity.y > 0 && contentOffset.y <= 1.0) ||
                    (velocity.y < 0 && contentOffset.y >= maxOffsetY - 1.0) {
                    return false
                }
            } else {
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
        guard bounds.width > 10, bounds.height > 10 else { return }
        guard let image = currentImage else {
            contentHolder.frame = .zero
            imageView.frame = .zero
            contentSize = bounds.size
            updateScrollInteractionState()
            return
        }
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
        let nx: CGFloat
        let ny: CGFloat
        if let refView = tapZoneReferenceView {
            let pt = gesture.location(in: refView)
            nx = pt.x / max(1, refView.bounds.width)
            ny = pt.y / max(1, refView.bounds.height)
        } else {
            let pt = gesture.location(in: self)
            let localX = pt.x - contentOffset.x
            let localY = pt.y - contentOffset.y
            let width = max(1, bounds.width)
            let height = max(1, bounds.height)
            nx = localX / width
            ny = localY / height
        }

        if tapZonesEnabled && ny > 0.15 && ny < 0.85 {
            if nx < 0.26 {
                if let onTapLeftEdge {
                    onTapLeftEdge()
                } else {
                    coordinator?.parent.onTapLeftEdge()
                }
                return
            } else if nx > 0.74 {
                if let onTapRightEdge {
                    onTapRightEdge()
                } else {
                    coordinator?.parent.onTapRightEdge()
                }
                return
            }
        }
        if nx >= 0.30 && nx <= 0.70 && ny >= 0.28 && ny <= 0.72 {
            if let onTapCenter {
                onTapCenter()
            } else {
                coordinator?.parent.onTapCenter()
            }
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard currentImage != nil else { return }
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
        guard let currentImage else {
            if gesture.state != .began && gesture.state != .changed {
                if let onLoupeChanged {
                    onLoupeChanged(UIImage(), nil)
                } else {
                    coordinator?.parent.onLoupeChanged(nil)
                }
            }
            return
        }
        switch gesture.state {
        case .began, .changed:
            let ptInImage = gesture.location(in: imageView)
            let ptInWindow = gesture.location(in: window ?? superview ?? self)
            let w = max(1, imageView.bounds.width)
            let h = max(1, imageView.bounds.height)
            let nx = max(0, min(1, ptInImage.x / w))
            let ny = max(0, min(1, ptInImage.y / h))
            let info = (CGPoint(x: nx, y: ny), ptInWindow)
            if let onLoupeChanged {
                onLoupeChanged(currentImage, info)
            } else {
                coordinator?.parent.onLoupeChanged(info)
            }
        default:
            if let onLoupeChanged {
                onLoupeChanged(currentImage, nil)
            } else {
                coordinator?.parent.onLoupeChanged(nil)
            }
        }
    }
}
