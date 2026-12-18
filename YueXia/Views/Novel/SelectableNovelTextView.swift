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
    let onOffsetChanged: (Int, Int, Int) -> Void // (charOffset, pageInChapter, totalPagesInChapter)
    let onSelectionAction: (NovelSelectionAction, String, NSRange) -> Void
    let onTapAnnotation: (AnnotationItem, CGRect) -> Void
    var isBookmarkedHere: Bool = false
    var onToggleBookmark: () -> Void = {}

    func makeUIViewController(context: Context) -> NovelChapterViewController {
        let vc = NovelChapterViewController()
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
        uiViewController.onTapCenter = nil
        uiViewController.onRequestPreviousChapter = nil
        uiViewController.onRequestNextChapter = nil
        uiViewController.onOffsetChanged = nil
        uiViewController.onSelectionAction = nil
        uiViewController.onTapAnnotation = nil
        uiViewController.onToggleBookmark = nil
    }
}

// MARK: - Helper Views for Paged & Curl Modes

private final class NovelPageCanvasView: UIView {
    private let paperTextureView = UIView()
    let textView: UITextView

    init(delegate: UITextViewDelegate) {
        let tv = UITextView(usingTextLayoutManager: false)
        tv.clipsToBounds = true
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.delegate = delegate
        self.textView = tv
        super.init(frame: .zero)
        paperTextureView.isOpaque = false
        paperTextureView.isUserInteractionEnabled = false
        paperTextureView.isHidden = true
        addSubview(paperTextureView)
        addSubview(tv)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        paperTextureView.frame = bounds
    }

    func applyPaperTexture(enabled: Bool, isDarkTheme: Bool) {
        paperTextureView.isHidden = !enabled
        paperTextureView.backgroundColor = enabled
            ? UIColor(patternImage: PaperTextureGenerator.tileImage(isDark: isDarkTheme))
            : nil
    }
}

private final class NovelCurlPageViewController: UIViewController {
    let pageIndex: Int
    private let paperTextureView = UIView()
    let textView = UITextView(usingTextLayoutManager: false)
    private let headerRow = UIView()
    private let footerRow = UIView()
    private let bookTitleLabel = UILabel()
    private let rightHeaderStack = UIStackView()
    private let bookmarkImageView = UIImageView()
    private let timeLabel = UILabel()
    private let batteryImageView = UIImageView()
    private let chapterTitleLabel = UILabel()
    private let progressLabel = UILabel()

