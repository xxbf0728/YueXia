import SwiftUI
import UIKit
import WebKit

struct EpubFootnotePayload: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let content: String
    let anchorRect: CGRect
}

struct EpubWebView: UIViewControllerRepresentable {
    let chapterURL: URL
    let rootDirectoryURL: URL
    let annotations: [AnnotationItem]
    let preferences: ReaderPreferences
    let customFontURL: URL?
    let isBookRTL: Bool
    let targetFraction: Double
    let navigationToken: UUID
    var focusAnnotationId: UUID? = nil
    var isControlsVisible: Bool = false
    let onTapCenter: () -> Void
    let onRequestPreviousChapter: () -> Void
    let onRequestNextChapter: () -> Void
    let onProgressChanged: (Int, Int, Double) -> Void
    let onWritingModeChanged: (Bool, Bool) -> Void
    let onCreateAnnotation: (NovelSelectionAction, String, NSRange?) -> Void
    let onTapAnnotation: (AnnotationItem, CGRect) -> Void
    let onTapFootnote: (EpubFootnotePayload) -> Void
    let onTapImage: (URL?, String?, String) -> Void
    var onPullBookmarkChanged: (CGFloat, Bool) -> Void = { _, _ in }
    var onPullBookmarkEnded: (CGFloat, Bool) -> Void = { _, _ in }

    func makeUIViewController(context: Context) -> EpubChapterWebViewController {
        let vc = EpubChapterWebViewController()
        configureCallbacks(vc)
        vc.load(
            chapterURL: chapterURL,
            rootDir: rootDirectoryURL,
            annotations: annotations,
            preferences: preferences,
            customFontURL: customFontURL,
            isBookRTL: isBookRTL,
            targetFraction: targetFraction,
            navigationToken: navigationToken,
            focusAnnotationId: focusAnnotationId,
            isControlsVisible: isControlsVisible
        )
        return vc
    }

    func updateUIViewController(_ uiViewController: EpubChapterWebViewController, context: Context) {
        configureCallbacks(uiViewController)
        uiViewController.load(
            chapterURL: chapterURL,
            rootDir: rootDirectoryURL,
            annotations: annotations,
            preferences: preferences,
            customFontURL: customFontURL,
            isBookRTL: isBookRTL,
            targetFraction: targetFraction,
            navigationToken: navigationToken,
            focusAnnotationId: focusAnnotationId,
            isControlsVisible: isControlsVisible
        )
    }

    static func dismantleUIViewController(_ uiViewController: EpubChapterWebViewController, coordinator: ()) {
        uiViewController.teardown()
    }

    private func configureCallbacks(_ vc: EpubChapterWebViewController) {
        vc.onTapCenter = onTapCenter
        vc.onRequestPreviousChapter = onRequestPreviousChapter
        vc.onRequestNextChapter = onRequestNextChapter
        vc.onProgressChanged = onProgressChanged
        vc.onWritingModeChanged = onWritingModeChanged
        vc.onCreateAnnotation = onCreateAnnotation
        vc.onTapAnnotation = onTapAnnotation
        vc.onTapFootnote = onTapFootnote
        vc.onTapImage = onTapImage
        vc.onPullBookmarkChanged = onPullBookmarkChanged
        vc.onPullBookmarkEnded = onPullBookmarkEnded
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

final class EpubChapterWebViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onTapCenter: (() -> Void)?
    var onRequestPreviousChapter: (() -> Void)?
    var onRequestNextChapter: (() -> Void)?
    var onProgressChanged: ((Int, Int, Double) -> Void)?
    var onWritingModeChanged: ((Bool, Bool) -> Void)?
    var onCreateAnnotation: ((NovelSelectionAction, String, NSRange?) -> Void)?
    var onTapAnnotation: ((AnnotationItem, CGRect) -> Void)?
    var onTapFootnote: ((EpubFootnotePayload) -> Void)?
    var onTapImage: ((URL?, String?, String) -> Void)?
    var onPullBookmarkChanged: ((CGFloat, Bool) -> Void)?
    var onPullBookmarkEnded: ((CGFloat, Bool) -> Void)?

    private var webView: WKWebView!
    private var currentChapterURL: URL?
    private var currentRootDir: URL?
    private var currentPreferences: ReaderPreferences = ReaderPreferences()
    private var currentAnnotations: [AnnotationItem] = []
    private var currentCustomFontURL: URL?
    private var isBookRTL: Bool = false
    private var lastNavigationToken: UUID?

    private var pendingTargetFraction: Double?
    private var pendingFocusAnnotationId: UUID?
    private var totalPagesInChapter: Int = 1
    private var currentPageInChapter: Int = 0
    private var currentInnerFraction: Double = 0
    private var detectedVertical: Bool = false
    private var detectedVerticalRL: Bool = false
    private var lastLayoutSize: CGSize = .zero
    private var isApplyingJump: Bool = false
    private var isChapterTurnTriggered: Bool = false
    private var userInteractedInChapter: Bool = false
    private var activeTargetFraction: Double = 0
    private var pullDownPan: UIPanGestureRecognizer?
    private var tapGesture: UITapGestureRecognizer?
    private var isScrollPullBookmarkActive: Bool = false
    private var isControlsVisible: Bool = false

    private var isScrollMode: Bool {
        currentPreferences.pageTurnStyle == .scroll
    }

    private var effectiveRTL: Bool {
        isBookRTL || detectedVerticalRL
    }

    private var contentFlowsRTL: Bool {
        detectedVerticalRL
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakScriptMessageHandler(target: self), name: "yuexiaBridge")
        webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.delegate = self
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        webView.addGestureRecognizer(tap)
        self.tapGesture = tap

        let pullPan = UIPanGestureRecognizer(target: self, action: #selector(handlePullDownPan(_:)))
        pullPan.delegate = self
        pullPan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pullPan)
        self.pullDownPan = pullPan

        webView.scrollView.panGestureRecognizer.require(toFail: pullPan)
    }

