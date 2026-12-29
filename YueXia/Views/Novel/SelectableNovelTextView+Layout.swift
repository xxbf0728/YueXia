import ObjectiveC
import UIKit

// MARK: - Chapter Layout & Pagination Cache

struct NovelLayoutStyleSignature: Hashable, Sendable {
    let fontName: String
    let fontFamilyRaw: String
    let fontSizeCenti: Int
    let lineSpacingCenti: Int
    let paragraphSpacingCenti: Int
    let letterSpacingCenti: Int
    let horizontalMarginCenti: Int
    let verticalMarginCenti: Int
    let firstLineIndent: Bool
    let textProcessing: NovelTextProcessingSignature
    let activeTextHex: String
    let isActiveThemeDark: Bool
    let isCurlMode: Bool
    let isScrollMode: Bool
    let showHeaderFooter: Bool
    let curlSafeTopCenti: Int
    let curlSafeLeftCenti: Int
    let curlSafeBottomCenti: Int
    let curlSafeRightCenti: Int
}

struct NovelPaginationCacheKey: Hashable, Sendable {
    let chapterIndex: Int
    let style: NovelLayoutStyleSignature
    let viewportWidth: Int
    let viewportHeight: Int
    let annotationsSignature: Int
}

struct NovelChapterLayoutResult: @unchecked Sendable {
    let attributedText: NSAttributedString
    let hasChapterHeading: Bool
    let pageRanges: [NSRange]
    let chapterTextLength: Int
    let chapterTitle: String?
}

struct NovelChapterLayoutInput: @unchecked Sendable {
    let chapterIndex: Int
    let chapterText: String
    let chapterTitle: String?
    let annotations: [AnnotationItem]
    let preferences: ReaderPreferences
    let font: UIFont
    let showHeaderFooter: Bool
    let viewportSize: CGSize
    let curlSafeAreaInsets: UIEdgeInsets
}

struct NovelAdjacentChapterPayload: @unchecked Sendable {
    let chapterIndex: Int
    let chapter: ChapterItem
    let cachedText: String?
    let fullNSText: NSString?
    let annotations: [AnnotationItem]
}

enum NovelChapterLayoutEngine {
    static func annotationsSignature(for annotations: [AnnotationItem]) -> Int {
        let excerpts = annotations.filter(\.kind.isNovelExcerpt)
        guard !excerpts.isEmpty else { return 0 }
        var hasher = Hasher()
        hasher.combine(excerpts.count)
        for ann in excerpts {
            hasher.combine(ann.kind.rawValue)
            hasher.combine(ann.color.rawValue)
            hasher.combine(ann.rangeLocation ?? -1)
            hasher.combine(ann.rangeLength ?? 0)
        }
        return hasher.finalize()
    }

    static func makeStyleSignature(
        preferences: ReaderPreferences,
        font: UIFont,
        showHeaderFooter: Bool,
        curlSafeAreaInsets: UIEdgeInsets
    ) -> NovelLayoutStyleSignature {
        let isCurl = preferences.pageTurnStyle == .curl
        let isScroll = preferences.pageTurnStyle == .scroll
        return NovelLayoutStyleSignature(
            fontName: font.fontName,
            fontFamilyRaw: preferences.novelFontFamily.rawValue,
            fontSizeCenti: Int((preferences.novelFontSize * 100).rounded()),
            lineSpacingCenti: Int((preferences.novelLineSpacing * 100).rounded()),
            paragraphSpacingCenti: Int((preferences.novelParagraphSpacing * 100).rounded()),
            letterSpacingCenti: Int((preferences.novelLetterSpacing * 100).rounded()),
            horizontalMarginCenti: Int((preferences.novelHorizontalMargin * 100).rounded()),
            verticalMarginCenti: Int((preferences.novelVerticalMargin * 100).rounded()),
            firstLineIndent: preferences.novelFirstLineIndent,
            textProcessing: NovelTextProcessingSignature(preferences: preferences),
            activeTextHex: preferences.activeTextHex,
            isActiveThemeDark: preferences.isActiveThemeDark,
            isCurlMode: isCurl,
            isScrollMode: isScroll,
            showHeaderFooter: showHeaderFooter,
            curlSafeTopCenti: isCurl ? Int((curlSafeAreaInsets.top * 100).rounded()) : 0,
            curlSafeLeftCenti: isCurl ? Int((curlSafeAreaInsets.left * 100).rounded()) : 0,
            curlSafeBottomCenti: isCurl ? Int((curlSafeAreaInsets.bottom * 100).rounded()) : 0,
            curlSafeRightCenti: isCurl ? Int((curlSafeAreaInsets.right * 100).rounded()) : 0
        )
    }