    init(
        pageIndex: Int,
        attributedText: NSAttributedString,
        backgroundColor: UIColor,
        isDarkTheme: Bool,
        enablePaperTexture: Bool,
        margins: UIEdgeInsets,
        safeAreaInsets: UIEdgeInsets,
        chromeInfo: NovelPageChromeInfo,
        progressText: String,
        isBookmarked: Bool,
        textViewDelegate: UITextViewDelegate
    ) {
        self.pageIndex = pageIndex
        super.init(nibName: nil, bundle: nil)

        overrideUserInterfaceStyle = isDarkTheme ? .dark : .light
        view.isOpaque = true
        view.backgroundColor = backgroundColor

        paperTextureView.isOpaque = false
        paperTextureView.isUserInteractionEnabled = false
        paperTextureView.isHidden = !enablePaperTexture
        if enablePaperTexture {
            paperTextureView.backgroundColor = UIColor(patternImage: PaperTextureGenerator.tileImage(isDark: isDarkTheme))
        }
        paperTextureView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(paperTextureView)
        NSLayoutConstraint.activate([
            paperTextureView.topAnchor.constraint(equalTo: view.topAnchor),
            paperTextureView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            paperTextureView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            paperTextureView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        textView.clipsToBounds = true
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

        setupChromeRows(margins: margins, safeAreaInsets: safeAreaInsets)
        applyChrome(chromeInfo, progressText: progressText, isBookmarked: isBookmarked, animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupChromeRows(margins: UIEdgeInsets, safeAreaInsets: UIEdgeInsets) {
        let chromeFont = UIFont.systemFont(ofSize: 12.5, weight: .regular)
        let digitFont = UIFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)

        headerRow.isUserInteractionEnabled = false
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerRow)

        footerRow.isUserInteractionEnabled = false
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footerRow)

        bookTitleLabel.font = chromeFont
        bookTitleLabel.lineBreakMode = .byTruncatingTail
        bookTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(bookTitleLabel)

        let bookmarkConfig = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        bookmarkImageView.image = UIImage(systemName: "bookmark.fill", withConfiguration: bookmarkConfig)
        bookmarkImageView.tintColor = UIColor(red: 0.85, green: 0.34, blue: 0.30, alpha: 1.0)
        bookmarkImageView.contentMode = .scaleAspectFit
        bookmarkImageView.setContentCompressionResistancePriority(.required, for: .horizontal)
        bookmarkImageView.setContentHuggingPriority(.required, for: .horizontal)

        timeLabel.font = digitFont
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)

        batteryImageView.contentMode = .scaleAspectFit
        batteryImageView.setContentCompressionResistancePriority(.required, for: .horizontal)
        batteryImageView.setContentHuggingPriority(.required, for: .horizontal)

        rightHeaderStack.axis = .horizontal
        rightHeaderStack.alignment = .center
        rightHeaderStack.spacing = 5
        rightHeaderStack.translatesAutoresizingMaskIntoConstraints = false
        rightHeaderStack.addArrangedSubview(bookmarkImageView)
        rightHeaderStack.addArrangedSubview(timeLabel)
        rightHeaderStack.addArrangedSubview(batteryImageView)
        rightHeaderStack.setCustomSpacing(6, after: bookmarkImageView)
        headerRow.addSubview(rightHeaderStack)

        chapterTitleLabel.font = chromeFont
        chapterTitleLabel.lineBreakMode = .byTruncatingTail
        chapterTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        footerRow.addSubview(chapterTitleLabel)

        progressLabel.font = digitFont
        progressLabel.textAlignment = .right
        progressLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        progressLabel.setContentHuggingPriority(.required, for: .horizontal)
        progressLabel.translatesAutoresizingMaskIntoConstraints = false
        footerRow.addSubview(progressLabel)

        let topOffset = max(safeAreaInsets.top, 6)
        let bottomOffset = max(safeAreaInsets.bottom, 6)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: view.topAnchor, constant: topOffset),
            headerRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margins.left),
            headerRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margins.right),
            headerRow.heightAnchor.constraint(equalToConstant: 26),

            bookTitleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            bookTitleLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            bookTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: rightHeaderStack.leadingAnchor, constant: -12),

            rightHeaderStack.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            rightHeaderStack.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),

            footerRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -bottomOffset),
            footerRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margins.left),
            footerRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margins.right),
            footerRow.heightAnchor.constraint(equalToConstant: 26),

            chapterTitleLabel.leadingAnchor.constraint(equalTo: footerRow.leadingAnchor),
            chapterTitleLabel.centerYAnchor.constraint(equalTo: footerRow.centerYAnchor),
            chapterTitleLabel.widthAnchor.constraint(lessThanOrEqualTo: footerRow.widthAnchor, multiplier: 0.72),
            chapterTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: progressLabel.leadingAnchor, constant: -8),

            progressLabel.trailingAnchor.constraint(equalTo: footerRow.trailingAnchor),
            progressLabel.centerYAnchor.constraint(equalTo: footerRow.centerYAnchor)
        ])
    }

    func applyChrome(_ chrome: NovelPageChromeInfo, progressText: String, isBookmarked: Bool, animated: Bool) {
        let color = chrome.headerFooterUIColor
        bookTitleLabel.text = chrome.bookTitle
        bookTitleLabel.textColor = color
        bookmarkImageView.isHidden = !isBookmarked
        timeLabel.text = chrome.timeText
        timeLabel.textColor = color
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 12.5, weight: .regular)
        batteryImageView.image = UIImage(systemName: chrome.batterySymbolName, withConfiguration: symbolConfig)
        batteryImageView.tintColor = color

        chapterTitleLabel.text = chrome.chapterTitle
        chapterTitleLabel.textColor = color
        progressLabel.text = progressText
        progressLabel.textColor = color

        headerRow.isHidden = !chrome.showHeaderFooter
        footerRow.isHidden = !chrome.showHeaderFooter

        let targetAlpha: CGFloat = chrome.isChromeHidden ? 0 : 1
        if animated {
            UIView.animate(withDuration: 0.2) {
                self.headerRow.alpha = targetAlpha
                self.footerRow.alpha = targetAlpha
            }
        } else {
            headerRow.alpha = targetAlpha
            footerRow.alpha = targetAlpha
        }
    }
}

private final class NovelCurlBackPageViewController: UIViewController {
    let pageIndex: Int
    private let paperTextureView = UIView()
    private let mirrorContainer = UIView()

