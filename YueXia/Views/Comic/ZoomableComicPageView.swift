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

    var onTapLeftEdge: (() -> Void)?
    var onTapRightEdge: (() -> Void)?
    var onTapCenter: (() -> Void)?
    var onLoupeChanged: ((UIImage, (CGPoint, CGPoint)?) -> Void)?

    let contentHolder = UIView()
    private let imageView = UIImageView()
    private let secondaryImageView = UIImageView()

    private var currentImages: [UIImage?] = [nil]
    private var isDoubleSpread: Bool = false
    private var activeLoupeImage: UIImage?
    private var currentFitMode: ComicFitMode = .fitScreen
    private var lastBoundsSize: CGSize = .zero
    private var tapZonesEnabled = true

    private var primaryImage: UIImage? {
        currentImages.indices.contains(0) ? currentImages[0] : nil
    }

    private var secondaryImage: UIImage? {
        isDoubleSpread && currentImages.indices.contains(1) ? currentImages[1] : nil
    }

    private var hasAnyImage: Bool {
        primaryImage != nil || secondaryImage != nil
    }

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

        secondaryImageView.contentMode = .scaleAspectFit
        secondaryImageView.isUserInteractionEnabled = false
        secondaryImageView.isHidden = true
        contentHolder.addSubview(secondaryImageView)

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
        currentImages = [nil]
        isDoubleSpread = false
        activeLoupeImage = nil
        imageView.image = nil
        secondaryImageView.image = nil
        secondaryImageView.isHidden = true
        setZoomScale(1.0, animated: false)
        contentOffset = .zero
        contentSize = .zero
        lastBoundsSize = .zero
        contentHolder.frame = .zero
        imageView.frame = .zero
        secondaryImageView.frame = .zero
        panGestureRecognizer.isEnabled = false
        doubleTapGesture.isEnabled = false
        loupeGesture.isEnabled = false
    }

    func configure(
        image: UIImage?,
        fitMode: ComicFitMode,
        tapZonesEnabled: Bool
    ) {
        configure(
            images: [image],
            isDoubleSpread: false,
            fitMode: fitMode,
            tapZonesEnabled: tapZonesEnabled
        )
    }

    func configure(
        images: [UIImage?],
        isDoubleSpread: Bool,
        fitMode: ComicFitMode,
        tapZonesEnabled: Bool
    ) {
        self.tapZonesEnabled = tapZonesEnabled

        let newFirst: UIImage? = images.indices.contains(0) ? images[0] : nil
        let newSecond: UIImage? = isDoubleSpread && images.indices.contains(1) ? images[1] : nil
        let normalizedImages: [UIImage?] = isDoubleSpread ? [newFirst, newSecond] : [newFirst]

        let spreadChanged = (self.isDoubleSpread != isDoubleSpread)
        let firstChanged = (imageView.image !== newFirst) || (primaryImage !== newFirst)
        let secondChanged = (secondaryImageView.image !== newSecond) || (secondaryImage !== newSecond)
        let imagesChanged = firstChanged || secondChanged
        let fitChanged = (currentFitMode != fitMode)
        let boundsChanged = abs(bounds.size.width - lastBoundsSize.width) > 1 || abs(bounds.size.height - lastBoundsSize.height) > 1
        guard spreadChanged || imagesChanged || fitChanged || boundsChanged else {
            return
        }

        self.isDoubleSpread = isDoubleSpread
        self.currentImages = normalizedImages
        self.currentFitMode = fitMode

        imageView.image = newFirst
        secondaryImageView.image = newSecond
        secondaryImageView.isHidden = !isDoubleSpread

        let hasImage = hasAnyImage
        loupeGesture.isEnabled = hasImage
        doubleTapGesture.isEnabled = hasImage
        singleTapGesture.isEnabled = true
        isScrollEnabled = true

        if spreadChanged || imagesChanged || fitChanged {
            setZoomScale(1.0, animated: false)
            contentOffset = .zero
        }
        if bounds.width > 10, bounds.height > 10 {
            lastBoundsSize = bounds.size
        }
        layoutImageToFit()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        hasAnyImage ? contentHolder : nil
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

    private func fittedSize(for contentSize: CGSize, in containerSize: CGSize, fitMode: ComicFitMode) -> CGSize {
        switch fitMode {
        case .fitScreen:
            let scale = min(containerSize.width / contentSize.width, containerSize.height / contentSize.height)
            return CGSize(width: contentSize.width * scale, height: contentSize.height * scale)
        case .fitWidth:
            let scale = containerSize.width / contentSize.width
            return CGSize(width: containerSize.width, height: contentSize.height * scale)
        case .fitHeight:
            let scale = containerSize.height / contentSize.height
            return CGSize(width: contentSize.width * scale, height: containerSize.height)
        }
    }

    private func layoutImageToFit() {
        guard bounds.width > 10, bounds.height > 10 else { return }
        if abs(zoomScale - 1.0) > 0.001 {
            setZoomScale(1.0, animated: false)
        }

        if !isDoubleSpread {
            guard let image = primaryImage else {
                contentHolder.frame = .zero
                imageView.frame = .zero
                secondaryImageView.frame = .zero
                secondaryImageView.isHidden = true
                contentSize = bounds.size
                updateScrollInteractionState()
                return
            }
            let imgSize = image.size
            guard imgSize.width > 0, imgSize.height > 0 else { return }

            let targetSize = fittedSize(for: imgSize, in: bounds.size, fitMode: currentFitMode)
            contentHolder.frame = CGRect(origin: .zero, size: targetSize)
            imageView.frame = CGRect(origin: .zero, size: targetSize)
            secondaryImageView.frame = .zero
            secondaryImageView.isHidden = true
            contentSize = targetSize
            centerContentIfNeeded()
            updateScrollInteractionState()
            return
        }

        let leftAspect = primaryImage.flatMap { image -> CGFloat? in
            guard image.size.width > 0, image.size.height > 0 else { return nil }
            return image.size.width / image.size.height
        }
        let rightAspect = secondaryImage.flatMap { image -> CGFloat? in
            guard image.size.width > 0, image.size.height > 0 else { return nil }
            return image.size.width / image.size.height
        }

        guard leftAspect != nil || rightAspect != nil else {
            contentHolder.frame = .zero
            imageView.frame = .zero
            secondaryImageView.frame = .zero
            secondaryImageView.isHidden = false
            contentSize = bounds.size
            updateScrollInteractionState()
            return
        }

        let resolvedLeftAspect = leftAspect ?? rightAspect ?? 0.7
        let resolvedRightAspect = rightAspect ?? leftAspect ?? 0.7
        let totalAspect = resolvedLeftAspect + resolvedRightAspect
        let combinedLogicalSize = CGSize(width: totalAspect, height: 1.0)
        let targetSize = fittedSize(for: combinedLogicalSize, in: bounds.size, fitMode: currentFitMode)
        let leftWidth = targetSize.width * (resolvedLeftAspect / totalAspect)
        let rightWidth = targetSize.width - leftWidth

        contentHolder.frame = CGRect(origin: .zero, size: targetSize)
        imageView.frame = CGRect(x: 0, y: 0, width: leftWidth, height: targetSize.height)
        secondaryImageView.frame = CGRect(x: leftWidth, y: 0, width: rightWidth, height: targetSize.height)
        secondaryImageView.isHidden = false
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
        let nx = localX / max(1, bounds.width)
        let ny = localY / max(1, bounds.height)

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
        guard hasAnyImage else { return }
        if zoomScale > 1.05 {
            setZoomScale(1.0, animated: true)
        } else {
            let rawPt = gesture.location(in: contentHolder)
            let clampedX = max(0, min(contentHolder.bounds.width, rawPt.x))
            let clampedY = max(0, min(contentHolder.bounds.height, rawPt.y))
            let targetScale: CGFloat = 2.4
            let w = bounds.width / targetScale
            let h = bounds.height / targetScale
            let rect = CGRect(x: clampedX - w / 2, y: clampedY - h / 2, width: w, height: h)
            zoom(to: rect, animated: true)
        }
    }

    private func resolveLoupeTarget(for gesture: UILongPressGestureRecognizer) -> (image: UIImage, imageView: UIImageView)? {
        if !isDoubleSpread {
            guard let primaryImage, imageView.bounds.width > 0, imageView.bounds.height > 0 else {
                return nil
            }
            return (primaryImage, imageView)
        }

        let ptInHolder = gesture.location(in: contentHolder)
        let hitRight: Bool
        if imageView.frame.width > 0 && secondaryImageView.frame.width > 0 {
            hitRight = ptInHolder.x >= imageView.frame.maxX
        } else if secondaryImageView.frame.width > 0 {
            hitRight = true
        } else {
            hitRight = false
        }

        if hitRight {
            guard let secondaryImage, secondaryImageView.frame.width > 0, secondaryImageView.frame.height > 0 else {
                return nil
            }
            return (secondaryImage, secondaryImageView)
        } else {
            guard let primaryImage, imageView.frame.width > 0, imageView.frame.height > 0 else {
                return nil
            }
            return (primaryImage, imageView)
        }
    }

    private func dismissLoupeIfNeeded(force: Bool = false) {
        guard force || activeLoupeImage != nil else { return }
        let fallbackImage = activeLoupeImage ?? primaryImage ?? secondaryImage ?? UIImage()
        activeLoupeImage = nil
        if let onLoupeChanged {
            onLoupeChanged(fallbackImage, nil)
        } else {
            coordinator?.parent.onLoupeChanged(nil)
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            guard let target = resolveLoupeTarget(for: gesture) else {
                dismissLoupeIfNeeded()
                return
            }
            activeLoupeImage = target.image
            let ptInImage = gesture.location(in: target.imageView)
            let ptInWindow = gesture.location(in: window ?? superview ?? self)
            let w = max(1, target.imageView.bounds.width)
            let h = max(1, target.imageView.bounds.height)
            let nx = max(0, min(1, ptInImage.x / w))
            let ny = max(0, min(1, ptInImage.y / h))
            let info = (CGPoint(x: nx, y: ny), ptInWindow)
            if let onLoupeChanged {
                onLoupeChanged(target.image, info)
            } else {
                coordinator?.parent.onLoupeChanged(info)
            }
        default:
            dismissLoupeIfNeeded(force: true)
        }
    }
}
