import SwiftUI
import WebKit

struct EpubWebView: UIViewControllerRepresentable {
    let chapterURL: URL
    let rootDirectoryURL: URL
    let annotations: [AnnotationItem]
    let preferences: ReaderPreferences
    let onTapCenter: () -> Void
    let onRequestPreviousChapter: () -> Void
    let onRequestNextChapter: () -> Void
    let onCreateAnnotation: (NovelSelectionAction, String) -> Void

    func makeUIViewController(context: Context) -> EpubChapterWebViewController {
        let vc = EpubChapterWebViewController()
        vc.onTapCenter = onTapCenter
        vc.onRequestPreviousChapter = onRequestPreviousChapter
        vc.onRequestNextChapter = onRequestNextChapter
        vc.onCreateAnnotation = onCreateAnnotation
        vc.load(chapterURL: chapterURL, rootDir: rootDirectoryURL, annotations: annotations, preferences: preferences)
        return vc
    }

    func updateUIViewController(_ uiViewController: EpubChapterWebViewController, context: Context) {
        uiViewController.onTapCenter = onTapCenter
        uiViewController.onRequestPreviousChapter = onRequestPreviousChapter
        uiViewController.onRequestNextChapter = onRequestNextChapter
        uiViewController.onCreateAnnotation = onCreateAnnotation
        uiViewController.load(chapterURL: chapterURL, rootDir: rootDirectoryURL, annotations: annotations, preferences: preferences)
    }
}