    static func makeCacheKey(
        chapterIndex: Int,
        annotations: [AnnotationItem],
        style: NovelLayoutStyleSignature,
        viewportSize: CGSize
    ) -> NovelPaginationCacheKey {
        NovelPaginationCacheKey(
            chapterIndex: chapterIndex,
            style: style,
            viewportWidth: Int(viewportSize.width.rounded()),
            viewportHeight: Int(viewportSize.height.rounded()),
            annotationsSignature: annotationsSignature(for: annotations)
        )
    }

    static func pageMargins(
        forPageIndex pageIndex: Int,
        hasChapterHeading: Bool,
        preferences: ReaderPreferences,
        showHeaderFooter: Bool,
        curlSafeAreaInsets: UIEdgeInsets
    ) -> UIEdgeInsets {
        let headingTopExtra: CGFloat = (pageIndex == 0 && hasChapterHeading) ? 18.0 : 0.0
        if preferences.pageTurnStyle == .curl {
            let safeTop = max(curlSafeAreaInsets.top, 6)
            let safeBottom = max(curlSafeAreaInsets.bottom, 6)
            let chromeH: CGFloat = showHeaderFooter ? 26.0 : 0.0
            return UIEdgeInsets(
                top: safeTop + chromeH + CGFloat(preferences.novelVerticalMargin) + headingTopExtra,
                left: curlSafeAreaInsets.left + CGFloat(preferences.novelHorizontalMargin),
                bottom: safeBottom + chromeH + CGFloat(preferences.novelVerticalMargin),
                right: curlSafeAreaInsets.right + CGFloat(preferences.novelHorizontalMargin)
            )
        }
        return UIEdgeInsets(
            top: CGFloat(preferences.novelVerticalMargin) + headingTopExtra,
            left: CGFloat(preferences.novelHorizontalMargin),
            bottom: CGFloat(preferences.novelVerticalMargin),
            right: CGFloat(preferences.novelHorizontalMargin)
        )
    }

    static func boldVariant(of baseFont: UIFont, size: CGFloat) -> UIFont {
        if let descriptor = baseFont.fontDescriptor.withSymbolicTraits(.traitBold) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return UIFont.systemFont(ofSize: size, weight: .semibold)
    }

    static func makeHeadingFont(from baseFont: UIFont, fontFamily: NovelFontFamily) -> UIFont {
        let headingSize = baseFont.pointSize + 6.0
        switch fontFamily {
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
        }
    }

    static func buildAttributedText(
        chapterText: String,
        chapterTitle: String?,
        annotations: [AnnotationItem],
        preferences: ReaderPreferences,
        font: UIFont
    ) -> (attributedText: NSAttributedString, hasChapterHeading: Bool) {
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
        let hasChapterHeading = TxtParserService.shared.isChapterHeadingLine(firstLineText, chapterTitle: chapterTitle)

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
                .font: makeHeadingFont(from: font, fontFamily: preferences.novelFontFamily),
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
        return (NSAttributedString(attributedString: attr), hasChapterHeading)
    }

    static func computePageRanges(
        for attributedText: NSAttributedString,
        viewportSize: CGSize,
        hasChapterHeading: Bool,
        preferences: ReaderPreferences,
        showHeaderFooter: Bool,
        curlSafeAreaInsets: UIEdgeInsets,
        shouldCancel: (() -> Bool)? = nil
    ) -> [NSRange]? {
        if preferences.pageTurnStyle == .scroll {
            return [NSRange(location: 0, length: attributedText.length)]
        }

        let regularMargins = pageMargins(
            forPageIndex: 1,
            hasChapterHeading: hasChapterHeading,
            preferences: preferences,
            showHeaderFooter: showHeaderFooter,
            curlSafeAreaInsets: curlSafeAreaInsets
        )
        let firstPageMargins = pageMargins(
            forPageIndex: 0,
            hasChapterHeading: hasChapterHeading,
            preferences: preferences,
            showHeaderFooter: showHeaderFooter,
            curlSafeAreaInsets: curlSafeAreaInsets
        )
        let availableWidth = max(120, viewportSize.width - regularMargins.left - regularMargins.right)
        let regularHeight = max(160, viewportSize.height - regularMargins.top - regularMargins.bottom)
        let firstPageHeight = max(120, viewportSize.height - firstPageMargins.top - firstPageMargins.bottom)
        guard attributedText.length > 0 else {
            return [NSRange(location: 0, length: 0)]
        }

        let totalLength = attributedText.length
        let nsFull = attributedText.string as NSString
        var baseOffset = 0
        var storage = NSTextStorage(attributedString: attributedText)
        var layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)