    init(
        pageIndex: Int,
        attributedText: NSAttributedString,
        backgroundColor: UIColor,
        isDarkTheme: Bool,
        enablePaperTexture: Bool,
        margins: UIEdgeInsets,
        safeAreaInsets: UIEdgeInsets,
        chromeInfo: NovelPageChromeInfo,
        progressText: String
    ) {
        self.pageIndex = pageIndex
        super.init(nibName: nil, bundle: nil)

        overrideUserInterfaceStyle = isDarkTheme ? .dark : .light
        view.isOpaque = true
        view.backgroundColor = backgroundColor

        paperTextureView.isOpaque = false
        paperTextureView.isUserInteractionEnabled = false
        paperTextureView.isHidden = !enablePaperTexture
        if enablePaperTexture {
            paperTextureView.backgroundColor = UIColor(patternImage: PaperTextureGenerator.tileImage(isDark: isDarkTheme))
        }
        paperTextureView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(paperTextureView)
        NSLayoutConstraint.activate([
            paperTextureView.topAnchor.constraint(equalTo: view.topAnchor),
            paperTextureView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            paperTextureView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            paperTextureView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        mirrorContainer.backgroundColor = .clear
        mirrorContainer.alpha = 0.13
        mirrorContainer.isUserInteractionEnabled = false
        view.addSubview(mirrorContainer)

        let mirrorTextView = UITextView(usingTextLayoutManager: false)
        mirrorTextView.clipsToBounds = true
        mirrorTextView.isEditable = false
        mirrorTextView.isSelectable = false
        mirrorTextView.isScrollEnabled = false
        mirrorTextView.isUserInteractionEnabled = false
        mirrorTextView.backgroundColor = .clear
        mirrorTextView.textContainerInset = .zero
        mirrorTextView.textContainer.lineFragmentPadding = 0
        mirrorTextView.attributedText = attributedText
        mirrorTextView.translatesAutoresizingMaskIntoConstraints = false
        mirrorContainer.addSubview(mirrorTextView)

        NSLayoutConstraint.activate([
            mirrorTextView.topAnchor.constraint(equalTo: mirrorContainer.topAnchor, constant: margins.top),
            mirrorTextView.leadingAnchor.constraint(equalTo: mirrorContainer.leadingAnchor, constant: margins.left),
            mirrorTextView.trailingAnchor.constraint(equalTo: mirrorContainer.trailingAnchor, constant: -margins.right),
            mirrorTextView.bottomAnchor.constraint(equalTo: mirrorContainer.bottomAnchor, constant: -margins.bottom)
        ])

        if chromeInfo.showHeaderFooter {
            setupMirrorChrome(margins: margins, safeAreaInsets: safeAreaInsets, chromeInfo: chromeInfo, progressText: progressText)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        mirrorContainer.bounds = bounds
        mirrorContainer.center = CGPoint(x: bounds.midX, y: bounds.midY)
        mirrorContainer.transform = CGAffineTransform(scaleX: -1, y: 1)
        mirrorContainer.layoutIfNeeded()
    }

    private func setupMirrorChrome(
        margins: UIEdgeInsets,
        safeAreaInsets: UIEdgeInsets,
        chromeInfo: NovelPageChromeInfo,
        progressText: String
    ) {
        let chromeFont = UIFont.systemFont(ofSize: 12.5, weight: .regular)
        let digitFont = UIFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        let color = chromeInfo.headerFooterUIColor
        let chromeAlpha: CGFloat = chromeInfo.isChromeHidden ? 0 : 1

        let headerRow = UIView()
        headerRow.alpha = chromeAlpha
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        mirrorContainer.addSubview(headerRow)

        let footerRow = UIView()
        footerRow.alpha = chromeAlpha
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        mirrorContainer.addSubview(footerRow)

        let bookLabel = UILabel()
        bookLabel.font = chromeFont
        bookLabel.textColor = color
        bookLabel.lineBreakMode = .byTruncatingTail
        bookLabel.text = chromeInfo.bookTitle
        bookLabel.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(bookLabel)

        let timeLabel = UILabel()
        timeLabel.font = digitFont
        timeLabel.textColor = color
        timeLabel.text = chromeInfo.timeText
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(timeLabel)

        let chapterLabel = UILabel()
        chapterLabel.font = chromeFont
        chapterLabel.textColor = color
        chapterLabel.lineBreakMode = .byTruncatingTail
        chapterLabel.text = chromeInfo.chapterTitle
        chapterLabel.translatesAutoresizingMaskIntoConstraints = false
        footerRow.addSubview(chapterLabel)

        let progLabel = UILabel()
        progLabel.font = digitFont
        progLabel.textColor = color
        progLabel.text = progressText
        progLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        progLabel.setContentHuggingPriority(.required, for: .horizontal)
        progLabel.translatesAutoresizingMaskIntoConstraints = false
        footerRow.addSubview(progLabel)

        let topOffset = max(safeAreaInsets.top, 6)
        let bottomOffset = max(safeAreaInsets.bottom, 6)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: mirrorContainer.topAnchor, constant: topOffset),
            headerRow.leadingAnchor.constraint(equalTo: mirrorContainer.leadingAnchor, constant: margins.left),
            headerRow.trailingAnchor.constraint(equalTo: mirrorContainer.trailingAnchor, constant: -margins.right),
            headerRow.heightAnchor.constraint(equalToConstant: 26),

            bookLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            bookLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            bookLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -12),

            timeLabel.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            timeLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),

            footerRow.bottomAnchor.constraint(equalTo: mirrorContainer.bottomAnchor, constant: -bottomOffset),
            footerRow.leadingAnchor.constraint(equalTo: mirrorContainer.leadingAnchor, constant: margins.left),
            footerRow.trailingAnchor.constraint(equalTo: mirrorContainer.trailingAnchor, constant: -margins.right),
            footerRow.heightAnchor.constraint(equalToConstant: 26),

            chapterLabel.leadingAnchor.constraint(equalTo: footerRow.leadingAnchor),
            chapterLabel.centerYAnchor.constraint(equalTo: footerRow.centerYAnchor),
            chapterLabel.widthAnchor.constraint(lessThanOrEqualTo: footerRow.widthAnchor, multiplier: 0.72),
            chapterLabel.trailingAnchor.constraint(lessThanOrEqualTo: progLabel.leadingAnchor, constant: -8),

            progLabel.trailingAnchor.constraint(equalTo: footerRow.trailingAnchor),
            progLabel.centerYAnchor.constraint(equalTo: footerRow.centerYAnchor)
        ])
    }
}

