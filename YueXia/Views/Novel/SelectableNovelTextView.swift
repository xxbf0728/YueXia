import SwiftUI
import UIKit

enum NovelSelectionAction: Equatable {
    case highlight
    case underline
    case note
    case tag
    case highlightColor(HighlightColor)
}

struct SelectableNovelTextView: UIViewControllerRepresentable {
    let chapterText: String
    var chapterTitle: String? = nil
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
    let onTapAnnotation: (AnnotationItem, CGRect) -> Void
    var onPullBookmarkChanged: (CGFloat, Bool) -> Void = { _, _ in }
    var onPullBookmarkEnded: (CGFloat, Bool) -> Void = { _, _ in }

    func makeUIViewController(context: Context) -> NovelChapterViewController {
        let vc = NovelChapterViewController()
        vc.onTapCenter = onTapCenter
        vc.onRequestPreviousChapter = onRequestPreviousChapter
        vc.onRequestNextChapter = onRequestNextChapter
        vc.onOffsetChanged = onOffsetChanged
        vc.onSelectionAction = onSelectionAction
        vc.onTapAnnotation = onTapAnnotation
        vc.onPullBookmarkChanged = onPullBookmarkChanged
        vc.onPullBookmarkEnded = onPullBookmarkEnded
        vc.configure(
            chapterText: chapterText,
            chapterTitle: chapterTitle,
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
        uiViewController.onPullBookmarkChanged = onPullBookmarkChanged
        uiViewController.onPullBookmarkEnded = onPullBookmarkEnded
        uiViewController.configure(
            chapterText: chapterText,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            targetCharOffset: targetCharOffset,
            annotations: annotations,
            preferences: preferences,
            font: font
        )
    }
}

// MARK: - Helper Views for Paged & Curl Modes

private final class NovelPageCanvasView: UIView {
    let textView: UITextView

    init(delegate: UITextViewDelegate) {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.delegate = delegate
        self.textView = tv
        super.init(frame: .zero)
        addSubview(tv)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class NovelCurlPageViewController: UIViewController {
    let pageIndex: Int
    let textView = UITextView()
    private let margins: UIEdgeInsets

    init(
        pageIndex: Int,
        attributedText: NSAttributedString,
        backgroundColor: UIColor,
        margins: UIEdgeInsets,
        textViewDelegate: UITextViewDelegate
    ) {
        self.pageIndex = pageIndex
        self.margins = margins
        super.init(nibName: nil, bundle: nil)
        view.backgroundColor = backgroundColor

        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.attributedText = attributedText
        textView.tintColor = attributedText.length > 0
            ? (attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            : .label
        textView.delegate = textViewDelegate
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)

        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.topAnchor, constant: margins.top),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margins.left),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margins.right),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -margins.bottom)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Main Chapter View Controller

final class NovelChapterViewController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    var onTapCenter: (() -> Void)?
    var onRequestPreviousChapter: (() -> Void)?
    var onRequestNextChapter: (() -> Void)?
    var onOffsetChanged: ((Int, Int, Int) -> Void)?
    var onSelectionAction: ((NovelSelectionAction, String, NSRange) -> Void)?
    var onTapAnnotation: ((AnnotationItem, CGRect) -> Void)?
    var onPullBookmarkChanged: ((CGFloat, Bool) -> Void)?
    var onPullBookmarkEnded: ((CGFloat, Bool) -> Void)?

    private var chapterText: String = ""
    private var chapterTitle: String?
    private var chapterIndex: Int = -1
    private var hasChapterHeading: Bool = false
    private var annotations: [AnnotationItem] = []
    private var preferences: ReaderPreferences = ReaderPreferences()
    private var font: UIFont = .systemFont(ofSize: 18.5)

    private var fullAttributedText = NSAttributedString()
    private var pageRanges: [NSRange] = [NSRange(location: 0, length: 0)]
    private var currentPageIndex: Int = 0
    private var lastAppliedTargetOffset: Int?
    private var pendingInitialTargetOffset: Int?
    private var lastKnownOffset: Int = 0
    private var lastLayoutSize: CGSize = .zero

