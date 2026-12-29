import UIKit

final class NovelPullBookmarkBannerView: UIView {
    private let effectView: UIVisualEffectView
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let usesLiquidGlass: Bool
    private var lastBookmarked: Bool?
    private var lastArmed: Bool?

    override init(frame: CGRect) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let glassEffect = UIGlassEffect(style: .regular)
            glassEffect.isInteractive = false
            self.effectView = UIVisualEffectView(effect: glassEffect)
            self.usesLiquidGlass = true
        } else {
            self.effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
            self.usesLiquidGlass = false
        }
        #else
        self.effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        self.usesLiquidGlass = false
        #endif

        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = false

        effectView.clipsToBounds = true
        effectView.layer.cornerCurve = .continuous
        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)

        if !usesLiquidGlass {
            effectView.layer.borderWidth = 0.5
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.12
            layer.shadowRadius = 8
            layer.shadowOffset = CGSize(width: 0, height: 3)
        }

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        iconView.preferredSymbolConfiguration = symbolConfig
        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        effectView.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.topAnchor.constraint(equalTo: effectView.contentView.topAnchor, constant: 7),
            stack.leadingAnchor.constraint(equalTo: effectView.contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: effectView.contentView.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: effectView.contentView.bottomAnchor, constant: -7)
        ])

        updateState(isBookmarked: false, armed: false, accentColor: .systemBlue, force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = effectView.bounds.height * 0.5
        effectView.layer.cornerRadius = radius
        if !usesLiquidGlass {
            effectView.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        }
    }

    func updateState(isBookmarked: Bool, armed: Bool, accentColor: UIColor, force: Bool = false) {
        guard force || lastBookmarked != isBookmarked || lastArmed != armed else { return }
        lastBookmarked = isBookmarked
        lastArmed = armed

        let iconName: String
        let text: String
        if isBookmarked {
            iconName = armed ? "bookmark.slash.fill" : "bookmark.fill"
            text = armed ? "松手移除书签" : "下拉移除书签"
        } else {
            iconName = armed ? "bookmark.fill" : "bookmark"
            text = armed ? "松手添加书签" : "下拉添加书签"
        }
        iconView.image = UIImage(systemName: iconName)
        iconView.tintColor = armed ? accentColor : .label
        titleLabel.text = text
        titleLabel.textColor = .label
    }

    func pulseIcon() {
        iconView.transform = CGAffineTransform(scaleX: 1.16, y: 1.16)
        UIView.animate(
            withDuration: 0.24,
            delay: 0,
            usingSpringWithDamping: 0.65,
            initialSpringVelocity: 0.4,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.iconView.transform = .identity
        }
    }
}

extension NovelChapterViewController {

    // MARK: - Paging Actions & Gestures

    private func flipNext() {
        if isCurlMode && isCurlTransitionActive { return }
        if !isScrollMode && !isCurlMode && isAnimatingPan { return }
        if currentPageIndex + 1 < pageRanges.count {
            showPage(at: currentPageIndex + 1, animatedDirection: 1)
        } else {
            onRequestNextChapter?()
        }
    }

    private func flipPrevious() {
        if isCurlMode && isCurlTransitionActive { return }
        if !isScrollMode && !isCurlMode && isAnimatingPan { return }
        if currentPageIndex > 0 {
            showPage(at: currentPageIndex - 1, animatedDirection: -1)
        } else {
            onRequestPreviousChapter?()
        }
    }

    @objc func handleCurlBoundarySwipeLeft() {
        guard !isCurlTransitionActive else { return }
        guard isCurlMode, currentPageIndex >= pageRanges.count - 1 else { return }
        onRequestNextChapter?()
    }

    @objc func handleCurlBoundarySwipeRight() {
        guard !isCurlTransitionActive else { return }
        guard isCurlMode, currentPageIndex == 0 else { return }
        onRequestPreviousChapter?()
    }

    @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard !isScrollMode && !isCurlMode else { return }
        guard preferences.pageTurnStyle == .slide || preferences.pageTurnStyle == .cover else { return }
        guard !isAnimatingPan else { return }

        let tx = gesture.translation(in: pageContainer).x
        let width = max(1, pageContainer.bounds.width)