private final class NovelPullBookmarkBannerView: UIView {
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

// MARK: - Main Chapter View Controller

final class NovelChapterViewController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    var onTapCenter: (() -> Void)?
    var onRequestPreviousChapter: (() -> Void)?
    var onRequestNextChapter: (() -> Void)?
    var onOffsetChanged: ((Int, Int, Int) -> Void)?
    var onSelectionAction: ((NovelSelectionAction, String, NSRange) -> Void)?
    var onTapAnnotation: ((AnnotationItem, CGRect) -> Void)?
    var onToggleBookmark: (() -> Void)?

    private var chapterText: String = ""
    private var chapterTitle: String?
    private var chapterIndex: Int = -1
    private var hasChapterHeading: Bool = false
    private var annotations: [AnnotationItem] = []
    private var preferences: ReaderPreferences = ReaderPreferences()
    private var font: UIFont = .systemFont(ofSize: 17.5)
    private var chromeInfo: NovelPageChromeInfo = .empty
    private var isBookmarkedHere: Bool = false
    private var cachedCurlSafeAreaInsets: UIEdgeInsets = .zero
    private var isCurlTransitioning = false
    private var curlTransitionBeganAt: TimeInterval = 0

    private var isCurlTransitionActive: Bool {
        guard isCurlTransitioning else { return false }
        if ProcessInfo.processInfo.systemUptime - curlTransitionBeganAt > 1.2 {
            isCurlTransitioning = false
            return false
        }
        return true
    }

    private var fullAttributedText = NSAttributedString()
    private var pageRanges: [NSRange] = [NSRange(location: 0, length: 0)]
    private var currentPageIndex: Int = 0
    private var lastAppliedTargetOffset: Int?
    private var lastNavigationToken: UUID?
    private var pendingInitialTargetOffset: Int?
    private var lastKnownOffset: Int = 0
    private var lastLayoutSize: CGSize = .zero
    private var isConfiguringFromSwiftUI = false

    // Scroll Mode
    private let scrollTextView = UITextView(usingTextLayoutManager: false)

    // Interactive Paged Mode (Slide / Cover / None)
    private let pageContainer = UIView()
    private lazy var currentPageView = NovelPageCanvasView(delegate: self)
    private lazy var prevPageView = NovelPageCanvasView(delegate: self)
    private lazy var nextPageView = NovelPageCanvasView(delegate: self)
    private var panDirection: Int = 0
    private var isAnimatingPan = false
    private var tapGesture: UITapGestureRecognizer?
    private var pageTurnPan: UIPanGestureRecognizer?
    private var pullDownPan: UIPanGestureRecognizer?
    private var isScrollPullBookmarkActive = false

    // Page Curl Mode
    private var curlPageVC: UIPageViewController?
    private weak var activeCurlPageVC: NovelCurlPageViewController?