    // Scroll Mode
    private let scrollTextView = UITextView()

    // Interactive Paged Mode (Slide / Cover / None)
    private let pageContainer = UIView()
    private lazy var currentPageView = NovelPageCanvasView(delegate: self)
    private lazy var prevPageView = NovelPageCanvasView(delegate: self)
    private lazy var nextPageView = NovelPageCanvasView(delegate: self)
    private var panDirection: Int = 0
    private var isAnimatingPan = false
    private var pageTurnPan: UIPanGestureRecognizer?
    private var pullDownPan: UIPanGestureRecognizer?
    private var isScrollPullBookmarkActive = false

    // Page Curl Mode
    private var curlPageVC: UIPageViewController?
    private weak var activeCurlPageVC: NovelCurlPageViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        setupScrollTextView()
        setupPageContainer()
        setupCurlPageViewController()
        setupGestures()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 40, size.height > 40 else { return }
        if abs(size.width - lastLayoutSize.width) > 1 || abs(size.height - lastLayoutSize.height) > 1 {
            lastLayoutSize = size
            let preserve = pendingInitialTargetOffset ?? currentCharOffset()
            pendingInitialTargetOffset = nil
            rebuildLayout(preserveOffset: preserve)
        } else if let pending = pendingInitialTargetOffset {
            pendingInitialTargetOffset = nil
            jumpToCharOffset(pending)
        } else {
            layoutPagedCanvasFrames()
        }
    }

    func configure(
        chapterText: String,
        chapterTitle: String? = nil,
        chapterIndex: Int,
        targetCharOffset: Int?,
        annotations: [AnnotationItem],
        preferences: ReaderPreferences,
        font: UIFont
    ) {
        let chapterChanged = (self.chapterIndex != chapterIndex) || (self.chapterText != chapterText) || (self.chapterTitle != chapterTitle)
        let styleChanged = (self.preferences.novelFontSize != preferences.novelFontSize)
            || (self.preferences.novelLineSpacing != preferences.novelLineSpacing)
            || (self.preferences.novelParagraphSpacing != preferences.novelParagraphSpacing)
            || (self.preferences.novelLetterSpacing != preferences.novelLetterSpacing)
            || (self.preferences.novelHorizontalMargin != preferences.novelHorizontalMargin)
            || (self.preferences.novelVerticalMargin != preferences.novelVerticalMargin)
            || (self.preferences.novelFirstLineIndent != preferences.novelFirstLineIndent)
            || (self.preferences.novelFontFamily != preferences.novelFontFamily)
            || (self.preferences.activeBackgroundHex != preferences.activeBackgroundHex)
            || (self.preferences.activeTextHex != preferences.activeTextHex)
            || (self.preferences.pageTurnStyle != preferences.pageTurnStyle)
            || (self.preferences.novelUsePageCurl != preferences.novelUsePageCurl)
            || (self.font.fontName != font.fontName)
        let annotationsChanged = (self.annotations != annotations)

        let offsetBefore = chapterChanged ? 0 : currentCharOffset()
        self.chapterText = chapterText
        self.chapterTitle = chapterTitle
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
            if view.bounds.width <= 40 || view.bounds.height <= 40 {
                pendingInitialTargetOffset = desiredOffset
            }
            rebuildLayout(preserveOffset: desiredOffset)
        } else if let targetCharOffset, targetChanged {
            lastAppliedTargetOffset = targetCharOffset
            if view.bounds.width <= 40 || view.bounds.height <= 40 {
                pendingInitialTargetOffset = targetCharOffset
            } else {
                jumpToCharOffset(targetCharOffset)
            }
        }
    }

    // MARK: - Subview Setup

    private func setupScrollTextView() {
        scrollTextView.isEditable = false
        scrollTextView.isSelectable = true
        scrollTextView.backgroundColor = .clear
        scrollTextView.alwaysBounceVertical = true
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
        pageContainer.clipsToBounds = true
        pageContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageContainer)
        NSLayoutConstraint.activate([
            pageContainer.topAnchor.constraint(equalTo: view.topAnchor),
            pageContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        prevPageView.isHidden = true
        nextPageView.isHidden = true
        pageContainer.addSubview(prevPageView)
        pageContainer.addSubview(nextPageView)
        pageContainer.addSubview(currentPageView)
    }

    private func setupCurlPageViewController() {
        let pvc = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal, options: nil)
        pvc.dataSource = self
        pvc.delegate = self
        addChild(pvc)
        pvc.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pvc.view)
        NSLayoutConstraint.activate([
            pvc.view.topAnchor.constraint(equalTo: view.topAnchor),
            pvc.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pvc.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pvc.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        pvc.didMove(toParent: self)

        // Disable UIPageViewController's built-in tap gesture so center-tap & edge-tap are handled cleanly by our tap recognizer
        for gesture in pvc.gestureRecognizers {
            if gesture is UITapGestureRecognizer {
                gesture.isEnabled = false
            }
        }
        pvc.view.isHidden = true
        curlPageVC = pvc
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pageContainer.addGestureRecognizer(pan)
        self.pageTurnPan = pan

        let pullPan = UIPanGestureRecognizer(target: self, action: #selector(handlePullDownPan(_:)))
        pullPan.delegate = self
        pullPan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pullPan)
        self.pullDownPan = pullPan

        pan.require(toFail: pullPan)
        if let pvcGestures = curlPageVC?.gestureRecognizers {
            for g in pvcGestures where g is UIPanGestureRecognizer {
                g.require(toFail: pullPan)
            }
        }

        if let curlView = curlPageVC?.view {
            let boundarySwipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleCurlBoundarySwipeLeft))
            boundarySwipeLeft.direction = .left
            boundarySwipeLeft.delegate = self
            curlView.addGestureRecognizer(boundarySwipeLeft)

            let boundarySwipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleCurlBoundarySwipeRight))
            boundarySwipeRight.direction = .right
            boundarySwipeRight.delegate = self
            curlView.addGestureRecognizer(boundarySwipeRight)
        }
    }

    // MARK: - Layout & Pagination

    private var isScrollMode: Bool {
        !preferences.novelUsePageCurl && preferences.pageTurnStyle == .scroll
    }

    private var isCurlMode: Bool {
        preferences.novelUsePageCurl
    }

    private func pageMargins(forPageIndex pageIndex: Int = 0) -> UIEdgeInsets {
        let headingTopExtra: CGFloat = (pageIndex == 0 && hasChapterHeading) ? 18.0 : 0.0
        return UIEdgeInsets(
            top: CGFloat(preferences.novelVerticalMargin) + headingTopExtra,
            left: CGFloat(preferences.novelHorizontalMargin),
            bottom: CGFloat(preferences.novelVerticalMargin),
            right: CGFloat(preferences.novelHorizontalMargin)
        )
    }

    private func pageTextFrame(forPageIndex pageIndex: Int = currentPageIndexPlaceholder()) -> CGRect {
        let resolvedIndex = pageIndex >= 0 ? pageIndex : currentPageIndex
        let m = pageMargins(forPageIndex: resolvedIndex)
        let b = pageContainer.bounds
        guard b.width > m.left + m.right + 20, b.height > m.top + m.bottom + 20 else { return b }
        return b.inset(by: m)
    }

    private static func currentPageIndexPlaceholder() -> Int { -1 }

    private func layoutPagedCanvasFrames() {
        let bounds = pageContainer.bounds
        let bg = preferences.activeBackgroundUIColor
        let tint = preferences.activeTextUIColor

        let frameForCanvas: [(NovelPageCanvasView, Int)] = [
            (currentPageView, currentPageIndex),
            (prevPageView, max(0, currentPageIndex - 1)),
            (nextPageView, currentPageIndex + 1)
        ]

        for (canvas, pageIdx) in frameForCanvas {
            canvas.backgroundColor = bg
            if canvas.transform == .identity {
                canvas.frame = bounds
            }
            canvas.textView.frame = pageTextFrame(forPageIndex: pageIdx)
            canvas.textView.tintColor = tint
        }
    }

    private func makeHeadingFont(from baseFont: UIFont) -> UIFont {
        let headingSize = baseFont.pointSize + 6.0
        switch preferences.novelFontFamily {
        case .system:
            return UIFont.systemFont(ofSize: headingSize, weight: .semibold)
        case .pingFang:
            return UIFont(name: "PingFangSC-Semibold", size: headingSize)
                ?? UIFont.systemFont(ofSize: headingSize, weight: .semibold)
        case .songti:
            return UIFont(name: "STSongti-SC-Bold", size: headingSize)
                ?? UIFont(name: "Songti SC Bold", size: headingSize)
                ?? boldVariant(of: baseFont, size: headingSize)
        case .yuanti:
            return UIFont(name: "STYuanti-SC-Bold", size: headingSize)
                ?? boldVariant(of: baseFont, size: headingSize)
        case .kaiti:
            return UIFont(name: "STKaitiSC-Bold", size: headingSize)
                ?? boldVariant(of: baseFont, size: headingSize)
        case .custom:
            return boldVariant(of: baseFont, size: headingSize)
        }
    }

    private func boldVariant(of baseFont: UIFont, size: CGFloat) -> UIFont {
        if let descriptor = baseFont.fontDescriptor.withSymbolicTraits(.traitBold) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return UIFont.systemFont(ofSize: size, weight: .semibold)
    }

    private func isChapterHeadingLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 60 else { return false }
        if let chapterTitle {
            let cleanTitle = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTitle.isEmpty,
               cleanTitle != "卷首 / 序言",
               cleanTitle != "正文",
               trimmed == cleanTitle {
                return true
            }
        }
        let pattern = #"^(?:第[0-9一二三四五六七八九十百千万零〇两]+[章回节卷部集篇幕]|(?:Chapter|CHAPTER|Ch\.?)\s*\d+|(?:序章|楔子|引子|前言|尾声|终章|番外|后记|大结局)|[0-9]{1,4}[、\.．]\s*\S)"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    private func buildAttributedText() -> NSAttributedString {
        let text = chapterText.isEmpty ? " " : chapterText
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = CGFloat(preferences.novelLineSpacing)
        paragraphStyle.paragraphSpacing = CGFloat(preferences.novelParagraphSpacing)
        paragraphStyle.alignment = .justified
        paragraphStyle.lineBreakMode = .byWordWrapping
        paragraphStyle.lineBreakStrategy = .standard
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
        let nsText = text as NSString
        let totalLen = attr.length

        // Detect and style chapter heading on the first line
        let firstLineRange = nsText.lineRange(for: NSRange(location: 0, length: 0))
        let firstLineText = nsText.substring(with: firstLineRange).trimmingCharacters(in: .whitespacesAndNewlines)
        hasChapterHeading = isChapterHeadingLine(firstLineText)

        if hasChapterHeading && firstLineRange.length > 0 {
            let headingStyle = NSMutableParagraphStyle()
            headingStyle.firstLineHeadIndent = 0
            headingStyle.headIndent = 0
            headingStyle.alignment = .natural
            headingStyle.lineBreakMode = .byWordWrapping
            headingStyle.paragraphSpacingBefore = 18.0
            headingStyle.paragraphSpacing = 20.0
            headingStyle.lineSpacing = max(4.0, CGFloat(preferences.novelLineSpacing) * 0.65)

            attr.addAttributes([
                .font: makeHeadingFont(from: font),
                .paragraphStyle: headingStyle,
                .foregroundColor: preferences.activeTextUIColor,
                .kern: CGFloat(preferences.novelLetterSpacing)
            ], range: firstLineRange)
        }

        // Give single blank lines a natural breathing-room rhythm without excessive chasm
        let blankLineStyle = NSMutableParagraphStyle()
        blankLineStyle.lineSpacing = 0
        blankLineStyle.paragraphSpacing = CGFloat(preferences.novelParagraphSpacing)
        blankLineStyle.firstLineHeadIndent = 0
        let blankFont = font.withSize(max(10.0, font.pointSize * 0.72))
        var scanLoc = hasChapterHeading ? NSMaxRange(firstLineRange) : 0
        while scanLoc < totalLen {
            let lineRange = nsText.lineRange(for: NSRange(location: scanLoc, length: 0))
            let lineContent = nsText.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
            if lineContent.isEmpty && lineRange.length > 0 {
                attr.addAttributes([
                    .font: blankFont,
                    .paragraphStyle: blankLineStyle
                ], range: lineRange)
            }
            scanLoc = NSMaxRange(lineRange)
        }

        let highlightAlpha: CGFloat = preferences.isActiveThemeDark ? 0.28 : 0.32
        for ann in annotations {
            guard ann.kind.isNovelExcerpt else { continue }
            guard let loc = ann.rangeLocation, let len = ann.rangeLength, len > 0 else { continue }
            guard loc >= 0 && loc < totalLen else { continue }
            let clampedLen = min(len, totalLen - loc)
            let range = NSRange(location: loc, length: clampedLen)
            if ann.kind == .textHighlight {
                attr.addAttribute(.backgroundColor, value: ann.color.uiColor.withAlphaComponent(highlightAlpha), range: range)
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

        scrollTextView.isHidden = !isScrollMode
        pageContainer.isHidden = isScrollMode || isCurlMode
        curlPageVC?.view.isHidden = !isCurlMode

        if isScrollMode {
            let m = pageMargins(forPageIndex: 0)
            scrollTextView.textContainerInset = UIEdgeInsets(top: m.top, left: m.left, bottom: m.bottom + 40, right: m.right)
            scrollTextView.attributedText = fullAttributedText
            scrollTextView.tintColor = preferences.activeTextUIColor
            scrollTextView.layoutIfNeeded()
            jumpToCharOffset(preserveOffset)
            if preserveOffset >= 0 {
                onOffsetChanged?(preserveOffset, 0, 1)
            }
        } else {
            layoutPagedCanvasFrames()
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
            let containerHeight = (ranges.isEmpty && hasChapterHeading)
                ? max(120, availableHeight - 18)
                : availableHeight
            let container = NSTextContainer(size: CGSize(width: availableWidth, height: containerHeight))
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

    // MARK: - Page Display & Pre-rendering

    private func makeCurlPageViewController(at index: Int) -> NovelCurlPageViewController {
        let clamped = max(0, min(index, max(0, pageRanges.count - 1)))
        let range = pageRanges[clamped]
        let slice = fullAttributedText.attributedSubstring(from: range)
        return NovelCurlPageViewController(
            pageIndex: clamped,
            attributedText: slice,
            backgroundColor: preferences.activeBackgroundUIColor,
            margins: pageMargins(forPageIndex: clamped),
            textViewDelegate: self
        )
    }

    private func showPage(at index: Int, animatedDirection: Int = 0) {
        guard !pageRanges.isEmpty else { return }
        let clamped = max(0, min(index, pageRanges.count - 1))
        let range = pageRanges[clamped]
        let slice = fullAttributedText.attributedSubstring(from: range)

        if isCurlMode {
            let vc = makeCurlPageViewController(at: clamped)
            activeCurlPageVC = vc
            let direction: UIPageViewController.NavigationDirection = animatedDirection < 0 ? .reverse : .forward
            let animated = animatedDirection != 0
            curlPageVC?.setViewControllers([vc], direction: direction, animated: animated, completion: nil)
            currentPageIndex = clamped
            lastKnownOffset = range.location
            onOffsetChanged?(range.location, clamped, pageRanges.count)
            return
        }

        if animatedDirection != 0 && preferences.pageTurnStyle != .none {
            let targetView = (animatedDirection > 0) ? nextPageView : prevPageView
            targetView.textView.attributedText = slice
            targetView.backgroundColor = preferences.activeBackgroundUIColor
            targetView.frame = pageContainer.bounds
            targetView.textView.frame = pageTextFrame(forPageIndex: clamped)
            targetView.isHidden = false

            let outgoing = currentPageView
            let width = max(1, pageContainer.bounds.width)

            if preferences.pageTurnStyle == .cover {
                if animatedDirection > 0 {
                    pageContainer.bringSubviewToFront(targetView)
                    targetView.transform = CGAffineTransform(translationX: width, y: 0)
                } else {
                    targetView.transform = .identity
                    pageContainer.sendSubviewToBack(targetView)
                    pageContainer.bringSubviewToFront(outgoing)
                }
                isAnimatingPan = true
                UIView.animate(withDuration: 0.24, delay: 0, options: .curveEaseOut) {
                    if animatedDirection > 0 {
                        targetView.transform = .identity
                    } else {
                        outgoing.transform = CGAffineTransform(translationX: width, y: 0)
                    }
                } completion: { _ in
                    outgoing.transform = .identity
                    outgoing.isHidden = true
                    self.rotatePageViews(incoming: targetView, direction: animatedDirection)
                    self.isAnimatingPan = false
                    self.preRenderAdjacentPages()
                }
            } else {
                // Slide horizontal transition
                pageContainer.bringSubviewToFront(targetView)
                let offset = CGFloat(animatedDirection) * width
                targetView.transform = CGAffineTransform(translationX: offset, y: 0)
                isAnimatingPan = true
                UIView.animate(withDuration: 0.24, delay: 0, options: .curveEaseOut) {
                    targetView.transform = .identity
                    outgoing.transform = CGAffineTransform(translationX: -offset, y: 0)
                } completion: { _ in
                    outgoing.transform = .identity
                    outgoing.isHidden = true
                    self.rotatePageViews(incoming: targetView, direction: animatedDirection)
                    self.isAnimatingPan = false
                    self.preRenderAdjacentPages()
                }
            }
        } else {
            currentPageView.transform = .identity
            currentPageView.isHidden = false
            currentPageView.backgroundColor = preferences.activeBackgroundUIColor
            currentPageView.frame = pageContainer.bounds
            currentPageView.textView.frame = pageTextFrame(forPageIndex: clamped)
            currentPageView.textView.attributedText = slice
            prevPageView.isHidden = true
            nextPageView.isHidden = true
        }

        currentPageIndex = clamped
        lastKnownOffset = range.location
        onOffsetChanged?(range.location, clamped, pageRanges.count)

        if animatedDirection == 0 || preferences.pageTurnStyle == .none {
            preRenderAdjacentPages()
        }
    }

    private func rotatePageViews(incoming: NovelPageCanvasView, direction: Int) {
        if direction > 0 {
            let oldCurrent = currentPageView
            let oldPrev = prevPageView
            currentPageView = incoming
            prevPageView = oldCurrent
            nextPageView = oldPrev
        } else {
            let oldCurrent = currentPageView
            let oldNext = nextPageView
            currentPageView = incoming
            nextPageView = oldCurrent
            prevPageView = oldNext
        }
    }

    private func preRenderAdjacentPages() {
        guard !isScrollMode && !isCurlMode else { return }
        let bounds = pageContainer.bounds
        let bg = preferences.activeBackgroundUIColor

        if currentPageIndex > 0 {
            let prevIndex = currentPageIndex - 1
            let prevRange = pageRanges[prevIndex]
            prevPageView.backgroundColor = bg
            prevPageView.transform = .identity
            prevPageView.frame = bounds
            prevPageView.textView.frame = pageTextFrame(forPageIndex: prevIndex)
            prevPageView.textView.attributedText = fullAttributedText.attributedSubstring(from: prevRange)
            prevPageView.isHidden = true
        } else {
            prevPageView.isHidden = true
        }

        if currentPageIndex + 1 < pageRanges.count {
            let nextIndex = currentPageIndex + 1
            let nextRange = pageRanges[nextIndex]
            nextPageView.backgroundColor = bg
            nextPageView.transform = .identity
            nextPageView.frame = bounds
            nextPageView.textView.frame = pageTextFrame(forPageIndex: nextIndex)
            nextPageView.textView.attributedText = fullAttributedText.attributedSubstring(from: nextRange)
            nextPageView.isHidden = true
        } else {
            nextPageView.isHidden = true
        }
    }

    private func jumpToCharOffset(_ offset: Int) {
        if isScrollMode {
            if offset < 0 {
                let endOffset = max(0, fullAttributedText.length - 1)
                lastKnownOffset = endOffset
                DispatchQueue.main.async {
                    let bottomY = max(0, self.scrollTextView.contentSize.height - self.scrollTextView.bounds.height)
                    self.scrollTextView.setContentOffset(CGPoint(x: 0, y: bottomY), animated: false)
                }
                onOffsetChanged?(endOffset, 0, 1)
                return
            }
            let clamped = max(0, min(offset, max(0, fullAttributedText.length - 1)))
            lastKnownOffset = clamped
            DispatchQueue.main.async {
                self.scrollTextView.scrollRangeToVisible(NSRange(location: clamped, length: 1))
            }
            return
        }

        if offset < 0 {
            let lastIndex = max(0, pageRanges.count - 1)
            showPage(at: lastIndex, animatedDirection: 0)
            return
        }

        if let idx = pageRanges.firstIndex(where: { offset >= $0.location && offset < NSMaxRange($0) }) {
            showPage(at: idx, animatedDirection: 0)
        } else {
            showPage(at: 0, animatedDirection: 0)
        }
    }

    private func currentCharOffset() -> Int {
        if isScrollMode {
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

    @objc private func handleCurlBoundarySwipeLeft() {
        guard isCurlMode, currentPageIndex >= pageRanges.count - 1 else { return }
        onRequestNextChapter?()
    }

    @objc private func handleCurlBoundarySwipeRight() {
        guard isCurlMode, currentPageIndex == 0 else { return }
        onRequestPreviousChapter?()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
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

            // Chapter boundary handling
            if panDirection == 1 && currentPageIndex >= pageRanges.count - 1 {
                isAnimatingPan = true
                UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseOut) {
                    self.currentPageView.transform = .identity
                } completion: { _ in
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
                } completion: { _ in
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
                } completion: { _ in
                    outgoing.transform = .identity
                    targetView.transform = .identity
                    if shouldCommit {
                        outgoing.isHidden = true
                        self.rotatePageViews(incoming: targetView, direction: 1)
                        self.currentPageIndex += 1
                        let range = self.pageRanges[self.currentPageIndex]
                        self.lastKnownOffset = range.location
                        self.onOffsetChanged?(range.location, self.currentPageIndex, self.pageRanges.count)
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
                } completion: { _ in
                    outgoing.transform = .identity
                    targetView.transform = .identity
                    if shouldCommit {
                        outgoing.isHidden = true
                        self.rotatePageViews(incoming: targetView, direction: -1)
                        self.currentPageIndex -= 1
                        let range = self.pageRanges[self.currentPageIndex]
                        self.lastKnownOffset = range.location
                        self.onOffsetChanged?(range.location, self.currentPageIndex, self.pageRanges.count)
                        self.preRenderAdjacentPages()
                    } else {
                        targetView.isHidden = true
                    }
                    self.isAnimatingPan = false
                }
            } else {
                currentPageView.transform = .identity
                prevPageView.isHidden = true
                nextPageView.isHidden = true
            }

        default:
            break
        }
    }

    private func activeTextViewForInteraction() -> UITextView {
        if isScrollMode { return scrollTextView }
        if isCurlMode, let curlTV = activeCurlPageVC?.textView { return curlTV }
        return currentPageView.textView
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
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
            globalOffset = pageRanges[currentPageIndex].location + localOffset
        } else {
            globalOffset = localOffset
        }

        return annotations.first { ann in
            guard ann.kind == .textHighlight || ann.kind == .textUnderline else { return false }
            guard let loc = ann.rangeLocation, let len = ann.rangeLength, len > 0 else { return false }
            return globalOffset >= loc && globalOffset < (loc + len)
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    @objc private func handlePullDownPan(_ gesture: UIPanGestureRecognizer) {
        let distance = max(0, gesture.translation(in: view).y)
        switch gesture.state {
        case .began, .changed:
            onPullBookmarkChanged?(distance, false)
        case .ended:
            onPullBookmarkEnded?(distance, true)
        case .cancelled, .failed:
            onPullBookmarkEnded?(0, false)
        default:
            break
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pullDownPan {
            guard !isScrollMode && !isAnimatingPan else { return false }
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

    // MARK: - UIPageViewControllerDataSource & UIPageViewControllerDelegate

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let vc = viewController as? NovelCurlPageViewController else { return nil }
        guard vc.pageIndex > 0 else { return nil }
        return makeCurlPageViewController(at: vc.pageIndex - 1)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let vc = viewController as? NovelCurlPageViewController else { return nil }
        guard vc.pageIndex + 1 < pageRanges.count else { return nil }
        return makeCurlPageViewController(at: vc.pageIndex + 1)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let currentVC = pageViewController.viewControllers?.first as? NovelCurlPageViewController else { return }
        activeCurlPageVC = currentVC
        let idx = currentVC.pageIndex
        guard idx >= 0 && idx < pageRanges.count else { return }
        currentPageIndex = idx
        let range = pageRanges[idx]
        lastKnownOffset = range.location
        onOffsetChanged?(range.location, idx, pageRanges.count)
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
        let baseOffset = isScrollMode
            ? 0
            : (currentPageIndex < pageRanges.count ? pageRanges[currentPageIndex].location : 0)
        let globalRange = NSRange(location: baseOffset + range.location, length: range.length)

        let highlightAction = UIAction(title: "高亮", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.onSelectionAction?(.highlight, selectedStr, globalRange)
            textView.selectedRange = NSRange(location: 0, length: 0)
        }
        let noteAction = UIAction(title: "写笔记", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
            self?.onSelectionAction?(.note, selectedStr, globalRange)
            textView.selectedRange = NSRange(location: 0, length: 0)
        }

        let readerMenu = UIMenu(title: "", options: .displayInline, children: [highlightAction, noteAction])
        return UIMenu(children: [readerMenu] + suggestedActions)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isScrollPullBookmarkActive = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if isScrollMode {
            _ = currentCharOffset()
            if scrollView.isTracking {
                let pull = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
                if pull > 4 {
                    isScrollPullBookmarkActive = true
                    onPullBookmarkChanged?(pull, true)
                } else if isScrollPullBookmarkActive {
                    isScrollPullBookmarkActive = false
                    onPullBookmarkChanged?(0, true)
                }
            }
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if isScrollMode {
            onOffsetChanged?(currentCharOffset(), 0, 1)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if isScrollMode && isScrollPullBookmarkActive {
            let pull = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
            isScrollPullBookmarkActive = false
            onPullBookmarkEnded?(pull, true)
        }
        if isScrollMode && !decelerate {
            onOffsetChanged?(currentCharOffset(), 0, 1)
        }
    }
}