        switch gesture.state {
        case .began:
            panDirection = 0
            currentPageView.transform = .identity
            prevPageView.transform = .identity
            nextPageView.transform = .identity

        case .changed:
            let desiredDir = tx < 0 ? 1 : (tx > 0 ? -1 : 0)
            if desiredDir != 0 && desiredDir != panDirection {
                prevPageView.isHidden = true
                nextPageView.isHidden = true
                prevPageView.transform = .identity
                nextPageView.transform = .identity
                currentPageView.transform = .identity
                panDirection = desiredDir

                if panDirection == 1 && currentPageIndex + 1 < pageRanges.count {
                    nextPageView.isHidden = false
                    pageContainer.bringSubviewToFront(nextPageView)
                } else if panDirection == -1 && currentPageIndex > 0 {
                    prevPageView.isHidden = false
                    if preferences.pageTurnStyle == .cover {
                        pageContainer.sendSubviewToBack(prevPageView)
                        pageContainer.bringSubviewToFront(currentPageView)
                    } else {
                        pageContainer.bringSubviewToFront(prevPageView)
                    }
                }
            }

            if panDirection == 1 {
                if currentPageIndex + 1 < pageRanges.count {
                    let clampedTx = min(0, max(-width, tx))
                    if preferences.pageTurnStyle == .cover {
                        currentPageView.transform = .identity
                        nextPageView.transform = CGAffineTransform(translationX: width + clampedTx, y: 0)
                    } else {
                        currentPageView.transform = CGAffineTransform(translationX: clampedTx, y: 0)
                        nextPageView.transform = CGAffineTransform(translationX: width + clampedTx, y: 0)
                    }
                } else {
                    currentPageView.transform = CGAffineTransform(translationX: tx * 0.25, y: 0)
                }
            } else if panDirection == -1 {
                if currentPageIndex > 0 {
                    let clampedTx = max(0, min(width, tx))
                    if preferences.pageTurnStyle == .cover {
                        prevPageView.transform = .identity
                        currentPageView.transform = CGAffineTransform(translationX: clampedTx, y: 0)
                    } else {
                        currentPageView.transform = CGAffineTransform(translationX: clampedTx, y: 0)
                        prevPageView.transform = CGAffineTransform(translationX: -width + clampedTx, y: 0)
                    }
                } else {
                    currentPageView.transform = CGAffineTransform(translationX: tx * 0.25, y: 0)
                }
            }

        case .ended, .cancelled:
            let vx = gesture.velocity(in: pageContainer).x
            let isEnded = (gesture.state == .ended)
            let generation = layoutGeneration

            // Chapter boundary handling
            if panDirection == 1 && currentPageIndex >= pageRanges.count - 1 {
                isAnimatingPan = true
                UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseOut) {
                    self.currentPageView.transform = .identity
                } completion: { [weak self] _ in
                    guard let self, self.layoutGeneration == generation else { return }
                    self.isAnimatingPan = false
                    if isEnded && (-tx > width * 0.22 || vx < -400) {
                        self.onRequestNextChapter?()
                    }
                }
                return
            }