    // 120Hz UIKit Pull-to-Bookmark Banner
    private let pullBookmarkBannerView = NovelPullBookmarkBannerView()
    private let pullBookmarkThreshold: CGFloat = 68
    private let pullHapticGenerator = UIImpactFeedbackGenerator(style: .light)
    private var isPullBookmarkArmed = false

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
            if isExplicitPageJump, let targetPageIndex {
                if view.bounds.width <= 40 || view.bounds.height <= 40 {
                    pendingInitialTargetOffset = offsetBefore
                }
                rebuildLayout(preserveOffset: offsetBefore, preservePageIndex: targetPageIndex)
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
                rebuildLayout(preserveOffset: desiredOffset)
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

    private func notifyOffsetChanged(offset: Int, page: Int, total: Int) {
        let clampedOffset = max(0, offset)
        lastAppliedTargetOffset = clampedOffset
        if isConfiguringFromSwiftUI {
            DispatchQueue.main.async { [weak self] in
                self?.onOffsetChanged?(clampedOffset, page, total)
            }
        } else {
            onOffsetChanged?(clampedOffset, page, total)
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

    // MARK: - Layout & Pagination

    private var isScrollMode: Bool {
        preferences.pageTurnStyle == .scroll
    }

    private var isCurlMode: Bool {
        preferences.pageTurnStyle == .curl
    }

    private var effectiveCurlSafeAreaInsets: UIEdgeInsets {
        let raw = view.safeAreaInsets
        return UIEdgeInsets(
            top: max(cachedCurlSafeAreaInsets.top, raw.top),
            left: max(cachedCurlSafeAreaInsets.left, raw.left),
            bottom: max(cachedCurlSafeAreaInsets.bottom, raw.bottom),
            right: max(cachedCurlSafeAreaInsets.right, raw.right)
        )
    }

    private func pageMargins(forPageIndex pageIndex: Int = 0) -> UIEdgeInsets {
        let headingTopExtra: CGFloat = (pageIndex == 0 && hasChapterHeading) ? 18.0 : 0.0
        if isCurlMode {
            let safe = effectiveCurlSafeAreaInsets
            let safeTop = max(safe.top, 6)
            let safeBottom = max(safe.bottom, 6)
            let chromeH: CGFloat = chromeInfo.showHeaderFooter ? 26.0 : 0.0
            return UIEdgeInsets(
                top: safeTop + chromeH + CGFloat(preferences.novelVerticalMargin) + headingTopExtra,
                left: safe.left + CGFloat(preferences.novelHorizontalMargin),
                bottom: safeBottom + chromeH + CGFloat(preferences.novelVerticalMargin),
                right: safe.right + CGFloat(preferences.novelHorizontalMargin)
            )
        }
        return UIEdgeInsets(
            top: CGFloat(preferences.novelVerticalMargin) + headingTopExtra,
            left: CGFloat(preferences.novelHorizontalMargin),
            bottom: CGFloat(preferences.novelVerticalMargin),
            right: CGFloat(preferences.novelHorizontalMargin)
        )
    }

    private func pageTextFrame(forPageIndex pageIndex: Int) -> CGRect {
        let m = pageMargins(forPageIndex: pageIndex)
        let b = pageContainer.bounds
        guard b.width > m.left + m.right + 20, b.height > m.top + m.bottom + 20 else { return b }
        return b.inset(by: m)
    }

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
            canvas.applyPaperTexture(enabled: preferences.enablePaperTexture, isDarkTheme: preferences.isActiveThemeDark)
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
        TxtParserService.shared.isChapterHeadingLine(line, chapterTitle: chapterTitle)
    }

    private func buildAttributedText() -> NSAttributedString {
        let text = chapterText.isEmpty ? " " : chapterText
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = CGFloat(preferences.novelLineSpacing)
        paragraphStyle.paragraphSpacing = CGFloat(preferences.novelParagraphSpacing)
        paragraphStyle.alignment = .justified
        paragraphStyle.lineBreakMode = .byWordWrapping
        paragraphStyle.lineBreakStrategy = []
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
        blankLineStyle.paragraphSpacing = max(2.0, CGFloat(preferences.novelParagraphSpacing) * 0.35)
        blankLineStyle.firstLineHeadIndent = 0
        let blankFont = font.withSize(max(6.0, font.pointSize * 0.45))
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

    private func rebuildLayout(preserveOffset: Int, preservePageIndex: Int? = nil) {
        fullAttributedText = buildAttributedText()
        isCurlTransitioning = false

        let interfaceStyle: UIUserInterfaceStyle = preferences.isActiveThemeDark ? .dark : .light
        overrideUserInterfaceStyle = interfaceStyle
        curlPageVC?.overrideUserInterfaceStyle = interfaceStyle
        curlPageVC?.view.backgroundColor = preferences.activeBackgroundUIColor
        pullBookmarkBannerView.overrideUserInterfaceStyle = interfaceStyle
        view.backgroundColor = isCurlMode ? preferences.activeBackgroundUIColor : .clear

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
                notifyOffsetChanged(offset: preserveOffset, page: 0, total: 1)
            }
        } else {
            layoutPagedCanvasFrames()
            computePageRanges()
            if let preservePageIndex {
                showPage(at: preservePageIndex, animatedDirection: 0)
            } else {
                jumpToCharOffset(preserveOffset)
            }
        }
    }

    private func computePageRanges() {
        let regularMargins = pageMargins(forPageIndex: 1)
        let firstPageMargins = pageMargins(forPageIndex: 0)
        let availableWidth = max(120, view.bounds.width - regularMargins.left - regularMargins.right)
        let regularHeight = max(160, view.bounds.height - regularMargins.top - regularMargins.bottom)
        let firstPageHeight = max(120, view.bounds.height - firstPageMargins.top - firstPageMargins.bottom)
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
            let containerHeight = ranges.isEmpty ? firstPageHeight : regularHeight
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

    private func footerProgressText(forPageIndex pageIdx: Int) -> String {
        let totalInChapter = max(1, pageRanges.count)
        let clampedPage = max(0, min(pageIdx, totalInChapter - 1))
        let charOffset = pageRanges.indices.contains(clampedPage) ? pageRanges[clampedPage].location : 0
        let totalChapters = max(1, chromeInfo.totalChapters)
        let chapterIdx = max(0, min(chromeInfo.chapterIndex, totalChapters - 1))
        let chapterFrac = Double(chapterIdx) / Double(totalChapters)
        let innerFrac: Double = {
            let chLen = max(1, chromeInfo.currentChapterChars)
            return min(1.0, Double(max(0, charOffset)) / Double(chLen)) / Double(totalChapters)
        }()
        let overall = min(1.0, max(0.0, chapterFrac + innerFrac))

        switch chromeInfo.footerProgressMode {
        case .bookPercentage:
            return String(format: "%.2f%%", min(100.0, max(0.0, overall * 100.0)))
        case .chapterPages:
            return "\(clampedPage + 1)/\(totalInChapter) 页"
        case .bookPages:
            let totalBookChars = max(1, chromeInfo.totalBookChars)
            let chapterChars = max(1, chromeInfo.currentChapterChars)
            let avgCharsPerPage = max(120.0, Double(chapterChars) / Double(totalInChapter))
            let totalPages = max(1, Int(ceil(Double(totalBookChars) / avgCharsPerPage)))
            let currentPage = max(1, min(totalPages, Int(round(overall * Double(max(0, totalPages - 1)))) + 1))
            return "\(currentPage)/\(totalPages) 页"
        }
    }

    private func isPageBookmarked(at pageIndex: Int) -> Bool {
        let chapterBookmarks = annotations.filter { $0.kind == .bookmark }
        guard !chapterBookmarks.isEmpty else { return false }

        let totalPages = max(1, pageRanges.count)
        if totalPages <= 1 {
            return chapterBookmarks.contains {
                $0.pageIndex == nil || $0.pageIndex == 0 || ($0.rangeLocation ?? 0) <= 200
            }
        }

        if chapterBookmarks.contains(where: { $0.pageIndex == pageIndex }) {
            return true
        }

        let pageStartOffset = pageRanges.indices.contains(pageIndex) ? pageRanges[pageIndex].location : 0
        return chapterBookmarks.contains { item in
            guard item.pageIndex == nil else { return false }
            let loc = item.rangeLocation ?? 0
            return abs(loc - pageStartOffset) <= 80 || (loc == 0 && pageIndex == 0)
        }
    }

    private func attributedTextForPage(at pageIndex: Int) -> NSAttributedString {
        guard pageRanges.indices.contains(pageIndex) else { return NSAttributedString() }
        let range = pageRanges[pageIndex]
        guard range.length > 0, NSMaxRange(range) <= fullAttributedText.length else {
            return NSAttributedString()
        }

        let slice = NSMutableAttributedString(attributedString: fullAttributedText.attributedSubstring(from: range))
        let nsFull = fullAttributedText.string as NSString
        let newlineLF: unichar = 0x000A
        let newlineCR: unichar = 0x000D

        // 跨页段尾补齐：透明追加同段后续最多 64 字符，确保页末行保持两端对齐
        let rangeEnd = NSMaxRange(range)
        if rangeEnd < nsFull.length {
            let lastChar = nsFull.character(at: rangeEnd - 1)
            if lastChar != newlineLF && lastChar != newlineCR {
                let maxTailEnd = min(nsFull.length, rangeEnd + 64)
                var tailEnd = rangeEnd
                while tailEnd < maxTailEnd {
                    let ch = nsFull.character(at: tailEnd)
                    if ch == newlineLF || ch == newlineCR { break }
                    tailEnd += 1
                }
                if tailEnd > rangeEnd && tailEnd < nsFull.length && UTF16.isLeadSurrogate(nsFull.character(at: tailEnd - 1)) {
                    tailEnd -= 1
                }
                let tailLength = tailEnd - rangeEnd
                if tailLength > 0 {
                    let tailAttr = NSMutableAttributedString(
                        attributedString: fullAttributedText.attributedSubstring(from: NSRange(location: rangeEnd, length: tailLength))
                    )
                    let fullTailRange = NSRange(location: 0, length: tailAttr.length)
                    tailAttr.removeAttribute(.backgroundColor, range: fullTailRange)
                    tailAttr.removeAttribute(.underlineStyle, range: fullTailRange)
                    tailAttr.removeAttribute(.underlineColor, range: fullTailRange)
                    tailAttr.addAttribute(.foregroundColor, value: UIColor.clear, range: fullTailRange)
                    slice.append(tailAttr)
                }
            }
        }

        // 跨页段首去缩进：首段续行移除首行缩进与段前距，避免挤掉末行
        if range.location > 0 {
            let prevChar = nsFull.character(at: range.location - 1)
            if prevChar != newlineLF && prevChar != newlineCR {
                let sliceNS = slice.string as NSString
                let firstParaRange = sliceNS.paragraphRange(for: NSRange(location: 0, length: 0))
                if firstParaRange.length > 0 {
                    slice.enumerateAttribute(.paragraphStyle, in: firstParaRange, options: []) { value, subRange, _ in
                        let mutableStyle: NSMutableParagraphStyle
                        if let existing = value as? NSParagraphStyle,
                           let copied = existing.mutableCopy() as? NSMutableParagraphStyle {
                            mutableStyle = copied
                        } else {
                            mutableStyle = NSMutableParagraphStyle()
                        }
                        mutableStyle.firstLineHeadIndent = 0
                        mutableStyle.paragraphSpacingBefore = 0
                        slice.addAttribute(.paragraphStyle, value: mutableStyle, range: subRange)
                    }
                }
            }
        }

        return slice
    }

    private func makeCurlPageViewController(at index: Int) -> NovelCurlPageViewController {
        let clamped = max(0, min(index, max(0, pageRanges.count - 1)))
        let slice = attributedTextForPage(at: clamped)
        return NovelCurlPageViewController(
            pageIndex: clamped,
            attributedText: slice,
            backgroundColor: preferences.activeBackgroundUIColor,
            isDarkTheme: preferences.isActiveThemeDark,
            enablePaperTexture: preferences.enablePaperTexture,
            margins: pageMargins(forPageIndex: clamped),
            safeAreaInsets: effectiveCurlSafeAreaInsets,
            chromeInfo: chromeInfo,
            progressText: footerProgressText(forPageIndex: clamped),
            isBookmarked: isPageBookmarked(at: clamped),
            textViewDelegate: self
        )
    }

    private func makeCurlBackViewController(at index: Int) -> NovelCurlBackPageViewController {
        let clamped = max(0, min(index, max(0, pageRanges.count - 1)))
        let slice = attributedTextForPage(at: clamped)
        return NovelCurlBackPageViewController(
            pageIndex: clamped,
            attributedText: slice,
            backgroundColor: preferences.activeBackgroundUIColor,
            isDarkTheme: preferences.isActiveThemeDark,
            enablePaperTexture: preferences.enablePaperTexture,
            margins: pageMargins(forPageIndex: clamped),
            safeAreaInsets: effectiveCurlSafeAreaInsets,
            chromeInfo: chromeInfo,
            progressText: footerProgressText(forPageIndex: clamped)
        )
    }

    private func showPage(at index: Int, animatedDirection: Int = 0) {
        guard !pageRanges.isEmpty else { return }
        let clamped = max(0, min(index, pageRanges.count - 1))
        let range = pageRanges[clamped]
        let slice = attributedTextForPage(at: clamped)

        if isCurlMode {
            guard let curlPageVC else { return }
            let animated = animatedDirection != 0 && view.window != nil && !(curlPageVC.viewControllers?.isEmpty ?? true)
            if animated {
                if isCurlTransitionActive || clamped == currentPageIndex { return }
            }
            let vc = makeCurlPageViewController(at: clamped)
            let direction: UIPageViewController.NavigationDirection = animatedDirection < 0 ? .reverse : .forward
            let viewControllers: [UIViewController]
            if animated && curlPageVC.isDoubleSided {
                let backIndex = animatedDirection > 0 ? currentPageIndex : clamped
                let backVC = makeCurlBackViewController(at: backIndex)
                viewControllers = [vc, backVC]
            } else {
                viewControllers = [vc]
            }
            if animated {
                isCurlTransitioning = true
                curlTransitionBeganAt = ProcessInfo.processInfo.systemUptime
            } else {
                isCurlTransitioning = false
            }
            activeCurlPageVC = vc
            currentPageIndex = clamped
            lastKnownOffset = range.location
            curlPageVC.setViewControllers(viewControllers, direction: direction, animated: animated) { [weak self] _ in
                self?.isCurlTransitioning = false
            }
            notifyOffsetChanged(offset: range.location, page: clamped, total: pageRanges.count)
            return
        }

        if animatedDirection != 0 && preferences.pageTurnStyle != .none {
            let targetView = (animatedDirection > 0) ? nextPageView : prevPageView
            targetView.textView.attributedText = slice
            targetView.backgroundColor = preferences.activeBackgroundUIColor
            targetView.applyPaperTexture(enabled: preferences.enablePaperTexture, isDarkTheme: preferences.isActiveThemeDark)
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
                } completion: { [weak self] _ in
                    outgoing.transform = .identity
                    outgoing.isHidden = true
                    self?.rotatePageViews(incoming: targetView, direction: animatedDirection)
                    self?.isAnimatingPan = false
                    self?.preRenderAdjacentPages()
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
                } completion: { [weak self] _ in
                    outgoing.transform = .identity
                    outgoing.isHidden = true
                    self?.rotatePageViews(incoming: targetView, direction: animatedDirection)
                    self?.isAnimatingPan = false
                    self?.preRenderAdjacentPages()
                }
            }
        } else {
            currentPageView.transform = .identity
            currentPageView.isHidden = false
            currentPageView.backgroundColor = preferences.activeBackgroundUIColor
            currentPageView.applyPaperTexture(enabled: preferences.enablePaperTexture, isDarkTheme: preferences.isActiveThemeDark)
            currentPageView.frame = pageContainer.bounds
            currentPageView.textView.frame = pageTextFrame(forPageIndex: clamped)
            currentPageView.textView.attributedText = slice
            prevPageView.isHidden = true
            nextPageView.isHidden = true
        }

        currentPageIndex = clamped
        lastKnownOffset = range.location
        notifyOffsetChanged(offset: range.location, page: clamped, total: pageRanges.count)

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
            prevPageView.backgroundColor = bg
            prevPageView.applyPaperTexture(enabled: preferences.enablePaperTexture, isDarkTheme: preferences.isActiveThemeDark)
            prevPageView.transform = .identity
            prevPageView.frame = bounds
            prevPageView.textView.frame = pageTextFrame(forPageIndex: prevIndex)
            prevPageView.textView.attributedText = attributedTextForPage(at: prevIndex)
            prevPageView.isHidden = true
        } else {
            prevPageView.isHidden = true
        }