        var ranges: [NSRange] = []
        var location = 0
        while location < totalLength {
            if ranges.count & 7 == 0, shouldCancel?() == true {
                return nil
            }
            let containerHeight = ranges.isEmpty ? firstPageHeight : regularHeight
            let container = NSTextContainer(size: CGSize(width: availableWidth, height: containerHeight))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            let glyphRange = layoutManager.glyphRange(for: container)
            let localCharRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            let charRange = NSRange(location: baseOffset + localCharRange.location, length: localCharRange.length)
            if charRange.length > 0 && NSMaxRange(charRange) > location {
                let start = max(location, charRange.location)
                let end = min(totalLength, NSMaxRange(charRange))
                ranges.append(NSRange(location: start, length: end - start))
                location = end
                continue
            }

            // Fallback: container could not fit even a single line (e.g., oversized font/heading).
            // Lay out one visual line with generous height so pagination never silently truncates.
            layoutManager.removeTextContainer(at: layoutManager.textContainers.count - 1)
            let fallbackContainer = NSTextContainer(size: CGSize(width: availableWidth, height: max(containerHeight * 4, 10_000)))
            fallbackContainer.lineFragmentPadding = 0
            fallbackContainer.maximumNumberOfLines = 1
            layoutManager.addTextContainer(fallbackContainer)
            let fallbackGlyphRange = layoutManager.glyphRange(for: fallbackContainer)
            let localFallbackRange = layoutManager.characterRange(forGlyphRange: fallbackGlyphRange, actualGlyphRange: nil)
            let fallbackRange = NSRange(location: baseOffset + localFallbackRange.location, length: localFallbackRange.length)
            if fallbackRange.length > 0 && NSMaxRange(fallbackRange) > location {
                let start = max(location, fallbackRange.location)
                let end = min(totalLength, NSMaxRange(fallbackRange))
                ranges.append(NSRange(location: start, length: end - start))
                location = end
                continue
            }

            // Ultimate safeguard: advance at least one composed character sequence and re-anchor layoutManager.
            let composed = nsFull.rangeOfComposedCharacterSequence(at: location)
            let step = max(1, min(composed.length, totalLength - location))
            ranges.append(NSRange(location: location, length: step))
            location += step
            if location < totalLength {
                baseOffset = location
                storage = NSTextStorage(
                    attributedString: attributedText.attributedSubstring(
                        from: NSRange(location: location, length: totalLength - location)
                    )
                )
                layoutManager = NSLayoutManager()
                storage.addLayoutManager(layoutManager)
            }
        }

        return ranges.isEmpty ? [NSRange(location: 0, length: totalLength)] : ranges
    }

    static func computeLayout(
        for input: NovelChapterLayoutInput,
        shouldCancel: (() -> Bool)? = nil
    ) -> NovelChapterLayoutResult? {
        if shouldCancel?() == true { return nil }
        let built = buildAttributedText(
            chapterText: input.chapterText,
            chapterTitle: input.chapterTitle,
            annotations: input.annotations,
            preferences: input.preferences,
            font: input.font
        )
        if shouldCancel?() == true { return nil }
        guard let ranges = computePageRanges(
            for: built.attributedText,
            viewportSize: input.viewportSize,
            hasChapterHeading: built.hasChapterHeading,
            preferences: input.preferences,
            showHeaderFooter: input.showHeaderFooter,
            curlSafeAreaInsets: input.curlSafeAreaInsets,
            shouldCancel: shouldCancel
        ) else {
            return nil
        }
        return NovelChapterLayoutResult(
            attributedText: built.attributedText,
            hasChapterHeading: built.hasChapterHeading,
            pageRanges: ranges,
            chapterTextLength: (input.chapterText as NSString).length,
            chapterTitle: input.chapterTitle
        )
    }
}