            if panDirection == -1 && currentPageIndex == 0 {
                isAnimatingPan = true
                UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseOut) {
                    self.currentPageView.transform = .identity
                } completion: { [weak self] _ in
                    guard let self, self.layoutGeneration == generation else { return }
                    self.isAnimatingPan = false
                    if isEnded && (tx > width * 0.22 || vx > 400) {
                        self.onRequestPreviousChapter?()
                    }
                }
                return
            }

            let shouldCommit: Bool = {
                guard isEnded else { return false }
                if panDirection == 1 {
                    return (-tx > width * 0.20 || vx < -320) && (currentPageIndex + 1 < pageRanges.count)
                } else if panDirection == -1 {
                    return (tx > width * 0.20 || vx > 320) && (currentPageIndex > 0)
                }
                return false
            }()

            if panDirection == 1 && currentPageIndex + 1 < pageRanges.count {
                let targetView = nextPageView
                let outgoing = currentPageView
                isAnimatingPan = true
                UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut) {
                    if shouldCommit {
                        targetView.transform = .identity
                        if self.preferences.pageTurnStyle == .slide {
                            outgoing.transform = CGAffineTransform(translationX: -width, y: 0)
                        }
                    } else {
                        targetView.transform = CGAffineTransform(translationX: width, y: 0)
                        outgoing.transform = .identity
                    }
                } completion: { [weak self] _ in
                    guard let self, self.layoutGeneration == generation else { return }
                    outgoing.transform = .identity
                    targetView.transform = .identity
                    if shouldCommit, self.currentPageIndex + 1 < self.pageRanges.count {
                        outgoing.isHidden = true
                        self.rotatePageViews(incoming: targetView, direction: 1)
                        self.currentPageIndex += 1
                        let range = self.pageRanges[self.currentPageIndex]
                        self.lastKnownOffset = range.location
                        self.notifyOffsetChanged(offset: range.location, page: self.currentPageIndex, total: self.pageRanges.count)
                        self.preRenderAdjacentPages()
                    } else {
                        targetView.isHidden = true
                    }
                    self.isAnimatingPan = false
                }
            } else if panDirection == -1 && currentPageIndex > 0 {
                let targetView = prevPageView
                let outgoing = currentPageView
                isAnimatingPan = true
                UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut) {
                    if shouldCommit {
                        targetView.transform = .identity
                        outgoing.transform = CGAffineTransform(translationX: width, y: 0)
                    } else {
                        outgoing.transform = .identity
                        if self.preferences.pageTurnStyle == .slide {
                            targetView.transform = CGAffineTransform(translationX: -width, y: 0)
                        }
                    }
                } completion: { [weak self] _ in
                    guard let self, self.layoutGeneration == generation else { return }
                    outgoing.transform = .identity
                    targetView.transform = .identity
                    if shouldCommit, self.currentPageIndex > 0, self.currentPageIndex - 1 < self.pageRanges.count {
                        outgoing.isHidden = true
                        self.rotatePageViews(incoming: targetView, direction: -1)
                        self.currentPageIndex -= 1
                        let range = self.pageRanges[self.currentPageIndex]
                        self.lastKnownOffset = range.location
                        self.notifyOffsetChanged(offset: range.location, page: self.currentPageIndex, total: self.pageRanges.count)
                        self.preRenderAdjacentPages()
                    } else {
                        targetView.isHidden = true
                    }
                    self.isAnimatingPan = false
                }
            } else {
                panDirection = 0
                currentPageView.transform = .identity
                prevPageView.transform = .identity
                nextPageView.transform = .identity
                prevPageView.isHidden = true
                nextPageView.isHidden = true
            }

        case .failed:
            panDirection = 0
            currentPageView.transform = .identity
            prevPageView.transform = .identity
            nextPageView.transform = .identity
            prevPageView.isHidden = true
            nextPageView.isHidden = true
            isAnimatingPan = false

        default:
            break
        }
    }

    private func activeTextViewForInteraction() -> UITextView {
        if isScrollMode { return scrollTextView }
        if isCurlMode, let curlTV = activeCurlPageVC?.textView { return curlTV }
        return currentPageView.textView
    }

    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
        if chromeInfo.isChromeHidden {
            let pt = gesture.location(in: view)
            if pt.y >= view.bounds.height - 280 { return }
        }
        let activeTV = activeTextViewForInteraction()
        if activeTV.selectedRange.length > 0 {
            return
        }

        let pointInTV = gesture.location(in: activeTV)
        if let tappedAnn = hitTestAnnotation(at: pointInTV, in: activeTV) {
            let ptInView = gesture.location(in: view)
            let clampedX = max(24, min(max(24, view.bounds.width - 24), ptInView.x))
            let clampedY = max(48, min(max(48, view.bounds.height - 48), ptInView.y))
            let anchorRect = CGRect(x: clampedX - 1, y: clampedY - 12, width: 2, height: 24)
            onTapAnnotation?(tappedAnn, anchorRect)
            return
        }

        let point = gesture.location(in: view)
        let width = max(1, view.bounds.width)
        let height = max(1, view.bounds.height)
        let nx = point.x / width
        let ny = point.y / height

        if !isScrollMode && ny > 0.15 && ny < 0.85 {
            if nx < 0.26 {
                flipPrevious()
                return
            } else if nx > 0.74 {
                flipNext()
                return
            }
        }
        if nx >= 0.28 && nx <= 0.72 && ny >= 0.24 && ny <= 0.76 {
            onTapCenter?()
        }
    }

    private func hitTestAnnotation(at point: CGPoint, in textView: UITextView) -> AnnotationItem? {
        guard let pos = textView.closestPosition(to: point) else { return nil }
        let localOffset = textView.offset(from: textView.beginningOfDocument, to: pos)
        let globalOffset: Int
        if isScrollMode {
            globalOffset = localOffset
        } else if currentPageIndex >= 0 && currentPageIndex < pageRanges.count {
            let pageRange = pageRanges[currentPageIndex]
            guard pageRange.length > 0, localOffset >= 0, localOffset < pageRange.length else { return nil }
            globalOffset = pageRange.location + localOffset
        } else {
            globalOffset = localOffset
        }

        return annotations.first { ann in
            guard ann.kind == .textHighlight || ann.kind == .textUnderline else { return false }
            guard let loc = ann.rangeLocation, let len = ann.rangeLength, len > 0 else { return false }
            return globalOffset >= loc && globalOffset < (loc + len)
        }
    }

    // MARK: - UIGestureRecognizerDelegate & UIKit Pull Bookmark

    @objc func handlePullDownPan(_ gesture: UIPanGestureRecognizer) {
        let distance = max(0, gesture.translation(in: view).y)
        switch gesture.state {
        case .began:
            guard !chromeInfo.isChromeHidden else { return }
            pullBookmarkBannerView.layer.removeAllAnimations()
            pageContainer.layer.removeAllAnimations()
            curlPageVC?.view.layer.removeAllAnimations()
            isPullBookmarkArmed = false
            pullHapticGenerator.prepare()
            pullBookmarkBannerView.updateState(
                isBookmarked: isBookmarkedHere,
                armed: false,
                accentColor: view.tintColor ?? .tintColor,
                force: true
            )
            updatePullBookmarkUI(distance: distance, isNativeScroll: false)
        case .changed:
            if chromeInfo.isChromeHidden {
                finishPullBookmark(shouldToggle: false)
                return
            }
            updatePullBookmarkUI(distance: distance, isNativeScroll: false)
        case .ended:
            let shouldToggle = !chromeInfo.isChromeHidden && (distance >= pullBookmarkThreshold || isPullBookmarkArmed)
            finishPullBookmark(shouldToggle: shouldToggle)
        case .cancelled, .failed:
            finishPullBookmark(shouldToggle: false)
        default:
            break
        }
    }

    private func updatePullBookmarkUI(distance: CGFloat, isNativeScroll: Bool) {
        let clamped = max(0, distance)
        if !isNativeScroll {
            let canvasOffset = min(72, clamped * 0.55)
            let targetView = isCurlMode ? curlPageVC?.view : pageContainer
            targetView?.transform = canvasOffset > 0 ? CGAffineTransform(translationX: 0, y: canvasOffset) : .identity
        }

        let nowArmed = clamped >= pullBookmarkThreshold
        if nowArmed != isPullBookmarkArmed {
            isPullBookmarkArmed = nowArmed
            if nowArmed && clamped > 6 {
                if preferences.enableHapticFeedback {
                    pullHapticGenerator.impactOccurred()
                }
                pullBookmarkBannerView.pulseIcon()
            }
            pullBookmarkBannerView.updateState(
                isBookmarked: isBookmarkedHere,
                armed: nowArmed,
                accentColor: view.tintColor ?? .tintColor
            )
        }

        if clamped <= 4 {
            pullBookmarkBannerView.alpha = 0
            pullBookmarkBannerView.isHidden = true
            pullBookmarkBannerView.transform = .identity
        } else {
            if pullBookmarkBannerView.isHidden {
                pullBookmarkBannerView.updateState(
                    isBookmarked: isBookmarkedHere,
                    armed: isPullBookmarkArmed,
                    accentColor: view.tintColor ?? .tintColor,
                    force: true
                )
            }
            pullBookmarkBannerView.isHidden = false
            pullBookmarkBannerView.alpha = min(1.0, clamped / 34.0)
            pullBookmarkBannerView.transform = CGAffineTransform(translationX: 0, y: min(34.0, clamped * 0.35))
        }
    }

    func finishPullBookmark(shouldToggle: Bool) {
        isPullBookmarkArmed = false
        if shouldToggle {
            if preferences.enableHapticFeedback {
                pullHapticGenerator.impactOccurred()
            }
            onToggleBookmark?()
        }

        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            usingSpringWithDamping: 0.84,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.pageContainer.transform = .identity
            self.curlPageVC?.view.transform = .identity
            self.pullBookmarkBannerView.transform = .identity
            self.pullBookmarkBannerView.alpha = 0
        } completion: { [weak self] _ in
            guard let self else { return }
            if self.pullBookmarkBannerView.alpha <= 0.01 {
                self.pullBookmarkBannerView.isHidden = true
            }
        }
    }

}

