import SwiftUI
import UIKit

enum NovelSelectionAction: Equatable {
    case highlight
    case underline
    case note
    case tag
    case highlightColor(HighlightColor)
}

struct NovelPageChromeInfo: Equatable {
    let showHeaderFooter: Bool
    let isChromeHidden: Bool
    let bookTitle: String
    let chapterTitle: String
    let timeText: String
    let batterySymbolName: String
    let isBookmarked: Bool
    let footerProgressMode: NovelFooterProgressMode
    let chapterIndex: Int
    let totalChapters: Int
    var projection: NovelTextProjection? = nil
    let totalBookChars: Int
    let currentChapterChars: Int
    let headerFooterUIColor: UIColor

    static let empty = NovelPageChromeInfo(
        showHeaderFooter: false,
        isChromeHidden: false,
        bookTitle: "",
        chapterTitle: "",
        timeText: "",
        batterySymbolName: "battery.100",
        isBookmarked: false,
        footerProgressMode: .bookPercentage,
        chapterIndex: 0,
        totalChapters: 1,
        totalBookChars: 1,
        currentChapterChars: 1,
        headerFooterUIColor: .secondaryLabel
    )
}

struct SelectableNovelTextView: UIViewControllerRepresentable {
    let chapterText: String
    var chapterTitle: String? = nil
    let chapterIndex: Int
    let targetCharOffset: Int?
    var targetPageIndex: Int? = nil
    var navigationToken: UUID = UUID()
    let annotations: [AnnotationItem]
    let preferences: ReaderPreferences
    let font: UIFont
    var chromeInfo: NovelPageChromeInfo = .empty
    let onTapCenter: () -> Void
    let onRequestPreviousChapter: () -> Void
    let onRequestNextChapter: () -> Void
    let onOffsetChanged: (Int, Int, Int, NSRange?) -> Void
    let onSelectionAction: (NovelSelectionAction, String, NSRange) -> Void
    let onTapAnnotation: (AnnotationItem, CGRect) -> Void
    var isBookmarkedHere: Bool = false
    var onToggleBookmark: () -> Void = {}
    var layoutCache: NovelChapterLayoutCache? = nil
    var adjacentChapterProvider: ((Int) -> NovelAdjacentChapterPayload?)? = nil

    func makeUIViewController(context: Context) -> NovelChapterViewController {
        let vc = NovelChapterViewController()
        vc.layoutCache = layoutCache
        vc.adjacentChapterProvider = adjacentChapterProvider
        vc.onTapCenter = onTapCenter
        vc.onRequestPreviousChapter = onRequestPreviousChapter
        vc.onRequestNextChapter = onRequestNextChapter
        vc.onOffsetChanged = onOffsetChanged
        vc.onSelectionAction = onSelectionAction
        vc.onTapAnnotation = onTapAnnotation
        vc.onToggleBookmark = onToggleBookmark
        vc.configure(
            chapterText: chapterText,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            targetCharOffset: targetCharOffset,
            targetPageIndex: targetPageIndex,
            navigationToken: navigationToken,
            annotations: annotations,
            preferences: preferences,
            font: font,
            chromeInfo: chromeInfo,
            isBookmarkedHere: isBookmarkedHere
        )
        return vc
    }

    func updateUIViewController(_ uiViewController: NovelChapterViewController, context: Context) {
        uiViewController.layoutCache = layoutCache
        uiViewController.adjacentChapterProvider = adjacentChapterProvider
        uiViewController.onTapCenter = onTapCenter
        uiViewController.onRequestPreviousChapter = onRequestPreviousChapter
        uiViewController.onRequestNextChapter = onRequestNextChapter
        uiViewController.onOffsetChanged = onOffsetChanged
        uiViewController.onSelectionAction = onSelectionAction
        uiViewController.onTapAnnotation = onTapAnnotation
        uiViewController.onToggleBookmark = onToggleBookmark
        uiViewController.configure(
            chapterText: chapterText,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            targetCharOffset: targetCharOffset,
            targetPageIndex: targetPageIndex,
            navigationToken: navigationToken,
            annotations: annotations,
            preferences: preferences,
            font: font,
            chromeInfo: chromeInfo,
            isBookmarkedHere: isBookmarkedHere
        )
    }

