import UIKit

// MARK: - Helper Views for Paged & Curl Modes

final class NovelPageCanvasView: UIView {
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

final class NovelCurlPageViewController: UIViewController {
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

final class NovelCurlBackPageViewController: UIViewController {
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

extension NovelChapterViewController {

    // MARK: - Layout & Pagination

    var isScrollMode: Bool {
        preferences.pageTurnStyle == .scroll
    }

    var isCurlMode: Bool {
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

    func layoutPagedCanvasFrames() {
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

    func rebuildLayout(preserveOffset: Int, preservePageIndex: Int? = nil) {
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

    func footerProgressText(forPageIndex pageIdx: Int) -> String {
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

    func showPage(at index: Int, animatedDirection: Int = 0) {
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

    func rotatePageViews(incoming: NovelPageCanvasView, direction: Int) {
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

    func preRenderAdjacentPages() {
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

    func jumpToCharOffset(_ offset: Int) {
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

    func currentCharOffset() -> Int {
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

}

// MARK: - UIPageViewControllerDataSource & UIPageViewControllerDelegate

extension NovelChapterViewController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {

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
}