// MARK: - UIGestureRecognizerDelegate

extension NovelChapterViewController: UIGestureRecognizerDelegate {

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === tapGesture, chromeInfo.isChromeHidden {
            let pt = touch.location(in: view)
            if pt.y >= view.bounds.height - 280 {
                return false
            }
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pullDownPan {
            guard !isScrollMode && !isAnimatingPan && !chromeInfo.isChromeHidden && !isCurlTransitionActive else { return false }
            guard activeTextViewForInteraction().selectedRange.length == 0 else { return false }
            guard let pullPan = pullDownPan else { return false }
            let v = pullPan.velocity(in: view)
            return v.y > 20 && v.y > abs(v.x) * 1.35
        }
        if gestureRecognizer === pageTurnPan {
            guard !isScrollMode && !isCurlMode else { return false }
            guard preferences.pageTurnStyle == .slide || preferences.pageTurnStyle == .cover else { return false }
            guard currentPageView.textView.selectedRange.length == 0 else { return false }
            guard let pan = pageTurnPan else { return false }
            let v = pan.velocity(in: pageContainer)
            return abs(v.x) > abs(v.y)
        }
        if let swipe = gestureRecognizer as? UISwipeGestureRecognizer {
            guard isCurlMode else { return false }
            if swipe.direction == .left {
                return currentPageIndex >= pageRanges.count - 1
            } else if swipe.direction == .right {
                return currentPageIndex == 0
            }
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer || otherGestureRecognizer is UIPanGestureRecognizer {
            return false
        }
        return true
    }
}

// MARK: - UITextViewDelegate (Selection Context Menu)

extension NovelChapterViewController: UITextViewDelegate {