final class NovelChapterLayoutCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [NovelPaginationCacheKey: NovelChapterLayoutResult] = [:]
    private var accessOrder: [NovelPaginationCacheKey] = []
    private let maxEntries: Int
    private var preheatGeneration: UInt64 = 0
    private var memoryWarningObserver: NSObjectProtocol?

    init(maxEntries: Int = 5) {
        self.maxEntries = max(1, maxEntries)
        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.clear()
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    func get(_ key: NovelPaginationCacheKey) -> NovelChapterLayoutResult? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = entries[key] else { return nil }
        if let idx = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: idx)
        }
        accessOrder.append(key)
        return value
    }

    func contains(_ key: NovelPaginationCacheKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[key] != nil
    }

    func set(_ value: NovelChapterLayoutResult, for key: NovelPaginationCacheKey, isPreheat: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = value
        if let existingIdx = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: existingIdx)
        }
        if isPreheat && !accessOrder.isEmpty {
            accessOrder.insert(key, at: accessOrder.count - 1)
        } else {
            accessOrder.append(key)
        }
        while accessOrder.count > maxEntries {
            let evicted = accessOrder.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    func prune(
        keepingStyleSignature style: NovelLayoutStyleSignature,
        viewportWidth: Int,
        viewportHeight: Int,
        around chapterIndex: Int,
        radius: Int = 2
    ) {
        lock.lock()
        defer { lock.unlock() }
        let kept = accessOrder.filter { key in
            let matches = key.style == style
                && key.viewportWidth == viewportWidth
                && key.viewportHeight == viewportHeight
                && abs(key.chapterIndex - chapterIndex) <= radius
            if !matches {
                entries.removeValue(forKey: key)
            }
            return matches
        }
        accessOrder = kept
    }

    @discardableResult
    func bumpPreheatGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        preheatGeneration &+= 1
        return preheatGeneration
    }

    func currentPreheatGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return preheatGeneration
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        preheatGeneration &+= 1
        entries.removeAll(keepingCapacity: false)
        accessOrder.removeAll(keepingCapacity: false)
    }
}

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

@MainActor
private enum NovelLayoutAssociatedKeys {
    static var layoutGeneration: UInt8 = 0
}

extension NovelChapterViewController {

    // MARK: - Layout & Pagination