final class EpubChapterWebViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
    var onTapCenter: (() -> Void)?
    var onRequestPreviousChapter: (() -> Void)?
    var onRequestNextChapter: (() -> Void)?
    var onCreateAnnotation: ((NovelSelectionAction, String) -> Void)?

    private var webView: WKWebView!
    private var currentChapterURL: URL?
    private var currentPreferences: ReaderPreferences = ReaderPreferences()
    private var currentAnnotations: [AnnotationItem] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "yuexiaBridge")
        webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeLeft))
        swipeLeft.direction = .left
        swipeLeft.delegate = self
        webView.addGestureRecognizer(swipeLeft)

        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeRight))
        swipeRight.direction = .right
        swipeRight.delegate = self
        webView.addGestureRecognizer(swipeRight)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        webView.addGestureRecognizer(tap)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    deinit {
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yuexiaBridge")
    }

    func load(chapterURL: URL, rootDir: URL, annotations: [AnnotationItem], preferences: ReaderPreferences) {
        let urlChanged = (currentChapterURL != chapterURL)
        currentChapterURL = chapterURL
        currentPreferences = preferences
        currentAnnotations = annotations

        guard isViewLoaded else { return }
        if urlChanged {
            webView.loadFileURL(chapterURL, allowingReadAccessTo: rootDir)
        } else {
            applyStylingAndHighlights()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        applyStylingAndHighlights()
    }

    func applyStylingAndHighlights() {
        let p = currentPreferences
        let bg = p.activeBackgroundHex
        let fg = p.activeTextHex
        let fontCss = p.novelFontFamily.cssFontFamily
        let lineHeight = max(1.15, (p.novelFontSize + p.novelLineSpacing) / max(10, p.novelFontSize))
        let indent = p.novelFirstLineIndent ? "2em" : "0"

        let quotesPayload: [[String: String]] = currentAnnotations.compactMap { ann in
            guard !ann.quoteText.isEmpty else { return nil }
            return [
                "text": ann.quoteText,
                "color": ann.color.cssHex,
                "kind": ann.kind.rawValue
            ]
        }
        let jsonQuotes = (try? JSONSerialization.data(withJSONObject: quotesPayload))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"

        let js = """
        (function() {
          var style = document.getElementById('yuexia-style');
          if (!style) {
            style = document.createElement('style');
            style.id = 'yuexia-style';
            document.head.appendChild(style);
          }
          style.textContent = `
            html, body {
              background-color: \(bg) !important;
              color: \(fg) !important;
              font-family: \(fontCss) !important;
              font-size: \(p.novelFontSize)px !important;
              line-height: \(String(format: "%.2f", lineHeight)) !important;
              letter-spacing: \(p.novelLetterSpacing)px !important;
              padding: \(p.novelVerticalMargin)px \(p.novelHorizontalMargin)px 60px \(p.novelHorizontalMargin)px !important;
              margin: 0 !important;
              -webkit-user-select: text !important;
              word-wrap: break-word;
            }
            p {
              text-indent: \(indent);
              margin-bottom: \(p.novelParagraphSpacing)px !important;
            }
            img { max-width: 100% !important; height: auto !important; border-radius: 6px; }
            a { color: #40A6FA !important; }
          `;

          // Restore saved highlights
          var existingMarks = document.querySelectorAll('span.yuexia-mark');
          existingMarks.forEach(function(el) {
            el.replaceWith(document.createTextNode(el.textContent));
          });
          var items = \(jsonQuotes);
          if (items.length > 0 && document.body) {
            items.forEach(function(item) {
              var q = item.text;
              if (!q || q.length < 2) return;
              var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null, false);
              var node;
              while ((node = walker.nextNode())) {
                var idx = node.nodeValue.indexOf(q);
                if (idx !== -1) {
                  var range = document.createRange();
                  range.setStart(node, idx);
                  range.setEnd(node, idx + q.length);
                  var span = document.createElement('span');
                  span.className = 'yuexia-mark';
                  if (item.kind === 'textUnderline') {
                    span.style.borderBottom = '2px solid ' + item.color;
                  } else {
                    span.style.backgroundColor = item.color + '4D';
                    span.style.borderRadius = '3px';
                  }
                  try { range.surroundContents(span); } catch(e) {}
                  break;
                }
              }
            });
          }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context else { return }

        let highlight = UIAction(title: "高亮", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.captureSelectionAndSend(action: .highlight)
        }
        let underline = UIAction(title: "下划线", image: UIImage(systemName: "underline")) { [weak self] _ in
            self?.captureSelectionAndSend(action: .underline)
        }
        let note = UIAction(title: "批注", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
            self?.captureSelectionAndSend(action: .note)
        }
        let tag = UIAction(title: "打标签", image: UIImage(systemName: "tag")) { [weak self] _ in
            self?.captureSelectionAndSend(action: .tag)
        }
        let menu = UIMenu(title: "", options: .displayInline, children: [highlight, underline, note, tag])
        builder.insertChild(menu, atStartOfMenu: .standardEdit)
    }

    private func captureSelectionAndSend(action: NovelSelectionAction) {
        webView.evaluateJavaScript("window.getSelection().toString()") { [weak self] result, _ in
            guard let text = result as? String else { return }
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            self?.onCreateAnnotation?(action, clean)
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {}

    @objc private func handleSwipeLeft() {
        guard currentPreferences.pageTurnStyle != .scroll else { return }
        onRequestNextChapter?()
    }

    @objc private func handleSwipeRight() {
        guard currentPreferences.pageTurnStyle != .scroll else { return }
        onRequestPreviousChapter?()
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        webView.evaluateJavaScript("window.getSelection().toString()") { [weak self] res, _ in
            guard let self else { return }
            if let str = res as? String, !str.isEmpty { return }

            let pt = gesture.location(in: self.view)
            let w = max(1, self.view.bounds.width)
            let h = max(1, self.view.bounds.height)
            let nx = pt.x / w
            let ny = pt.y / h
            if self.currentPreferences.pageTurnStyle != .scroll && ny > 0.15 && ny < 0.85 {
                if nx < 0.26 {
                    let currentY = self.webView.scrollView.contentOffset.y
                    let pageH = self.webView.bounds.height - 60
                    if currentY > 20 {
                        self.webView.scrollView.setContentOffset(CGPoint(x: 0, y: max(0, currentY - pageH)), animated: true)
                    } else {
                        self.onRequestPreviousChapter?()
                    }
                    return
                } else if nx > 0.74 {
                    let currentY = self.webView.scrollView.contentOffset.y
                    let pageH = self.webView.bounds.height - 60
                    let maxOffset = max(0, self.webView.scrollView.contentSize.height - self.webView.bounds.height)
                    if currentY + 20 < maxOffset {
                        self.webView.scrollView.setContentOffset(CGPoint(x: 0, y: min(maxOffset, currentY + pageH)), animated: true)
                    } else {
                        self.onRequestNextChapter?()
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