    static func dismantleUIViewController(_ uiViewController: NovelChapterViewController, coordinator: ()) {
        uiViewController.cancelAdjacentLayoutPreheat()
        uiViewController.adjacentChapterProvider = nil
        uiViewController.layoutCache?.clear()
        uiViewController.onTapCenter = nil
        uiViewController.onRequestPreviousChapter = nil
        uiViewController.onRequestNextChapter = nil
        uiViewController.onOffsetChanged = nil
        uiViewController.onSelectionAction = nil
        uiViewController.onTapAnnotation = nil
        uiViewController.onToggleBookmark = nil
    }
}

// MARK: - Main Chapter View Controller

final class NovelChapterViewController: UIViewController {
    var onTapCenter: (() -> Void)?
    var onRequestPreviousChapter: (() -> Void)?
    var onRequestNextChapter: (() -> Void)?
    var onOffsetChanged: ((Int, Int, Int, NSRange?) -> Void)?
    var onSelectionAction: ((NovelSelectionAction, String, NSRange) -> Void)?
    var onTapAnnotation: ((AnnotationItem, CGRect) -> Void)?
    var onToggleBookmark: (() -> Void)?

    var chapterText: String = ""
    var chapterTitle: String?
    var chapterIndex: Int = -1
    var hasChapterHeading: Bool = false
    var layoutCache: NovelChapterLayoutCache?
    var adjacentChapterProvider: ((Int) -> NovelAdjacentChapterPayload?)?
    var adjacentPreheatTask: Task<Void, Never>?
    static let paginationQueue = DispatchQueue(label: "com.yuexia.novel.pagination", qos: .utility)
    var annotations: [AnnotationItem] = []
    var preferences: ReaderPreferences = ReaderPreferences()
    var font: UIFont = .systemFont(ofSize: 17.5)
    var chromeInfo: NovelPageChromeInfo = .empty
    var isBookmarkedHere: Bool = false
    var cachedCurlSafeAreaInsets: UIEdgeInsets = .zero
    var isCurlTransitioning = false
    var curlTransitionBeganAt: TimeInterval = 0

    var isCurlTransitionActive: Bool {
        guard isCurlTransitioning else { return false }
        if ProcessInfo.processInfo.systemUptime - curlTransitionBeganAt > 1.2 {
            isCurlTransitioning = false
            return false
        }
        return true
    }

    var fullAttributedText = NSAttributedString()
    var pageRanges: [NSRange] = [NSRange(location: 0, length: 0)]
    var currentPageIndex: Int = 0
    private var lastAppliedTargetOffset: Int?
    private var lastNavigationToken: UUID?
    private var pendingInitialTargetOffset: Int?
    var lastKnownOffset: Int = 0
    private var lastLayoutSize: CGSize = .zero
    private var isConfiguringFromSwiftUI = false

    // Scroll Mode
    let scrollTextView = UITextView(usingTextLayoutManager: false)

    // Interactive Paged Mode (Slide / Cover / None)
    let pageContainer = UIView()
    lazy var currentPageView = NovelPageCanvasView(delegate: self)
    lazy var prevPageView = NovelPageCanvasView(delegate: self)
    lazy var nextPageView = NovelPageCanvasView(delegate: self)
    var panDirection: Int = 0
    var isAnimatingPan = false
    var tapGesture: UITapGestureRecognizer?
    var pageTurnPan: UIPanGestureRecognizer?
    var pullDownPan: UIPanGestureRecognizer?
    var isScrollPullBookmarkActive = false

    // Page Curl Mode
    var curlPageVC: UIPageViewController?
    weak var activeCurlPageVC: NovelCurlPageViewController?

    // 120Hz UIKit Pull-to-Bookmark Banner
    let pullBookmarkBannerView = NovelPullBookmarkBannerView()
    let pullBookmarkThreshold: CGFloat = 68
    let pullHapticGenerator = UIImpactFeedbackGenerator(style: .light)
    var isPullBookmarkArmed = false

