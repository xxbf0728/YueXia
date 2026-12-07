import SwiftUI
import UIKit

enum NovelSelectionAction {
    case highlight
    case underline
    case note
    case tag
}

struct SelectableNovelTextView: UIViewControllerRepresentable {
    let chapterText: String
    let chapterIndex: Int
    let targetCharOffset: Int?
    let annotations: [AnnotationItem]
    let preferences: ReaderPreferences
    let font: UIFont
    let onTapCenter: () -> Void
    let onRequestPreviousChapter: () -> Void
    let onRequestNextChapter: () -> Void
    let onOffsetChanged: (Int, Int, Int) -> Void // (charOffset, pageInChapter, totalPagesInChapter)
    let onSelectionAction: (NovelSelectionAction, String, NSRange) -> Void
    let onTapAnnotation: (AnnotationItem) -> Void

    func makeUIViewController(context: Context) -> NovelChapterViewController {
        let vc = NovelChapterViewController()
        vc.onTapCenter = onTapCenter
        vc.onRequestPreviousChapter = onRequestPreviousChapter
        vc.onRequestNextChapter = onRequestNextChapter
        vc.onOffsetChanged = onOffsetChanged
        vc.onSelectionAction = onSelectionAction
        vc.onTapAnnotation = onTapAnnotation
        vc.configure(
            chapterText: chapterText,
            chapterIndex: chapterIndex,
            targetCharOffset: targetCharOffset,
            annotations: annotations,
            preferences: preferences,
            font: font
        )
        return vc
    }

    func updateUIViewController(_ uiViewController: NovelChapterViewController, context: Context) {
        uiViewController.onTapCenter = onTapCenter
        uiViewController.onRequestPreviousChapter = onRequestPreviousChapter
        uiViewController.onRequestNextChapter = onRequestNextChapter
        uiViewController.onOffsetChanged = onOffsetChanged
        uiViewController.onSelectionAction = onSelectionAction
        uiViewController.onTapAnnotation = onTapAnnotation
        uiViewController.configure(
            chapterText: chapterText,
            chapterIndex: chapterIndex,
            targetCharOffset: targetCharOffset,
            annotations: annotations,
            preferences: preferences,
            font: font
        )
    }
}

final class NovelChapterViewController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate {
    var onTapCenter: (() -> Void)?
    var onRequestPreviousChapter: (() -> Void)?
    var onRequestNextChapter: (() -> Void)?
    var onOffsetChanged: ((Int, Int, Int) -> Void)?
    var onSelectionAction: ((NovelSelectionAction, String, NSRange) -> Void)?
    var onTapAnnotation: ((AnnotationItem) -> Void)?

    private var chapterText: String = ""
    private var chapterIndex: Int = -1
    private var annotations: [AnnotationItem] = []
    private var preferences: ReaderPreferences = ReaderPreferences()
    private var font: UIFont = .systemFont(ofSize: 16.5)

    private var fullAttributedText = NSAttributedString()
    private var pageRanges: [NSRange] = [NSRange(location: 0, length: 0)]
    private var currentPageIndex: Int = 0
    private var lastAppliedTargetOffset: Int?
    private var lastKnownOffset: Int = 0
    private var lastLayoutSize: CGSize = .zero