    var layoutGeneration: UInt64 {
        get {
            (objc_getAssociatedObject(self, &NovelLayoutAssociatedKeys.layoutGeneration) as? NSNumber)?.uint64Value ?? 0
        }
        set {
            objc_setAssociatedObject(
                self,
                &NovelLayoutAssociatedKeys.layoutGeneration,
                NSNumber(value: newValue),
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }

    @discardableResult
    func bumpLayoutGeneration() -> UInt64 {
        let next = layoutGeneration &+ 1
        layoutGeneration = next
        return next
    }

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
        NovelChapterLayoutEngine.pageMargins(
            forPageIndex: pageIndex,
            hasChapterHeading: hasChapterHeading,
            preferences: preferences,
            showHeaderFooter: chromeInfo.showHeaderFooter,
            curlSafeAreaInsets: effectiveCurlSafeAreaInsets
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

    func cancelAdjacentLayoutPreheat() {
        adjacentPreheatTask?.cancel()
        adjacentPreheatTask = nil
        layoutCache?.bumpPreheatGeneration()
    }

    func rebuildLayout(preserveOffset: Int, preservePageIndex: Int? = nil, prioritizeStyleRefresh: Bool = false) {
        bumpLayoutGeneration()
        isAnimatingPan = false
        cancelAdjacentLayoutPreheat()

        let viewportSize = view.bounds.size
        let hasValidViewport = viewportSize.width > 40 && viewportSize.height > 40
        let curlInsets = effectiveCurlSafeAreaInsets
        let styleSignature = NovelChapterLayoutEngine.makeStyleSignature(
            preferences: preferences,
            font: font,
            showHeaderFooter: chromeInfo.showHeaderFooter,
            curlSafeAreaInsets: curlInsets
        )

        if hasValidViewport {
            let cacheKey = NovelChapterLayoutEngine.makeCacheKey(
                chapterIndex: chapterIndex,
                annotations: annotations,
                style: styleSignature,
                viewportSize: viewportSize
            )
            let textLength = (chapterText as NSString).length
            if let cached = layoutCache?.get(cacheKey),
               cached.chapterTextLength == textLength,
               cached.chapterTitle == chapterTitle {
                fullAttributedText = cached.attributedText
                hasChapterHeading = cached.hasChapterHeading
                pageRanges = cached.pageRanges
            } else {
                let currentInput = NovelChapterLayoutInput(
                    chapterIndex: chapterIndex,
                    chapterText: chapterText,
                    chapterTitle: chapterTitle,
                    annotations: annotations,
                    preferences: preferences,
                    font: font,
                    showHeaderFooter: chromeInfo.showHeaderFooter,
                    viewportSize: viewportSize,
                    curlSafeAreaInsets: curlInsets
                )
                if let computed = NovelChapterLayoutEngine.computeLayout(for: currentInput) {
                    fullAttributedText = computed.attributedText
                    hasChapterHeading = computed.hasChapterHeading
                    pageRanges = computed.pageRanges
                    layoutCache?.set(computed, for: cacheKey, isPreheat: false)
                }
            }
            layoutCache?.prune(
                keepingStyleSignature: styleSignature,
                viewportWidth: cacheKey.viewportWidth,
                viewportHeight: cacheKey.viewportHeight,
                around: chapterIndex,
                radius: 2
            )
        } else {
            let built = NovelChapterLayoutEngine.buildAttributedText(
                chapterText: chapterText,
                chapterTitle: chapterTitle,
                annotations: annotations,
                preferences: preferences,
                font: font
            )
            fullAttributedText = built.attributedText
            hasChapterHeading = built.hasChapterHeading
            pageRanges = [NSRange(location: 0, length: built.attributedText.length)]
        }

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
        } else {
            layoutPagedCanvasFrames()
            if let preservePageIndex {
                showPage(at: preservePageIndex, animatedDirection: 0)
            } else {
                jumpToCharOffset(preserveOffset)
            }
        }

        if hasValidViewport {
            scheduleAdjacentLayoutPreheat(
                styleSignature: styleSignature,
                viewportSize: viewportSize,
                curlSafeAreaInsets: curlInsets,
                delayNanoseconds: prioritizeStyleRefresh ? 150_000_000 : 60_000_000
            )
        }
    }

    private func scheduleAdjacentLayoutPreheat(
        styleSignature: NovelLayoutStyleSignature,
        viewportSize: CGSize,
        curlSafeAreaInsets: UIEdgeInsets,
        delayNanoseconds: UInt64
    ) {
        guard let cache = layoutCache, let provider = adjacentChapterProvider else { return }
        let candidateIndices = [chapterIndex + 1, chapterIndex - 1, chapterIndex + 2, chapterIndex - 2]
        let payloads = candidateIndices.compactMap { idx -> NovelAdjacentChapterPayload? in
            guard idx >= 0 else { return nil }
            return provider(idx)
        }
        guard !payloads.isEmpty else { return }

        let generation = cache.bumpPreheatGeneration()
        let prefsSnapshot = preferences
        let fontSnapshot = font
        let showHeaderFooterSnapshot = chromeInfo.showHeaderFooter

        adjacentPreheatTask = Task.detached(priority: .utility) {
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled, cache.currentPreheatGeneration() == generation else { return }

            for payload in payloads {
                guard !Task.isCancelled, cache.currentPreheatGeneration() == generation else { return }
                let key = NovelChapterLayoutEngine.makeCacheKey(
                    chapterIndex: payload.chapterIndex,
                    annotations: payload.annotations,
                    style: styleSignature,
                    viewportSize: viewportSize
                )
                if cache.contains(key) { continue }

                let rawText: String
                if let cachedText = payload.cachedText {
                    rawText = cachedText
                } else if let nsText = payload.fullNSText {
                    rawText = TxtParserService.shared.chapterText(fromNS: nsText, chapter: payload.chapter)
                } else {
                    continue
                }
                guard !Task.isCancelled, cache.currentPreheatGeneration() == generation else { return }

                let processedText = TxtTextProcessor.process(
                    rawText,
                    preferences: prefsSnapshot,
                    chapterTitle: payload.chapter.title
                )
                let processedTitle = TxtTextProcessor.convertScript(
                    payload.chapter.title,
                    mode: prefsSnapshot.novelScriptConversion
                )
                guard !Task.isCancelled, cache.currentPreheatGeneration() == generation else { return }

                let input = NovelChapterLayoutInput(
                    chapterIndex: payload.chapterIndex,
                    chapterText: processedText,
                    chapterTitle: processedTitle,
                    annotations: payload.annotations,
                    preferences: prefsSnapshot,
                    font: fontSnapshot,
                    showHeaderFooter: showHeaderFooterSnapshot,
                    viewportSize: viewportSize,
                    curlSafeAreaInsets: curlSafeAreaInsets
                )
                let result: NovelChapterLayoutResult? = await MainActor.run {
                    guard !Task.isCancelled, cache.currentPreheatGeneration() == generation else { return nil }
                    return NovelChapterLayoutEngine.computeLayout(for: input) {
                        Task.isCancelled || cache.currentPreheatGeneration() != generation
                    }
                }
                guard !Task.isCancelled, cache.currentPreheatGeneration() == generation else { return }
                if let result {
                    cache.set(result, for: key, isPreheat: true)
                }
                await Task.yield()
            }
        }
    }

    // MARK: - Page Display & Pre-rendering

    func footerProgressText(forPageIndex pageIdx: Int) -> String {
        let totalInChapter = max(1, pageRanges.count)
        let clampedPage = max(0, min(pageIdx, totalInChapter - 1))
        let pageRange = pageRanges.indices.contains(clampedPage) ? pageRanges[clampedPage] : NSRange(location: 0, length: 0)
        let offset = NSLocationInRange(lastKnownOffset, pageRange) ? lastKnownOffset : pageRange.location
        let absolute = chromeInfo.projection?.sourceOffset(for: offset) ?? offset
        let overall = NovelAnchor.progress(offset: absolute, length: chromeInfo.totalBookChars)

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
        guard pageRanges.indices.contains(pageIndex) else { return false }
        let range = pageRanges[pageIndex]
        return annotations.contains { item in
            guard item.kind == .bookmark, item.needsRelocation != true else { return false }
            guard let location = item.rangeLocation else { return item.pageIndex == pageIndex }
            return range.length == 0 ? location == range.location : NSLocationInRange(location, range)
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

    func showPage(at index: Int, animatedDirection: Int = 0, preserving offset: Int? = nil) {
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
                bumpLayoutGeneration()
                isCurlTransitioning = false
            }
            activeCurlPageVC = vc
            currentPageIndex = clamped
            lastKnownOffset = offset ?? range.location
            curlPageVC.setViewControllers(viewControllers, direction: direction, animated: animated) { [weak self] _ in
                self?.isCurlTransitioning = false
            }
            notifyOffsetChanged(offset: lastKnownOffset, page: clamped, total: pageRanges.count)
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
            let generation = layoutGeneration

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
                    guard let self, self.layoutGeneration == generation else { return }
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
                } completion: { [weak self] _ in
                    guard let self, self.layoutGeneration == generation else { return }
                    outgoing.transform = .identity
                    outgoing.isHidden = true
                    self.rotatePageViews(incoming: targetView, direction: animatedDirection)
                    self.isAnimatingPan = false
                    self.preRenderAdjacentPages()
                }
            }
        } else {
            bumpLayoutGeneration()
            isAnimatingPan = false
            currentPageView.layer.removeAllAnimations()
            prevPageView.layer.removeAllAnimations()
            nextPageView.layer.removeAllAnimations()
            currentPageView.transform = .identity
            prevPageView.transform = .identity
            nextPageView.transform = .identity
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
        lastKnownOffset = offset ?? range.location
        notifyOffsetChanged(offset: lastKnownOffset, page: clamped, total: pageRanges.count)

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
            showPage(at: idx, animatedDirection: 0, preserving: offset)
        } else {
            showPage(at: max(0, pageRanges.count - 1), animatedDirection: 0)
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
        let range = pageRanges[currentPageIndex]
        return NSLocationInRange(lastKnownOffset, range) ? lastKnownOffset : range.location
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