    deinit {
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yuexiaBridge")
    }

    func teardown() {
        onTapCenter = nil
        onRequestPreviousChapter = nil
        onRequestNextChapter = nil
        onProgressChanged = nil
        onWritingModeChanged = nil
        onCreateAnnotation = nil
        onTapAnnotation = nil
        onTapFootnote = nil
        onTapImage = nil
        onPullBookmarkChanged = nil
        onPullBookmarkEnded = nil
        if isViewLoaded {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.scrollView.delegate = nil
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = webView.bounds.size
        guard size.width > 10, size.height > 10 else { return }
        if abs(size.width - lastLayoutSize.width) > 1 || abs(size.height - lastLayoutSize.height) > 1 {
            lastLayoutSize = size
            if currentChapterURL != nil, !webView.isLoading {
                if pendingTargetFraction == nil {
                    pendingTargetFraction = currentInnerFraction
                }
                applyStylingAndHighlights()
            }
        }
    }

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

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === tapGesture, isControlsVisible {
            let pt = touch.location(in: view)
            if pt.y >= view.bounds.height - 280 {
                return false
            }
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pullDownPan {
            let usesVerticalScroll = isScrollMode && !detectedVerticalRL
            guard !usesVerticalScroll else { return false }
            guard let pullPan = pullDownPan else { return false }
            let v = pullPan.velocity(in: view)
            return v.y > 25 && v.y > abs(v.x) * 1.5
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pullDownPan || otherGestureRecognizer === pullDownPan {
            return false
        }
        return true
    }

    private func epubStyleNeedsReload(from old: ReaderPreferences, to new: ReaderPreferences) -> Bool {
        old.novelFontSize != new.novelFontSize
            || old.novelLineSpacing != new.novelLineSpacing
            || old.novelParagraphSpacing != new.novelParagraphSpacing
            || old.novelLetterSpacing != new.novelLetterSpacing
            || old.novelHorizontalMargin != new.novelHorizontalMargin
            || old.novelVerticalMargin != new.novelVerticalMargin
            || old.novelFirstLineIndent != new.novelFirstLineIndent
            || old.novelFontFamily != new.novelFontFamily
            || old.customFontFileName != new.customFontFileName
            || old.activeBackgroundHex != new.activeBackgroundHex
            || old.activeTextHex != new.activeTextHex
            || old.isActiveThemeDark != new.isActiveThemeDark
            || old.pageTurnStyle != new.pageTurnStyle
    }

    func load(
        chapterURL: URL,
        rootDir: URL,
        annotations: [AnnotationItem],
        preferences: ReaderPreferences,
        customFontURL: URL?,
        isBookRTL: Bool,
        targetFraction: Double,
        navigationToken: UUID,
        focusAnnotationId: UUID? = nil,
        isControlsVisible: Bool = false
    ) {
        self.isControlsVisible = isControlsVisible
        let urlChanged = (currentChapterURL != chapterURL || currentRootDir != rootDir)
        let navChanged = (lastNavigationToken != navigationToken)
        let prefsChanged = epubStyleNeedsReload(from: currentPreferences, to: preferences)
        let excerptsChanged = (currentAnnotations.filter(\.kind.isNovelExcerpt) != annotations.filter(\.kind.isNovelExcerpt))
        let styleOrDataChanged = (
            prefsChanged ||
            excerptsChanged ||
            currentCustomFontURL != customFontURL ||
            self.isBookRTL != isBookRTL
        )

        currentChapterURL = chapterURL
        currentRootDir = rootDir
        currentPreferences = preferences
        currentAnnotations = annotations
        currentCustomFontURL = customFontURL
        self.isBookRTL = isBookRTL
        lastNavigationToken = navigationToken

        if urlChanged || navChanged {
            pendingTargetFraction = targetFraction
            activeTargetFraction = targetFraction
            pendingFocusAnnotationId = focusAnnotationId
            userInteractedInChapter = false
        } else if let focusAnnotationId, pendingFocusAnnotationId != focusAnnotationId {
            pendingFocusAnnotationId = focusAnnotationId
        }

        guard isViewLoaded else { return }

        if urlChanged {
            isChapterTurnTriggered = false
            totalPagesInChapter = 1
            currentPageInChapter = 0
            currentInnerFraction = max(0, min(1, targetFraction < 0 ? 1 : targetFraction))
            detectedVertical = false
            detectedVerticalRL = false
            configureScrollViewForMode()
            webView.loadFileURL(chapterURL, allowingReadAccessTo: rootDir)
        } else if styleOrDataChanged {
            if !navChanged && pendingTargetFraction == nil {
                pendingTargetFraction = currentInnerFraction
                activeTargetFraction = currentInnerFraction
            }
            configureScrollViewForMode()
            applyStylingAndHighlights()
        } else if navChanged {
            applyPendingJump(animated: false)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isChapterTurnTriggered = false
        configureScrollViewForMode()
        applyStylingAndHighlights()
    }

    private func configureScrollViewForMode() {
        let sv = webView.scrollView
        if isScrollMode {
            sv.isPagingEnabled = false
            sv.isScrollEnabled = true
            sv.alwaysBounceHorizontal = detectedVerticalRL
            sv.alwaysBounceVertical = !detectedVerticalRL
            sv.showsHorizontalScrollIndicator = false
            sv.showsVerticalScrollIndicator = false
        } else {
            sv.isPagingEnabled = true
            sv.isScrollEnabled = true
            sv.alwaysBounceHorizontal = true
            sv.alwaysBounceVertical = false
            sv.showsHorizontalScrollIndicator = false
            sv.showsVerticalScrollIndicator = false
        }
    }

    private func resolvedCustomFontCSS() -> (fontFaceCSS: String, fontFamilyCSS: String) {
        let p = currentPreferences
        guard p.novelFontFamily == .custom,
              let sourceFontURL = currentCustomFontURL,
              let rootDir = currentRootDir,
              FileManager.default.fileExists(atPath: sourceFontURL.path) else {
            return ("", p.novelFontFamily.cssFontFamily)
        }

        let stagingDir = rootDir.appendingPathComponent(".yuexia_fonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let stagedURL = stagingDir.appendingPathComponent(sourceFontURL.lastPathComponent)

        let shouldCopy: Bool = {
            if !FileManager.default.fileExists(atPath: stagedURL.path) { return true }
            let srcSize = (try? FileManager.default.attributesOfItem(atPath: sourceFontURL.path)[.size] as? NSNumber)?.intValue
            let dstSize = (try? FileManager.default.attributesOfItem(atPath: stagedURL.path)[.size] as? NSNumber)?.intValue
            return srcSize != dstSize
        }()

        if shouldCopy {
            try? FileManager.default.removeItem(at: stagedURL)
            try? FileManager.default.copyItem(at: sourceFontURL, to: stagedURL)
        }

        guard FileManager.default.fileExists(atPath: stagedURL.path) else {
            return ("", p.novelFontFamily.cssFontFamily)
        }

        let ext = stagedURL.pathExtension.lowercased()
        let format = (ext == "otf") ? "opentype" : "truetype"
        let fontFace = """
        @font-face {
          font-family: 'YueXiaCustomFont';
          src: url('\(stagedURL.absoluteString)') format('\(format)');
          font-weight: normal;
          font-style: normal;
          font-display: swap;
        }
        """
        return (fontFace, "'YueXiaCustomFont', -apple-system, sans-serif")
    }

    func applyStylingAndHighlights() {
        let p = currentPreferences
        let fg = p.activeTextHex
        let (fontFaceCSS, fontCss) = resolvedCustomFontCSS()
        let lineHeight = max(1.15, (p.novelFontSize + p.novelLineSpacing) / max(10, p.novelFontSize))
        let indent = p.novelFirstLineIndent ? "2em" : "0"

        let vw = max(200, Int(floor(webView.bounds.width)))
        let vh = max(200, Int(floor(webView.bounds.height)))
        let hPad = max(8, Int(round(p.novelHorizontalMargin)))
        let vPad = max(8, Int(round(p.novelVerticalMargin)))
        let bodyH = max(120, vh - vPad * 2)
        let colW = max(120, vw - hPad * 2)
        let colGap = hPad * 2
        let maxMediaHeight = max(120, bodyH - 8)
        let scrollModeFlag = isScrollMode ? "true" : "false"

        let quotesPayload: [[String: Any]] = currentAnnotations.compactMap { ann in
            guard ann.kind.isNovelExcerpt, !ann.quoteText.isEmpty else { return nil }
            return [
                "id": ann.id.uuidString,
                "text": ann.quoteText,
                "color": ann.color.cssHex,
                "kind": ann.kind.rawValue,
                "offset": ann.rangeLocation ?? -1
            ]
        }
        let jsonQuotes = (try? JSONSerialization.data(withJSONObject: quotesPayload))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let focusIdString = pendingFocusAnnotationId?.uuidString ?? ""

        let safeFontFace = fontFaceCSS.replacingOccurrences(of: "`", with: "\\`")
        let safeFontCss = fontCss.replacingOccurrences(of: "`", with: "\\`")

        let js = """
        (function() {
          var prevStyle = document.getElementById('yuexia-style');
          if (prevStyle) { prevStyle.textContent = ''; }

          var htmlCS = document.documentElement ? getComputedStyle(document.documentElement) : null;
          var bodyCS = document.body ? getComputedStyle(document.body) : null;
          var htmlWM = htmlCS ? (htmlCS.writingMode || htmlCS.webkitWritingMode || '') : '';
          var bodyWM = bodyCS ? (bodyCS.writingMode || bodyCS.webkitWritingMode || '') : '';
          var wm = (bodyWM.indexOf('vertical') !== -1) ? bodyWM : htmlWM;
          var isVertical = (wm.indexOf('vertical') !== -1);
          var isVerticalRL = (wm === 'vertical-rl');

          var scrollMode = \(scrollModeFlag);
          var vw = \(vw);
          var vh = \(vh);
          var hPad = \(hPad);
          var vPad = \(vPad);
          var bodyH = \(bodyH);
          var colW = \(colW);
          var colGap = \(colGap);
          var maxMediaH = \(maxMediaHeight);

          var style = prevStyle;
          if (!style) {
            style = document.createElement('style');
            style.id = 'yuexia-style';
            (document.head || document.documentElement).appendChild(style);
          }

          var layoutCSS = '';
          if (!scrollMode) {
            if (isVertical) {
              layoutCSS = `
                html {
                  height: ${vh}px !important;
                  margin: 0 !important;
                  padding: 0 !important;
                  overflow-y: hidden !important;
                  box-sizing: border-box !important;
                }
                body {
                  height: ${bodyH}px !important;
                  margin: ${vPad}px 0 !important;
                  padding: 0 ${hPad}px !important;
                  box-sizing: border-box !important;
                }
              `;
            } else {
              layoutCSS = `
                html {
                  height: ${vh}px !important;
                  margin: 0 !important;
                  padding: 0 !important;
                  overflow-y: hidden !important;
                  box-sizing: border-box !important;
                }
                body {
                  height: ${bodyH}px !important;
                  margin: ${vPad}px 0 !important;
                  padding: 0 ${hPad}px !important;
                  box-sizing: border-box !important;
                  column-width: ${colW}px !important;
                  -webkit-column-width: ${colW}px !important;
                  column-gap: ${colGap}px !important;
                  -webkit-column-gap: ${colGap}px !important;
                  column-fill: auto !important;
                  overflow-wrap: break-word;
                }
              `;
            }
          } else {
            layoutCSS = `
              html, body {
                margin: 0 !important;
                padding: ${vPad}px ${hPad}px 60px ${hPad}px !important;
                box-sizing: border-box !important;
              }
            `;
          }

          var mediaMaxH = scrollMode ? '90vh' : (maxMediaH + 'px');
          style.textContent = `
            \(safeFontFace)
            html, body {
              background-color: transparent !important;
              color: \(fg) !important;
              font-family: \(safeFontCss);
              font-size: \(p.novelFontSize)px;
              line-height: \(String(format: "%.2f", lineHeight));
              letter-spacing: \(p.novelLetterSpacing)px;
              -webkit-user-select: text !important;
              -webkit-touch-callout: default;
            }
            ${layoutCSS}
            :where(p) {
              text-indent: \(indent);
              margin-block-start: 0;
              margin-block-end: \(p.novelParagraphSpacing)px;
              orphans: 1;
              widows: 1;
            }
            :where(h1, h2) {
              text-indent: 0;
              font-weight: 600;
              font-size: \(p.novelFontSize + 6)px;
              line-height: 1.35;
              margin-block-start: 18px;
              margin-block-end: 20px;
            }
            img, svg {
              max-width: 100% !important;
              max-height: ${mediaMaxH} !important;
              object-fit: contain !important;
              break-inside: avoid !important;
              -webkit-column-break-inside: avoid !important;
              page-break-inside: avoid !important;
            }
            img { width: auto; height: auto; border-radius: 6px; }
            figure {
              break-inside: avoid !important;
              -webkit-column-break-inside: avoid !important;
              page-break-inside: avoid !important;
            }
            a { color: #40A6FA; }
          `;

          // Restore saved highlights with context offset matching
          if (document.body) {
            var existingMarks = document.querySelectorAll('span.yuexia-mark');
            existingMarks.forEach(function(el) {
              var parent = el.parentNode;
              if (!parent) return;
              while (el.firstChild) {
                parent.insertBefore(el.firstChild, el);
              }
              parent.removeChild(el);
            });
            document.body.normalize();

            function collectTextNodes() {
              var list = [];
              var total = 0;
              var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
                acceptNode: function(node) {
                  var p = node.parentElement;
                  if (!p) return NodeFilter.FILTER_REJECT;
                  var tag = p.tagName;
                  if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT') {
                    return NodeFilter.FILTER_REJECT;
                  }
                  return node.nodeValue.length > 0 ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
                }
              }, false);
              var n;
              while ((n = walker.nextNode())) {
                var len = n.nodeValue.length;
                list.push({ node: n, start: total, end: total + len });
                total += len;
              }
              return list;
            }

            function wrapRange(nodes, startOff, endOff, item) {
              var targets = [];
              for (var i = 0; i < nodes.length; i++) {
                var info = nodes[i];
                if (info.end <= startOff) continue;
                if (info.start >= endOff) break;
                var localStart = Math.max(0, startOff - info.start);
                var localEnd = Math.min(info.node.nodeValue.length, endOff - info.start);
                if (localEnd > localStart) {
                  targets.push({ node: info.node, start: localStart, end: localEnd });
                }
              }
              for (var j = targets.length - 1; j >= 0; j--) {
                var t = targets[j];
                var textNode = t.node;
                if (t.end < textNode.nodeValue.length) {
                  textNode.splitText(t.end);
                }
                if (t.start > 0) {
                  textNode = textNode.splitText(t.start);
                }
                var span = document.createElement('span');
                span.className = 'yuexia-mark';
                span.setAttribute('data-annotation-id', item.id);
                if (item.kind === 'textUnderline') {
                  span.style.textDecoration = 'underline';
                  span.style.textDecorationColor = item.color;
                  span.style.textDecorationThickness = '2px';
                  span.style.textUnderlineOffset = '2px';
                } else {
                  span.style.backgroundColor = item.color + '\(p.isActiveThemeDark ? "47" : "52")';
                  span.style.borderRadius = '3px';
                }
                if (textNode.parentNode) {
                  textNode.parentNode.insertBefore(span, textNode);
                  span.appendChild(textNode);
                }
              }
            }

            var items = \(jsonQuotes);
            var usedRanges = [];
            items.forEach(function(item) {
              var q = item.text;
              if (!q || q.length < 1) return;
              var nodes = collectTextNodes();
              var fullText = nodes.map(function(x) { return x.node.nodeValue; }).join('');
              var matches = [];
              var pos = 0;
              while (pos <= fullText.length) {
                var idx = fullText.indexOf(q, pos);
                if (idx === -1) break;
                matches.push(idx);
                pos = idx + Math.max(1, q.length);
              }
              if (matches.length === 0) return;

              var chosen = matches[0];
              if (typeof item.offset === 'number' && item.offset >= 0) {
                var bestDist = Infinity;
                for (var m = 0; m < matches.length; m++) {
                  var d = Math.abs(matches[m] - item.offset);
                  if (d < bestDist) {
                    bestDist = d;
                    chosen = matches[m];
                  }
                }
              } else {
                for (var m = 0; m < matches.length; m++) {
                  var candStart = matches[m];
                  var candEnd = candStart + q.length;
                  var overlaps = usedRanges.some(function(r) {
                    return !(candEnd <= r[0] || candStart >= r[1]);
                  });
                  if (!overlaps) {
                    chosen = candStart;
                    break;
                  }
                }
              }
              usedRanges.push([chosen, chosen + q.length]);
              wrapRange(nodes, chosen, chosen + q.length, item);
            });

            var focusId = "\(focusIdString)";
            if (focusId) {
              var focusEl = document.querySelector('span.yuexia-mark[data-annotation-id="' + focusId + '"]');
              if (focusEl) {
                var fr = focusEl.getBoundingClientRect();
                focusEl.style.outline = '2px solid currentColor';
                focusEl.style.outlineOffset = '2px';
                setTimeout(function() {
                  if (focusEl) {
                    focusEl.style.outline = '';
                    focusEl.style.outlineOffset = '';
                  }
                }, 1500);
                var fsw = Math.max(
                  document.documentElement ? document.documentElement.scrollWidth : 0,
                  document.body ? document.body.scrollWidth : 0,
                  vw
                );
                window.webkit.messageHandlers.yuexiaBridge.postMessage({
                  type: 'focusAnnotationLocation',
                  rectLeft: fr.left,
                  rectTop: fr.top,
                  scrollWidth: fsw,
                  scrollMode: scrollMode,
                  isVerticalRL: isVerticalRL
                });
              }
            }
          }

          // Bind delegated click handler once for annotations, footnotes, and images
          if (!window.__yuexiaClickBound) {
            window.__yuexiaClickBound = true;
            document.addEventListener('click', function(ev) {
              var target = ev.target;
              if (!target || !target.closest) return;

              var mark = target.closest('span.yuexia-mark');
              if (mark) {
                var annId = mark.getAttribute('data-annotation-id');
                if (annId) {
                  var mr = mark.getBoundingClientRect();
                  window.__yuexiaLastClick = Date.now();
                  ev.preventDefault();
                  ev.stopPropagation();
                  window.webkit.messageHandlers.yuexiaBridge.postMessage({
                    type: 'annotationTap',
                    id: annId,
                    rect: { x: mr.left, y: mr.top, width: mr.width, height: mr.height }
                  });
                  return;
                }
              }

              var link = target.closest('a[href]');
              if (link) {
                var href = link.getAttribute('href') || '';
                var epubType = (link.getAttribute('epub:type') || link.getAttributeNS('http://www.idpf.org/2007/ops', 'type') || '').toLowerCase();
                var role = (link.getAttribute('role') || '').toLowerCase();
                var cls = (link.className || '').toString().toLowerCase();
                var parentSup = link.closest('sup');
                var linkText = (link.textContent || '').trim();
                var hasFragment = href.indexOf('#') !== -1;
                var isFootnoteLike = (
                  epubType.indexOf('noteref') !== -1 ||
                  role === 'doc-noteref' ||
                  cls.indexOf('footnote') !== -1 ||
                  cls.indexOf('noteref') !== -1 ||
                  cls.indexOf('duokan-footnote') !== -1 ||
                  (hasFragment && (parentSup !== null || /^\\[?\\d+\\]?$|^[\\*†‡※注]+$/.test(linkText) || linkText.length <= 4))
                );

                if (isFootnoteLike && hasFragment) {
                  window.__yuexiaLastClick = Date.now();
                  ev.preventDefault();
                  ev.stopPropagation();

                  var rect = link.getBoundingClientRect();
                  var frag = href.split('#').slice(1).join('#');
                  var decodedFrag = frag;
                  try { decodedFrag = decodeURIComponent(frag); } catch(e) {}
                  var isSameDoc = (href.charAt(0) === '#') || (href.split('#')[0] === '');
                  var content = '';
                  if (isSameDoc && decodedFrag) {
                    var targetEl = document.getElementById(decodedFrag) || document.querySelector('[name="' + decodedFrag.replace(/"/g, '\\"') + '"]');
                    if (targetEl) {
                      var container = targetEl.closest('aside, li, dd, div.footnote, p') || targetEl;
                      var clone = container.cloneNode(true);
                      if (clone.querySelectorAll) {
                        clone.querySelectorAll('a[epub\\\\:type="backlink"], a[role="doc-backlink"], a.footnote-backref').forEach(function(b) {
                          b.remove();
                        });
                      }
                      content = (clone.textContent || '').replace(/\\s+/g, ' ').trim();
                      if (!content && container.parentElement) {
                        content = (container.parentElement.textContent || '').replace(/\\s+/g, ' ').trim();
                      }
                    }
                  }

                  window.webkit.messageHandlers.yuexiaBridge.postMessage({
                    type: 'footnoteTap',
                    title: linkText || '注释',
                    content: content,
                    href: href,
                    rect: { x: rect.left, y: rect.top, width: rect.width, height: rect.height }
                  });
                  return;
                }
              }

              var imgEl = target.closest('img');
              if (imgEl) {
                var r = imgEl.getBoundingClientRect();
                if (r.width >= 48 || r.height >= 48) {
                  var src = imgEl.currentSrc || imgEl.getAttribute('src') || '';
                  if (src) {
                    window.__yuexiaLastClick = Date.now();
                    ev.preventDefault();
                    ev.stopPropagation();
                    window.webkit.messageHandlers.yuexiaBridge.postMessage({
                      type: 'imageTap',
                      src: src,
                      alt: imgEl.getAttribute('alt') || ''
                    });
                    return;
                  }
                }
              }

              var svgEl = target.closest('svg');
              if (svgEl) {
                var sr = svgEl.getBoundingClientRect();
                if (sr.width >= 48 || sr.height >= 48) {
                  var svgImg = svgEl.querySelector('image');
                  if (svgImg) {
                    var rawHref = svgImg.getAttribute('href') || svgImg.getAttributeNS('http://www.w3.org/1999/xlink', 'href') || '';
                    if (rawHref) {
                      var resolved = rawHref;
                      try { resolved = new URL(rawHref, document.baseURI).href; } catch(e) {}
                      window.__yuexiaLastClick = Date.now();
                      ev.preventDefault();
                      ev.stopPropagation();
                      window.webkit.messageHandlers.yuexiaBridge.postMessage({
                        type: 'imageTap',
                        src: resolved,
                        alt: ''
                      });
                      return;
                    }
                  }
                }
              }
            }, true);
          }

          window.__yuexiaReportMetrics = function() {
            var sw = Math.max(
              document.documentElement ? document.documentElement.scrollWidth : 0,
              document.body ? document.body.scrollWidth : 0,
              vw
            );
            var totalPages = scrollMode ? 1 : Math.max(1, Math.ceil((sw - 2) / vw));
            window.webkit.messageHandlers.yuexiaBridge.postMessage({
              type: 'layoutMetrics',
              totalPages: totalPages,
              scrollWidth: sw,
              isVertical: isVertical,
              isVerticalRL: isVerticalRL
            });
          };

          window.__yuexiaReportMetrics();
          requestAnimationFrame(function() {
            window.__yuexiaReportMetrics();
          });
          if (document.fonts && document.fonts.ready) {
            document.fonts.ready.then(function() {
              window.__yuexiaReportMetrics();
            });
          }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context else { return }

        let highlightAction = UIAction(title: "高亮", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.captureSelectionAndSend(action: .highlight)
        }
        let menu = UIMenu(title: "", options: .displayInline, children: [highlightAction])
        builder.insertChild(menu, atStartOfMenu: .standardEdit)
    }

    private func captureSelectionAndSend(action: NovelSelectionAction) {
        let js = """
        (function() {
          var sel = window.getSelection();
          if (!sel || sel.rangeCount === 0) return null;
          var text = sel.toString();
          if (!text) return null;
          var range = sel.getRangeAt(0);
          var offset = 0;
          if (document.body) {
            var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
              acceptNode: function(node) {
                var p = node.parentElement;
                if (!p) return NodeFilter.FILTER_REJECT;
                var tag = p.tagName;
                if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT') return NodeFilter.FILTER_REJECT;
                return NodeFilter.FILTER_ACCEPT;
              }
            }, false);
            var n;
            while ((n = walker.nextNode())) {
              if (n === range.startContainer) {
                offset += range.startOffset;
                break;
              }
              offset += n.nodeValue.length;
            }
          }
          sel.removeAllRanges();
          return { text: text, offset: offset, length: text.length };
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let dict = result as? [String: Any],
                  let rawText = dict["text"] as? String else { return }
            let clean = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let rawOffset = (dict["offset"] as? NSNumber)?.intValue ?? 0
            let leadingTrim = rawText.prefix(while: { $0.isWhitespace || $0.isNewline }).count
            let adjustedOffset = max(0, rawOffset + leadingTrim)
            let range = NSRange(location: adjustedOffset, length: clean.count)
            self?.onCreateAnnotation?(action, clean, range)
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "yuexiaBridge",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "layoutMetrics":
            let pages = max(1, (body["totalPages"] as? NSNumber)?.intValue ?? 1)
            let isVert = (body["isVertical"] as? Bool) ?? false
            let isVertRL = (body["isVerticalRL"] as? Bool) ?? false

            let modeChanged = (detectedVertical != isVert || detectedVerticalRL != isVertRL)
            let pagesChanged = (totalPagesInChapter != pages)
            detectedVertical = isVert
            detectedVerticalRL = isVertRL
            totalPagesInChapter = pages
            if modeChanged {
                configureScrollViewForMode()
                onWritingModeChanged?(isVert, isVertRL)
            }
            if pendingTargetFraction == nil && !userInteractedInChapter && (pagesChanged || modeChanged) {
                pendingTargetFraction = activeTargetFraction
            }
            applyPendingJump(animated: false)
            reportCurrentProgress()

        case "annotationTap":
            if let idStr = body["id"] as? String,
               let uuid = UUID(uuidString: idStr),
               let tapped = currentAnnotations.first(where: { $0.id == uuid }) {
                let rectDict = body["rect"] as? [String: Any]
                let vw = max(60.0, Double(webView.bounds.width))
                let vh = max(80.0, Double(webView.bounds.height))
                let x = max(20.0, min(vw - 20.0, (rectDict?["x"] as? NSNumber)?.doubleValue ?? vw * 0.5))
                let y = max(44.0, min(vh - 44.0, (rectDict?["y"] as? NSNumber)?.doubleValue ?? vh * 0.5))
                let w = max(2.0, min(vw - x, (rectDict?["width"] as? NSNumber)?.doubleValue ?? 24.0))
                let h = max(16.0, min(vh - y, (rectDict?["height"] as? NSNumber)?.doubleValue ?? 24.0))
                onTapAnnotation?(tapped, CGRect(x: x, y: y, width: w, height: h))
            }

        case "focusAnnotationLocation":
            pendingFocusAnnotationId = nil
            pendingTargetFraction = nil
            userInteractedInChapter = true
            let rectLeft = CGFloat((body["rectLeft"] as? NSNumber)?.doubleValue ?? 0)
            let rectTop = CGFloat((body["rectTop"] as? NSNumber)?.doubleValue ?? 0)
            let scrollMode = (body["scrollMode"] as? Bool) ?? isScrollMode
            let isVertRL = (body["isVerticalRL"] as? Bool) ?? detectedVerticalRL
            let sv = webView.scrollView
            let vw = max(1, webView.bounds.width)
            let vh = max(1, webView.bounds.height)

            isApplyingJump = true
            defer { isApplyingJump = false }

            if scrollMode && !isVertRL {
                let maxY = max(0, sv.contentSize.height - vh)
                let targetY = max(0, min(maxY, sv.contentOffset.y + rectTop - vh * 0.35))
                sv.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
            } else {
                let docX = sv.contentOffset.x + rectLeft
                let pageOffsetX = floor(max(0, docX) / vw) * vw
                let maxX = max(0, sv.contentSize.width - vw)
                let targetX = max(0, min(maxX, pageOffsetX))
                sv.setContentOffset(CGPoint(x: targetX, y: 0), animated: false)
            }
            reportCurrentProgress()

        case "footnoteTap":
            let title = (body["title"] as? String) ?? "注释"
            var content = (body["content"] as? String) ?? ""
            let href = (body["href"] as? String) ?? ""
            let rectDict = body["rect"] as? [String: Any]
            let anchorRect = CGRect(
                x: max(16, min(webView.bounds.width - 16, (rectDict?["x"] as? NSNumber)?.doubleValue ?? Double(webView.bounds.midX))),
                y: max(16, min(webView.bounds.height - 16, (rectDict?["y"] as? NSNumber)?.doubleValue ?? Double(webView.bounds.midY))),
                width: max(1, (rectDict?["width"] as? NSNumber)?.doubleValue ?? 1),
                height: max(1, (rectDict?["height"] as? NSNumber)?.doubleValue ?? 1)
            )
            if content.isEmpty, !href.isEmpty {
                content = resolveExternalFootnote(href: href) ?? ""
            }
            if !content.isEmpty {
                onTapFootnote?(EpubFootnotePayload(title: title, content: content, anchorRect: anchorRect))
            }

        case "imageTap":
            let src = (body["src"] as? String) ?? ""
            let alt = (body["alt"] as? String) ?? ""
            guard !src.isEmpty else { return }
            if src.hasPrefix("data:") {
                onTapImage?(nil, src, alt)
            } else if let url = URL(string: src) {
                onTapImage?(url, nil, alt)
            }

        default:
            break
        }
    }

    private func resolveExternalFootnote(href: String) -> String? {
        guard let currentURL = currentChapterURL else { return nil }
        let parts = href.components(separatedBy: "#")
        guard parts.count >= 2 else { return nil }
        let filePart = parts[0].removingPercentEncoding ?? parts[0]
        let fragment = parts.dropFirst().joined(separator: "#").removingPercentEncoding ?? parts[1]
        guard !fragment.isEmpty else { return nil }

        let targetURL = filePart.isEmpty
            ? currentURL
            : currentURL.deletingLastPathComponent().appendingPathComponent(filePart)
        guard let html = try? String(contentsOf: targetURL, encoding: .utf8) else { return nil }

        let escapedFrag = NSRegularExpression.escapedPattern(for: fragment)
        let blockPattern = "<(aside|li|dd|div|p)[^>]*(?:id|name)\\s*=\\s*[\"']\(escapedFrag)[\"'][^>]*>([\\s\\S]*?)</\\1>"
        if let regex = try? NSRegularExpression(pattern: blockPattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) {
            let raw = (html as NSString).substring(with: match.range(at: 2))
            let cleaned = stripFootnoteHTML(raw)
            if !cleaned.isEmpty { return cleaned }
        }

        // Fallback: anchor with id inside a container
        let anchorPattern = "<(?:a|span)[^>]*(?:id|name)\\s*=\\s*[\"']\(escapedFrag)[\"'][^>]*>[\\s\\S]*?</(?:a|span)>([\\s\\S]{1,1200}?)</(?:aside|li|dd|div|p)>"
        if let regex = try? NSRegularExpression(pattern: anchorPattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) {
            let raw = (html as NSString).substring(with: match.range(at: 1))
            let cleaned = stripFootnoteHTML(raw)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    private func stripFootnoteHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "<a[^>]*epub:type\\s*=\\s*[\"']backlink[\"'][^>]*>[\\s\\S]*?</a>", with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Pagination, Scroll & Progress

    private func applyPendingJump(animated: Bool) {
        guard let fraction = pendingTargetFraction else { return }
        pendingTargetFraction = nil

        let sv = webView.scrollView
        let vw = max(1, webView.bounds.width)
        let vh = max(1, webView.bounds.height)

        isApplyingJump = true
        defer { isApplyingJump = false }

        if isScrollMode {
            if contentFlowsRTL {
                let maxX = max(0, sv.contentSize.width - vw)
                let targetX = fraction < 0 ? 0 : max(0, maxX - CGFloat(min(1, max(0, fraction))) * maxX)
                sv.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
            } else {
                let maxY = max(0, sv.contentSize.height - vh)
                let targetY = fraction < 0 ? maxY : CGFloat(min(1, max(0, fraction))) * maxY
                sv.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
            }
            return
        }

        let total = max(1, totalPagesInChapter)
        let targetPage: Int = {
            if fraction < 0 { return total - 1 }
            let clamped = min(1.0, max(0.0, fraction))
            return min(total - 1, max(0, Int(round(clamped * Double(max(1, total - 1))))))
        }()

        let maxX = max(0, sv.contentSize.width - vw)
        let targetX: CGFloat = contentFlowsRTL
            ? max(0, maxX - CGFloat(targetPage) * vw)
            : min(maxX, CGFloat(targetPage) * vw)
        sv.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
        currentPageInChapter = targetPage
        currentInnerFraction = total <= 1 ? 0 : Double(targetPage) / Double(total - 1)
    }

    private func reportCurrentProgress() {
        let sv = webView.scrollView
        let vw = max(1, webView.bounds.width)
        let vh = max(1, webView.bounds.height)

        if isScrollMode {
            if contentFlowsRTL {
                let maxX = max(1, sv.contentSize.width - vw)
                let frac = sv.contentSize.width <= vw ? 0 : min(1.0, max(0.0, Double(maxX - sv.contentOffset.x) / Double(maxX)))
                currentPageInChapter = 0
                currentInnerFraction = frac
                onProgressChanged?(0, 1, frac)
            } else {
                let maxY = max(1, sv.contentSize.height - vh)
                let frac = sv.contentSize.height <= vh ? 0 : min(1.0, max(0.0, Double(sv.contentOffset.y) / Double(maxY)))
                currentPageInChapter = 0
                currentInnerFraction = frac
                onProgressChanged?(0, 1, frac)
            }
            return
        }

        let total = max(1, totalPagesInChapter)
        let maxX = max(0, sv.contentSize.width - vw)
        let page: Int
        if total <= 1 {
            page = 0
        } else if contentFlowsRTL {
            let distFromRight = max(0, maxX - sv.contentOffset.x)
            page = min(total - 1, max(0, Int(round(distFromRight / vw))))
        } else {
            page = min(total - 1, max(0, Int(round(max(0, sv.contentOffset.x) / vw))))
        }

        let frac = total <= 1 ? 0.0 : Double(page) / Double(total - 1)
        currentPageInChapter = page
        currentInnerFraction = frac
        onProgressChanged?(page, total, frac)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        userInteractedInChapter = true
        isScrollPullBookmarkActive = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isScrollMode && !detectedVerticalRL && scrollView.isTracking else { return }
        let pull = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
        if pull > 4 {
            isScrollPullBookmarkActive = true
            onPullBookmarkChanged?(pull, true)
        } else if isScrollPullBookmarkActive {
            isScrollPullBookmarkActive = false
            onPullBookmarkChanged?(0, true)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if !isApplyingJump {
            reportCurrentProgress()
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if !isApplyingJump {
            reportCurrentProgress()
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if isScrollMode && !detectedVerticalRL && isScrollPullBookmarkActive {
            let pull = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
            isScrollPullBookmarkActive = false
            onPullBookmarkEnded?(pull, true)
        }

        if !decelerate && !isApplyingJump {
            reportCurrentProgress()
        }

        guard !isScrollMode, !isChapterTurnTriggered else { return }
        let vw = max(1, webView.bounds.width)
        let maxX = max(0, scrollView.contentSize.width - vw)
        let offsetX = scrollView.contentOffset.x
        let threshold: CGFloat = 44

        if offsetX > maxX + threshold {
            isChapterTurnTriggered = true
            if contentFlowsRTL {
                onRequestPreviousChapter?()
            } else {
                onRequestNextChapter?()
            }
        } else if offsetX < -threshold {
            isChapterTurnTriggered = true
            if contentFlowsRTL {
                onRequestNextChapter?()
            } else {
                onRequestPreviousChapter?()
            }
        }
    }

    private func turnNextPage() {
        userInteractedInChapter = true
        let total = max(1, totalPagesInChapter)
        if currentPageInChapter + 1 < total {
            let nextPage = currentPageInChapter + 1
            let vw = max(1, webView.bounds.width)
            let maxX = max(0, webView.scrollView.contentSize.width - vw)
            let targetX = contentFlowsRTL
                ? max(0, maxX - CGFloat(nextPage) * vw)
                : min(maxX, CGFloat(nextPage) * vw)
            let animated = currentPreferences.pageTurnStyle != .none
            webView.scrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
            if !animated {
                reportCurrentProgress()
            }
        } else {
            onRequestNextChapter?()
        }
    }

    private func turnPreviousPage() {
        userInteractedInChapter = true
        if currentPageInChapter > 0 {
            let prevPage = currentPageInChapter - 1
            let vw = max(1, webView.bounds.width)
            let maxX = max(0, webView.scrollView.contentSize.width - vw)
            let targetX = contentFlowsRTL
                ? max(0, maxX - CGFloat(prevPage) * vw)
                : min(maxX, CGFloat(prevPage) * vw)
            let animated = currentPreferences.pageTurnStyle != .none
            webView.scrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
            if !animated {
                reportCurrentProgress()
            }
        } else {
            onRequestPreviousChapter?()
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in: self.view)
        if isControlsVisible && pt.y >= view.bounds.height - 280 {
            return
        }
        let checkJS = """
        (function() {
          var sel = window.getSelection().toString();
          var el = document.elementFromPoint(\(pt.x), \(pt.y));
          var interactive = false;
          if (el && el.closest) {
            if (el.closest('span.yuexia-mark, a[href]')) {
              interactive = true;
            } else {
              var media = el.closest('img, svg');
              if (media) {
                var r = media.getBoundingClientRect();
                if (r.width >= 48 || r.height >= 48) { interactive = true; }
              }
            }
          }
          return {
            sel: sel,
            interactive: interactive,
            lastClick: window.__yuexiaLastClick || 0,
            now: Date.now()
          };
        })();
        """
        webView.evaluateJavaScript(checkJS) { [weak self] res, _ in
            guard let self else { return }
            if let dict = res as? [String: Any] {
                if let str = dict["sel"] as? String, !str.isEmpty { return }
                if let interactive = dict["interactive"] as? Bool, interactive { return }
                let lastClick = (dict["lastClick"] as? NSNumber)?.doubleValue ?? 0
                let now = (dict["now"] as? NSNumber)?.doubleValue ?? 0
                if now > 0 && (now - lastClick) < 350 { return }
            }

            let w = max(1, self.view.bounds.width)
            let h = max(1, self.view.bounds.height)
            let nx = pt.x / w
            let ny = pt.y / h

            if !self.isScrollMode && ny > 0.15 && ny < 0.85 {
                if nx < 0.26 {
                    if self.effectiveRTL {
                        self.turnNextPage()
                    } else {
                        self.turnPreviousPage()
                    }
                    return
                } else if nx > 0.74 {
                    if self.effectiveRTL {
                        self.turnPreviousPage()
                    } else {
                        self.turnNextPage()
                    }
                    return
                }
            }
            if nx >= 0.28 && nx <= 0.72 && ny >= 0.24 && ny <= 0.76 {
                self.onTapCenter?()
            }
        }
    }
}