        if currentPageIndex + 1 < pageRanges.count {
            let nextIndex = currentPageIndex + 1
            nextPageView.backgroundColor = bg
            nextPageView.applyPaperTexture(enabled: preferences.enablePaperTexture, isDarkTheme: preferences.isActiveThemeDark)
            nextPageView.transform = .identity
            nextPageView.frame = bounds
            nextPageView.textView.frame = pageTextFrame(forPageIndex: nextIndex)
            nextPageView.textView.attributedText = attributedTextForPage(at: nextIndex)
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
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let bottomY = max(0, self.scrollTextView.contentSize.height - self.scrollTextView.bounds.height)
                    self.scrollTextView.setContentOffset(CGPoint(x: 0, y: bottomY), animated: false)
                }
                notifyOffsetChanged(offset: endOffset, page: 0, total: 1)
                return
            }
            let clamped = max(0, min(offset, max(0, fullAttributedText.length - 1)))
            lastKnownOffset = clamped
            DispatchQueue.main.async { [weak self] in
                self?.scrollTextView.scrollRangeToVisible(NSRange(location: clamped, length: 1))
            }
            notifyOffsetChanged(offset: clamped, page: 0, total: 1)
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

    @objc private func handleCurlBoundarySwipeLeft() {
        guard !isCurlTransitionActive else { return }
        guard isCurlMode, currentPageIndex >= pageRanges.count - 1 else { return }
        onRequestNextChapter?()
    }

    @objc private func handleCurlBoundarySwipeRight() {
        guard !isCurlTransitionActive else { return }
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
                } completion: { [weak self] _ in
                    guard let self else { return }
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
                    guard let self else { return }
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
                    outgoing.transform = .identity
                    targetView.transform = .identity
                    guard let self else { return }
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
                    outgoing.transform = .identity
                    targetView.transform = .identity
                    guard let self else { return }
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

    @objc private func handlePullDownPan(_ gesture: UIPanGestureRecognizer) {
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

    private func finishPullBookmark(shouldToggle: Bool) {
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

    // MARK: - UIPageViewControllerDataSource & UIPageViewControllerDelegate

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        if let frontVC = viewController as? NovelCurlPageViewController {
            guard frontVC.pageIndex > 0 else { return nil }
            return makeCurlBackViewController(at: frontVC.pageIndex - 1)
        }
        if let backVC = viewController as? NovelCurlBackPageViewController {
            return makeCurlPageViewController(at: backVC.pageIndex)
        }
        return nil
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        if let frontVC = viewController as? NovelCurlPageViewController {
            guard frontVC.pageIndex + 1 < pageRanges.count else { return nil }
            return makeCurlBackViewController(at: frontVC.pageIndex)
        }
        if let backVC = viewController as? NovelCurlBackPageViewController {
            guard backVC.pageIndex + 1 < pageRanges.count else { return nil }
            return makeCurlPageViewController(at: backVC.pageIndex + 1)
        }
        return nil
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        willTransitionTo pendingViewControllers: [UIViewController]
    ) {
        isCurlTransitioning = true
        curlTransitionBeganAt = ProcessInfo.processInfo.systemUptime
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        isCurlTransitioning = false
        guard completed, let currentVC = pageViewController.viewControllers?.first as? NovelCurlPageViewController else { return }
        activeCurlPageVC = currentVC
        let idx = currentVC.pageIndex
        guard idx >= 0 && idx < pageRanges.count else { return }
        currentPageIndex = idx
        let range = pageRanges[idx]
        lastKnownOffset = range.location
        notifyOffsetChanged(offset: range.location, page: idx, total: pageRanges.count)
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