    func textView(
        _ textView: UITextView,
        editMenuForTextIn range: NSRange,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard range.length > 0 else {
            return UIMenu(children: suggestedActions)
        }
        let nsText = textView.text as NSString
        let maxLocalLen: Int
        if isScrollMode {
            maxLocalLen = nsText.length
        } else if currentPageIndex >= 0 && currentPageIndex < pageRanges.count {
            maxLocalLen = min(nsText.length, pageRanges[currentPageIndex].length)
        } else {
            maxLocalLen = nsText.length
        }
        guard range.location >= 0, range.location < maxLocalLen else {
            return UIMenu(children: suggestedActions)
        }
        let clampedLength = min(range.length, maxLocalLen - range.location)
        guard clampedLength > 0 else {
            return UIMenu(children: suggestedActions)
        }
        let clampedRange = NSRange(location: range.location, length: clampedLength)
        let selectedStr = nsText.substring(with: clampedRange)
        let baseOffset = isScrollMode
            ? 0
            : (currentPageIndex >= 0 && currentPageIndex < pageRanges.count ? pageRanges[currentPageIndex].location : 0)
        let globalRange = NSRange(location: baseOffset + clampedRange.location, length: clampedRange.length)

        let highlightAction = UIAction(title: "高亮", image: UIImage(systemName: "highlighter")) { [weak self, weak textView] _ in
            self?.onSelectionAction?(.highlight, selectedStr, globalRange)
            textView?.selectedRange = NSRange(location: 0, length: 0)
        }

        let readerMenu = UIMenu(title: "", options: .displayInline, children: [highlightAction])
        return UIMenu(children: [readerMenu] + suggestedActions)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isScrollPullBookmarkActive = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if isScrollMode {
            _ = currentCharOffset()
            if scrollView.isTracking && !chromeInfo.isChromeHidden {
                let pull = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
                if pull > 4 {
                    if !isScrollPullBookmarkActive {
                        isScrollPullBookmarkActive = true
                        pullHapticGenerator.prepare()
                    }
                    updatePullBookmarkUI(distance: pull, isNativeScroll: true)
                } else if isScrollPullBookmarkActive {
                    isScrollPullBookmarkActive = false
                    updatePullBookmarkUI(distance: 0, isNativeScroll: true)
                }
            }
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if isScrollMode {
            notifyOffsetChanged(offset: currentCharOffset(), page: 0, total: 1)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if isScrollMode && isScrollPullBookmarkActive {
            let pull = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
            isScrollPullBookmarkActive = false
            let shouldToggle = !chromeInfo.isChromeHidden && (pull >= pullBookmarkThreshold || isPullBookmarkArmed)
            finishPullBookmark(shouldToggle: shouldToggle)
        }
        if isScrollMode && !decelerate {
            notifyOffsetChanged(offset: currentCharOffset(), page: 0, total: 1)
        }
    }
}