    deinit {
        adjacentPreheatTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = true

        setupScrollTextView()
        setupPageContainer()
        setupCurlPageViewController()
        setupPullBookmarkBanner()
        setupGestures()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        guard isCurlMode else { return }
        let raw = view.safeAreaInsets
        let merged = UIEdgeInsets(
            top: max(cachedCurlSafeAreaInsets.top, raw.top),
            left: max(cachedCurlSafeAreaInsets.left, raw.left),
            bottom: max(cachedCurlSafeAreaInsets.bottom, raw.bottom),
            right: max(cachedCurlSafeAreaInsets.right, raw.right)
        )
        if merged != cachedCurlSafeAreaInsets {
            cachedCurlSafeAreaInsets = merged
            let preserve = pendingInitialTargetOffset ?? currentCharOffset()
            pendingInitialTargetOffset = nil
            rebuildLayout(preserveOffset: preserve)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 40, size.height > 40 else { return }
        if abs(size.width - lastLayoutSize.width) > 1 || abs(size.height - lastLayoutSize.height) > 1 {
            lastLayoutSize = size
            cachedCurlSafeAreaInsets = view.safeAreaInsets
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
        targetPageIndex: Int? = nil,
        navigationToken: UUID = UUID(),
        annotations: [AnnotationItem],
        preferences: ReaderPreferences,
        font: UIFont,
        chromeInfo: NovelPageChromeInfo = .empty,
        isBookmarkedHere: Bool = false
    ) {
        isConfiguringFromSwiftUI = true
        defer { isConfiguringFromSwiftUI = false }

        let chapterIndexChanged = (self.chapterIndex != chapterIndex)
        let chapterChanged = chapterIndexChanged || (self.chapterText != chapterText) || (self.chapterTitle != chapterTitle)
        let styleChanged = (self.preferences.novelFontSize != preferences.novelFontSize)
            || (self.preferences.novelLineSpacing != preferences.novelLineSpacing)
            || (self.preferences.novelParagraphSpacing != preferences.novelParagraphSpacing)
            || (self.preferences.novelLetterSpacing != preferences.novelLetterSpacing)
            || (self.preferences.novelHorizontalMargin != preferences.novelHorizontalMargin)
            || (self.preferences.novelVerticalMargin != preferences.novelVerticalMargin)
            || (self.preferences.novelFirstLineIndent != preferences.novelFirstLineIndent)
            || (self.preferences.novelFontFamily != preferences.novelFontFamily)
            || (NovelTextProcessingSignature(preferences: self.preferences) != NovelTextProcessingSignature(preferences: preferences))
            || (self.preferences.activeBackgroundHex != preferences.activeBackgroundHex)
            || (self.preferences.activeTextHex != preferences.activeTextHex)
            || (self.preferences.pageTurnStyle != preferences.pageTurnStyle)
            || (self.preferences.enablePaperTexture != preferences.enablePaperTexture)
            || (self.font.fontName != font.fontName)
            || (self.chromeInfo.showHeaderFooter != chromeInfo.showHeaderFooter)
        let annotationsChanged = (self.annotations.filter(\.kind.isNovelExcerpt) != annotations.filter(\.kind.isNovelExcerpt))
        let chromeChanged = (self.chromeInfo != chromeInfo)
        let bookmarkStateChanged = (self.isBookmarkedHere != isBookmarkedHere)
        let navigationTokenChanged = (lastNavigationToken != nil && lastNavigationToken != navigationToken)
        lastNavigationToken = navigationToken

        let offsetBefore = chapterChanged ? 0 : currentCharOffset()
        self.chapterText = chapterText
        self.chapterTitle = chapterTitle
        self.chapterIndex = chapterIndex
        self.annotations = annotations
        self.preferences = preferences
        self.font = font
        self.chromeInfo = chromeInfo

        if bookmarkStateChanged {
            self.isBookmarkedHere = isBookmarkedHere
            pullBookmarkBannerView.updateState(
                isBookmarked: isBookmarkedHere,
                armed: isPullBookmarkArmed,
                accentColor: view.tintColor ?? .tintColor,
                force: true
            )
        }
        if chromeInfo.isChromeHidden && (!pullBookmarkBannerView.isHidden || isPullBookmarkArmed) {
            finishPullBookmark(shouldToggle: false)
        }

        if chapterChanged {
            lastAppliedTargetOffset = nil
            lastKnownOffset = 0
            currentPageIndex = 0
        }

        let isExplicitPageJump = !isScrollMode && navigationTokenChanged && (targetPageIndex != nil) && !chapterChanged
        let hasPendingPageJump = !isScrollMode && (targetPageIndex != nil) && !chapterChanged
        let targetChanged = !hasPendingPageJump && (targetCharOffset != nil && (targetCharOffset != lastAppliedTargetOffset || navigationTokenChanged))
        if chapterChanged || targetChanged {
            lastAppliedTargetOffset = targetCharOffset
        }

        if chapterChanged || styleChanged || annotationsChanged {
            let prioritizeStyle = styleChanged && !chapterIndexChanged
            if isExplicitPageJump, let targetPageIndex {
                if view.bounds.width <= 40 || view.bounds.height <= 40 {
                    pendingInitialTargetOffset = offsetBefore
                }
                rebuildLayout(preserveOffset: offsetBefore, preservePageIndex: targetPageIndex, prioritizeStyleRefresh: prioritizeStyle)
                lastAppliedTargetOffset = lastKnownOffset
            } else {
                let desiredOffset: Int
                if chapterChanged || targetChanged {
                    desiredOffset = targetCharOffset ?? offsetBefore
                } else {
                    desiredOffset = offsetBefore
                }
                if view.bounds.width <= 40 || view.bounds.height <= 40 {
                    pendingInitialTargetOffset = desiredOffset
                }
                rebuildLayout(preserveOffset: desiredOffset, prioritizeStyleRefresh: prioritizeStyle)
            }
        } else if isExplicitPageJump, let targetPageIndex {
            if view.bounds.width <= 40 || view.bounds.height <= 40 {
                if let targetCharOffset {
                    pendingInitialTargetOffset = targetCharOffset
                }
            } else {
                showPage(at: targetPageIndex, animatedDirection: 0)
                lastAppliedTargetOffset = lastKnownOffset
            }
        } else if let targetCharOffset, targetChanged {
            lastAppliedTargetOffset = targetCharOffset
            if view.bounds.width <= 40 || view.bounds.height <= 40 {
                pendingInitialTargetOffset = targetCharOffset
            } else {
                jumpToCharOffset(targetCharOffset)
            }
        } else if (chromeChanged || bookmarkStateChanged) && isCurlMode {
            activeCurlPageVC?.applyChrome(
                chromeInfo,
                progressText: footerProgressText(forPageIndex: currentPageIndex),
                isBookmarked: isBookmarkedHere,
                animated: true
            )
        }
    }

    func notifyOffsetChanged(offset: Int, page: Int, total: Int) {
        let clampedOffset = max(0, offset)
        lastAppliedTargetOffset = clampedOffset
        let range = !isScrollMode && pageRanges.indices.contains(page) ? pageRanges[page] : nil
        if isConfiguringFromSwiftUI {
            let token = lastNavigationToken
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastNavigationToken == token, self.lastAppliedTargetOffset == clampedOffset else { return }
                self.onOffsetChanged?(clampedOffset, page, total, range)
            }
        } else {
            onOffsetChanged?(clampedOffset, page, total, range)
        }
    }

    // MARK: - Subview Setup

    private func setupScrollTextView() {
        scrollTextView.clipsToBounds = true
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
        let options: [UIPageViewController.OptionsKey: Any] = [
            .spineLocation: NSNumber(value: UIPageViewController.SpineLocation.min.rawValue)
        ]
        let pvc = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal, options: options)
        pvc.isDoubleSided = true
        pvc.dataSource = self
        pvc.delegate = self
        pvc.overrideUserInterfaceStyle = preferences.isActiveThemeDark ? .dark : .light
        pvc.view.backgroundColor = preferences.activeBackgroundUIColor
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

    private func setupPullBookmarkBanner() {
        pullBookmarkBannerView.isHidden = true
        pullBookmarkBannerView.alpha = 0
        pullBookmarkBannerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pullBookmarkBannerView)
        NSLayoutConstraint.activate([
            pullBookmarkBannerView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pullBookmarkBannerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8)
        ])
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        self.tapGesture = tap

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

}