    private let scrollTextView = UITextView()
    private let pageContainer = UIView()
    private var currentPageTextView = UITextView()
    private var pageTopConstraint: NSLayoutConstraint?
    private var pageLeadingConstraint: NSLayoutConstraint?
    private var pageTrailingConstraint: NSLayoutConstraint?
    private var pageBottomConstraint: NSLayoutConstraint?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        setupScrollTextView()
        setupPageContainer()
        setupGestures()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 40, size.height > 40 else { return }
        if abs(size.width - lastLayoutSize.width) > 1 || abs(size.height - lastLayoutSize.height) > 1 {
            lastLayoutSize = size
            rebuildLayout(preserveOffset: currentCharOffset())
        }
    }

    func configure(
        chapterText: String,
        chapterIndex: Int,
        targetCharOffset: Int?,
        annotations: [AnnotationItem],
        preferences: ReaderPreferences,
        font: UIFont
    ) {
        let chapterChanged = (self.chapterIndex != chapterIndex) || (self.chapterText != chapterText)
        let styleChanged = (self.preferences.novelFontSize != preferences.novelFontSize)
            || (self.preferences.novelLineSpacing != preferences.novelLineSpacing)
            || (self.preferences.novelParagraphSpacing != preferences.novelParagraphSpacing)
            || (self.preferences.novelLetterSpacing != preferences.novelLetterSpacing)
            || (self.preferences.novelHorizontalMargin != preferences.novelHorizontalMargin)
            || (self.preferences.novelVerticalMargin != preferences.novelVerticalMargin)
            || (self.preferences.novelFirstLineIndent != preferences.novelFirstLineIndent)
            || (self.preferences.activeBackgroundHex != preferences.activeBackgroundHex)
            || (self.preferences.activeTextHex != preferences.activeTextHex)
            || (self.preferences.pageTurnStyle != preferences.pageTurnStyle)
            || (self.font.fontName != font.fontName)
        let annotationsChanged = (self.annotations != annotations)

        let offsetBefore = chapterChanged ? 0 : currentCharOffset()
        self.chapterText = chapterText
        self.chapterIndex = chapterIndex
        self.annotations = annotations
        self.preferences = preferences
        self.font = font

        if chapterChanged {
            lastAppliedTargetOffset = nil
            lastKnownOffset = 0
            currentPageIndex = 0
        }

        let targetChanged = (targetCharOffset != nil && targetCharOffset != lastAppliedTargetOffset)
        if chapterChanged || targetChanged {
            lastAppliedTargetOffset = targetCharOffset
        }

        if chapterChanged || styleChanged || annotationsChanged {
            let desiredOffset: Int
            if chapterChanged || targetChanged {
                desiredOffset = targetCharOffset ?? offsetBefore
            } else {
                desiredOffset = offsetBefore
            }
            rebuildLayout(preserveOffset: desiredOffset)
        } else if let targetCharOffset, targetChanged {
            lastAppliedTargetOffset = targetCharOffset
            jumpToCharOffset(targetCharOffset)
        }
    }

    private func setupScrollTextView() {
        scrollTextView.isEditable = false
        scrollTextView.isSelectable = true
        scrollTextView.backgroundColor = .clear
        scrollTextView.showsVerticalScrollIndicator = true
        scrollTextView.delegate = self
        scrollTextView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollTextView)
        NSLayoutConstraint.activate([
            scrollTextView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollTextView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollTextView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollTextView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupPageContainer() {
        pageContainer.backgroundColor = .clear
        pageContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageContainer)
        NSLayoutConstraint.activate([
            pageContainer.topAnchor.constraint(equalTo: view.topAnchor),
            pageContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        currentPageTextView = makePagedTextView()
        pageContainer.addSubview(currentPageTextView)
        pinPagedTextView(currentPageTextView)
    }

    private func makePagedTextView() -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.delegate = self
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }

    private func pinPagedTextView(_ tv: UITextView) {
        let hMargin = CGFloat(preferences.novelHorizontalMargin)
        let vMargin = CGFloat(preferences.novelVerticalMargin)
        let top = tv.topAnchor.constraint(equalTo: pageContainer.topAnchor, constant: vMargin)
        let leading = tv.leadingAnchor.constraint(equalTo: pageContainer.leadingAnchor, constant: hMargin)
        let trailing = tv.trailingAnchor.constraint(equalTo: pageContainer.trailingAnchor, constant: -hMargin)
        let bottom = tv.bottomAnchor.constraint(equalTo: pageContainer.bottomAnchor, constant: -vMargin)
        NSLayoutConstraint.activate([top, leading, trailing, bottom])
        if tv === currentPageTextView {
            pageTopConstraint = top
            pageLeadingConstraint = leading
            pageTrailingConstraint = trailing
            pageBottomConstraint = bottom
        }
    }

    private func updatePagedTextViewMargins() {
        let hMargin = CGFloat(preferences.novelHorizontalMargin)
        let vMargin = CGFloat(preferences.novelVerticalMargin)
        pageTopConstraint?.constant = vMargin
        pageLeadingConstraint?.constant = hMargin
        pageTrailingConstraint?.constant = -hMargin
        pageBottomConstraint?.constant = -vMargin
        pageContainer.layoutIfNeeded()
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeLeft))
        swipeLeft.direction = .left
        swipeLeft.delegate = self
        pageContainer.addGestureRecognizer(swipeLeft)

        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeRight))
        swipeRight.direction = .right
        swipeRight.delegate = self
        pageContainer.addGestureRecognizer(swipeRight)
    }

    // MARK: - Layout & Pagination

    private func buildAttributedText() -> NSAttributedString {
        let text = chapterText.isEmpty ? " " : chapterText
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = CGFloat(preferences.novelLineSpacing)
        paragraphStyle.paragraphSpacing = CGFloat(preferences.novelParagraphSpacing)
        if preferences.novelFirstLineIndent {
            paragraphStyle.firstLineHeadIndent = font.pointSize * 2.0
        }

        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: preferences.activeTextUIColor,
            .paragraphStyle: paragraphStyle,
            .kern: CGFloat(preferences.novelLetterSpacing)
        ]

        let attr = NSMutableAttributedString(string: text, attributes: baseAttrs)
        let totalLen = attr.length

        for ann in annotations {
            guard let loc = ann.rangeLocation, let len = ann.rangeLength, len > 0 else { continue }
            guard loc >= 0 && loc < totalLen else { continue }
            let clampedLen = min(len, totalLen - loc)
            let range = NSRange(location: loc, length: clampedLen)
            if ann.kind == .textHighlight {
                attr.addAttribute(.backgroundColor, value: ann.color.uiColor.withAlphaComponent(0.35), range: range)
            } else if ann.kind == .textUnderline {
                attr.addAttributes([
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: ann.color.uiColor
                ], range: range)
            }
        }
        return attr
    }

    private func rebuildLayout(preserveOffset: Int) {
        fullAttributedText = buildAttributedText()
        let isScroll = (preferences.pageTurnStyle == .scroll)
        scrollTextView.isHidden = !isScroll
        pageContainer.isHidden = isScroll

        if isScroll {
            let h = CGFloat(preferences.novelHorizontalMargin)
            let v = CGFloat(preferences.novelVerticalMargin)
            scrollTextView.textContainerInset = UIEdgeInsets(top: v, left: h, bottom: v + 40, right: h)
            scrollTextView.attributedText = fullAttributedText
            scrollTextView.tintColor = preferences.activeTextUIColor
            scrollTextView.layoutIfNeeded()
            jumpToCharOffset(preserveOffset)
            onOffsetChanged?(preserveOffset, 0, 1)
        } else {
            updatePagedTextViewMargins()
            computePageRanges()
            jumpToCharOffset(preserveOffset)
        }
    }

    private func computePageRanges() {
        let hMargin = CGFloat(preferences.novelHorizontalMargin)
        let vMargin = CGFloat(preferences.novelVerticalMargin)
        let availableWidth = max(120, view.bounds.width - hMargin * 2)
        let availableHeight = max(160, view.bounds.height - vMargin * 2)
        guard fullAttributedText.length > 0 else {
            pageRanges = [NSRange(location: 0, length: 0)]
            return
        }

        let storage = NSTextStorage(attributedString: fullAttributedText)
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)

        var ranges: [NSRange] = []
        var location = 0
        while location < storage.length {
            let container = NSTextContainer(size: CGSize(width: availableWidth, height: availableHeight))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            let glyphRange = layoutManager.glyphRange(for: container)
            let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            if charRange.length == 0 { break }
            ranges.append(charRange)
            location = NSMaxRange(charRange)
        }

        pageRanges = ranges.isEmpty ? [NSRange(location: 0, length: storage.length)] : ranges
    }

    private func showPage(at index: Int, animatedDirection: Int = 0) {
        guard !pageRanges.isEmpty else { return }
        let clamped = max(0, min(index, pageRanges.count - 1))
        let range = pageRanges[clamped]
        let slice = fullAttributedText.attributedSubstring(from: range)

        if animatedDirection != 0 && preferences.pageTurnStyle != .none {
            let outgoing = currentPageTextView
            let incoming = makePagedTextView()
            incoming.attributedText = slice
            pageContainer.addSubview(incoming)
            let top = incoming.topAnchor.constraint(equalTo: pageContainer.topAnchor, constant: CGFloat(preferences.novelVerticalMargin))
            let leading = incoming.leadingAnchor.constraint(equalTo: pageContainer.leadingAnchor, constant: CGFloat(preferences.novelHorizontalMargin))
            let trailing = incoming.trailingAnchor.constraint(equalTo: pageContainer.trailingAnchor, constant: -CGFloat(preferences.novelHorizontalMargin))
            let bottom = incoming.bottomAnchor.constraint(equalTo: pageContainer.bottomAnchor, constant: -CGFloat(preferences.novelVerticalMargin))
            NSLayoutConstraint.activate([top, leading, trailing, bottom])
            pageContainer.layoutIfNeeded()

            let finishReplace: () -> Void = {
                outgoing.removeFromSuperview()
                self.currentPageTextView = incoming
                self.pageTopConstraint = top
                self.pageLeadingConstraint = leading
                self.pageTrailingConstraint = trailing
                self.pageBottomConstraint = bottom
            }

            let width = pageContainer.bounds.width
            if preferences.pageTurnStyle == .cover {
                if animatedDirection > 0 {
                    incoming.transform = CGAffineTransform(translationX: width, y: 0)
                } else {
                    pageContainer.sendSubviewToBack(incoming)
                }
                UIView.animate(withDuration: 0.24, delay: 0, options: .curveEaseOut) {
                    if animatedDirection > 0 {
                        incoming.transform = .identity
                    } else {
                        outgoing.transform = CGAffineTransform(translationX: width, y: 0)
                    }
                } completion: { _ in
                    finishReplace()
                }
            } else {
                // Slide horizontal transition
                let offset = CGFloat(animatedDirection) * width
                incoming.transform = CGAffineTransform(translationX: offset, y: 0)
                UIView.animate(withDuration: 0.24, delay: 0, options: .curveEaseOut) {
                    incoming.transform = .identity
                    outgoing.transform = CGAffineTransform(translationX: -offset, y: 0)
                } completion: { _ in
                    finishReplace()
                }
            }
        } else {
            currentPageTextView.attributedText = slice
        }

        currentPageIndex = clamped
        lastKnownOffset = range.location
        onOffsetChanged?(range.location, clamped, pageRanges.count)
    }

    private func jumpToCharOffset(_ offset: Int) {
        if preferences.pageTurnStyle == .scroll {
            let clamped = max(0, min(offset, max(0, fullAttributedText.length - 1)))
            lastKnownOffset = clamped
            DispatchQueue.main.async {
                self.scrollTextView.scrollRangeToVisible(NSRange(location: clamped, length: 1))
            }
            return
        }
        if let idx = pageRanges.firstIndex(where: { offset >= $0.location && offset < NSMaxRange($0) }) {
            showPage(at: idx, animatedDirection: 0)
        } else {
            showPage(at: 0, animatedDirection: 0)
        }
    }

    private func currentCharOffset() -> Int {
        if preferences.pageTurnStyle == .scroll {
            let topPoint = CGPoint(x: scrollTextView.bounds.midX, y: scrollTextView.contentOffset.y + 24)
            if let pos = scrollTextView.closestPosition(to: topPoint) {
                let off = scrollTextView.offset(from: scrollTextView.beginningOfDocument, to: pos)
                if off > 0 || scrollTextView.contentOffset.y <= 4 {
                    lastKnownOffset = off
                    return off
                }
            }
            return lastKnownOffset
        }
        guard currentPageIndex >= 0 && currentPageIndex < pageRanges.count else { return lastKnownOffset }
        return pageRanges[currentPageIndex].location
    }

    // MARK: - Paging Actions & Gestures

    private func flipNext() {
        if currentPageIndex + 1 < pageRanges.count {
            showPage(at: currentPageIndex + 1, animatedDirection: 1)
        } else {
            onRequestNextChapter?()
        }
    }

    private func flipPrevious() {
        if currentPageIndex > 0 {
            showPage(at: currentPageIndex - 1, animatedDirection: -1)
        } else {
            onRequestPreviousChapter?()
        }
    }

    @objc private func handleSwipeLeft() {
        guard preferences.pageTurnStyle != .scroll else { return }
        flipNext()
    }

    @objc private func handleSwipeRight() {
        guard preferences.pageTurnStyle != .scroll else { return }
        flipPrevious()
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let activeTV = preferences.pageTurnStyle == .scroll ? scrollTextView : currentPageTextView
        // If user currently has text selected, tapping clears selection instead of flipping page
        if activeTV.selectedRange.length > 0 {
            return
        }

        let pointInTV = gesture.location(in: activeTV)
        if let tappedAnn = hitTestAnnotation(at: pointInTV, in: activeTV) {
            onTapAnnotation?(tappedAnn)
            return
        }

        let point = gesture.location(in: view)
        let width = max(1, view.bounds.width)
        let height = max(1, view.bounds.height)
        let nx = point.x / width
        let ny = point.y / height

        if preferences.pageTurnStyle != .scroll && ny > 0.15 && ny < 0.85 {
            if nx < 0.26 {
                flipPrevious()
                return
            } else if nx > 0.74 {
                flipNext()
                return
            }
        }
        if nx >= 0.30 && nx <= 0.70 && ny >= 0.28 && ny <= 0.72 {
            onTapCenter?()
        }
    }

    private func hitTestAnnotation(at point: CGPoint, in textView: UITextView) -> AnnotationItem? {
        guard let pos = textView.closestPosition(to: point) else { return nil }
        let localOffset = textView.offset(from: textView.beginningOfDocument, to: pos)
        let globalOffset: Int
        if preferences.pageTurnStyle == .scroll {
            globalOffset = localOffset
        } else if currentPageIndex >= 0 && currentPageIndex < pageRanges.count {
            globalOffset = pageRanges[currentPageIndex].location + localOffset
        } else {
            globalOffset = localOffset
        }

        return annotations.first { ann in
            guard let loc = ann.rangeLocation, let len = ann.rangeLength, len > 0 else { return false }
            return globalOffset >= loc && globalOffset < (loc + len)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    // MARK: - UITextViewDelegate (Selection Context Menu)

    func textView(
        _ textView: UITextView,
        editMenuForTextIn range: NSRange,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard range.length > 0 else {
            return UIMenu(children: suggestedActions)
        }
        let selectedStr = (textView.text as NSString).substring(with: range)
        let baseOffset = (preferences.pageTurnStyle == .scroll)
            ? 0
            : (currentPageIndex < pageRanges.count ? pageRanges[currentPageIndex].location : 0)
        let globalRange = NSRange(location: baseOffset + range.location, length: range.length)

        let highlightAction = UIAction(title: "高亮", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.onSelectionAction?(.highlight, selectedStr, globalRange)
            textView.selectedRange = NSRange(location: 0, length: 0)
        }
        let underlineAction = UIAction(title: "下划线", image: UIImage(systemName: "underline")) { [weak self] _ in
            self?.onSelectionAction?(.underline, selectedStr, globalRange)
            textView.selectedRange = NSRange(location: 0, length: 0)
        }
        let noteAction = UIAction(title: "批注", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
            self?.onSelectionAction?(.note, selectedStr, globalRange)
            textView.selectedRange = NSRange(location: 0, length: 0)
        }
        let tagAction = UIAction(title: "打标签", image: UIImage(systemName: "tag")) { [weak self] _ in
            self?.onSelectionAction?(.tag, selectedStr, globalRange)
            textView.selectedRange = NSRange(location: 0, length: 0)
        }

        let readerMenu = UIMenu(title: "", options: .displayInline, children: [highlightAction, underlineAction, noteAction, tagAction])
        return UIMenu(children: [readerMenu] + suggestedActions)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if preferences.pageTurnStyle == .scroll {
            _ = currentCharOffset()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if preferences.pageTurnStyle == .scroll {
            onOffsetChanged?(currentCharOffset(), 0, 1)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if preferences.pageTurnStyle == .scroll && !decelerate {
            onOffsetChanged?(currentCharOffset(), 0, 1)
        }
    }
}
