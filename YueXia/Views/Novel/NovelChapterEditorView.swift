import SwiftUI
import UIKit

struct NovelChapterEditorView: View {
    @Environment(LibraryStore.self) private var store

    let chapterTitle: String
    let initialText: String
    let initialScrollFraction: Double
    let initialAnchorText: String?
    let onSave: (String) async throws -> Void
    let onCancel: () -> Void

    @State private var draftText: String
    @State private var confirmSave = false
    @State private var isSaving: Bool = false
    @State private var showingDiscardAlert: Bool = false
    @State private var saveErrorMessage: String? = nil
    @State private var showingSaveErrorAlert: Bool = false

    init(
        chapterTitle: String,
        initialText: String,
        initialScrollFraction: Double,
        initialAnchorText: String?,
        onSave: @escaping (String) async throws -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.chapterTitle = chapterTitle
        self.initialText = initialText
        self.initialScrollFraction = initialScrollFraction
        self.initialAnchorText = initialAnchorText
        self.onSave = onSave
        self.onCancel = onCancel
        _draftText = State(initialValue: initialText)
    }

    private var hasUnsavedChanges: Bool {
        draftText != initialText
    }

    private var isDarkTheme: Bool {
        store.preferences.isActiveThemeDark
    }

    private var wordCountStatusText: String {
        let currentCount = draftText.count
        let delta = currentCount - initialText.count
        if delta == 0 {
            return "\(currentCount) 字"
        } else if delta > 0 {
            return "\(currentCount) 字 (+\(delta))"
        } else {
            return "\(currentCount) 字 (\(delta))"
        }
    }

    var body: some View {
        ZStack {
            store.preferences.activeBackgroundColor
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                if store.preferences.hasActiveNovelTextProcessing {
                    processingNoticeBanner
                }

                NovelChapterTextViewRepresentable(
                    text: $draftText,
                    backgroundColor: store.preferences.activeBackgroundUIColor,
                    textColor: store.preferences.activeTextUIColor,
                    font: store.activeUIFont(size: CGFloat(store.preferences.novelFontSize)),
                    horizontalMargin: CGFloat(store.preferences.novelHorizontalMargin),
                    isDarkTheme: isDarkTheme,
                    initialScrollFraction: initialScrollFraction,
                    initialAnchorText: initialAnchorText
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
        }
        .preferredColorScheme(isDarkTheme ? .dark : .light)
        .interactiveDismissDisabled(hasUnsavedChanges || isSaving)
        .alert("放弃未保存的修改？", isPresented: $showingDiscardAlert) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃修改", role: .destructive) {
                onCancel()
            }
        } message: {
            Text("当前章节有尚未保存的更改，关闭后将不会保留。")
        }
        .alert("保存章节修改？", isPresented: $confirmSave) {
            Button("保存") { performSave() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("《\(chapterTitle)》将从 \(initialText.count) 字改为 \(draftText.count) 字。保存后将替换本机原文。")
        }
        .alert("保存失败", isPresented: $showingSaveErrorAlert) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(saveErrorMessage ?? "写入文件时发生错误，请稍后重试。")
        }
    }

    private var topBar: some View {
        LiquidGlassGroup {
            HStack(spacing: 12) {
                Button {
                    if hasUnsavedChanges {
                        showingDiscardAlert = true
                    } else {
                        onCancel()
                    }
                } label: {
                    Text("取消")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(store.preferences.activeTextColor)
                }
                .liquidGlassButton(prominent: false)
                .disabled(isSaving)

                Spacer(minLength: 4)

                VStack(spacing: 2) {
                    Text(chapterTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(store.preferences.activeTextColor)
                        .lineLimit(1)
                    Text(wordCountStatusText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(store.preferences.activeHeaderFooterColor)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)

                Spacer(minLength: 4)

                Button {
                    confirmSave = true
                } label: {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("保存")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .liquidGlassButton(prominent: true)
                .disabled(!hasUnsavedChanges || isSaving)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var processingNoticeBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .font(.caption)
            Text("正在编辑原始文本（不含繁简转换/净化/重排等临时显示效果）")
                .font(.caption)
                .lineLimit(2)
        }
        .foregroundStyle(store.preferences.activeHeaderFooterColor)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(store.preferences.activeTextColor.opacity(0.08))
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func performSave() {
        guard hasUnsavedChanges, !isSaving else { return }
        isSaving = true
        let textToSave = draftText
        Task {
            do {
                try await onSave(textToSave)
                await MainActor.run {
                    isSaving = false
                }
            } catch {
                await MainActor.run {
                    isSaving = false
                    saveErrorMessage = error.localizedDescription
                    showingSaveErrorAlert = true
                }
            }
        }
    }
}

// MARK: - UITextView Wrapper

private struct NovelChapterTextViewRepresentable: UIViewRepresentable {
    @Binding var text: String
    let backgroundColor: UIColor
    let textColor: UIColor
    let font: UIFont
    let horizontalMargin: CGFloat
    let isDarkTheme: Bool
    let initialScrollFraction: Double
    let initialAnchorText: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ChapterEditorUITextView {
        let textView = ChapterEditorUITextView()
        textView.delegate = context.coordinator
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.autocorrectionType = .no
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = false

        applyAppearance(to: textView)
        textView.text = text

        textView.initialScrollFraction = initialScrollFraction
        textView.initialAnchorText = initialAnchorText
        textView.hasPerformedInitialScroll = false

        let accessoryBar = context.coordinator.makeAccessoryToolbar(
            for: textView,
            isDarkTheme: isDarkTheme
        )
        textView.inputAccessoryView = accessoryBar

        context.coordinator.observeKeyboard(for: textView)
        return textView
    }

    func updateUIView(_ uiView: ChapterEditorUITextView, context: Context) {
        context.coordinator.parent = self
        applyAppearance(to: uiView)

        if uiView.markedTextRange == nil && uiView.text != text {
            let selected = uiView.selectedRange
            uiView.text = text
            let maxLen = (uiView.text as NSString).length
            uiView.selectedRange = NSRange(location: min(selected.location, maxLen), length: 0)
        }

        context.coordinator.updateAccessoryTheme(isDarkTheme: isDarkTheme)
        context.coordinator.updateUndoRedoButtons(for: uiView)
    }

    private func applyAppearance(to textView: ChapterEditorUITextView) {
        if textView.backgroundColor != backgroundColor {
            textView.backgroundColor = backgroundColor
        }
        if textView.textColor != textColor {
            textView.textColor = textColor
        }
        if textView.tintColor != textColor {
            textView.tintColor = textColor
        }
        if textView.font != font {
            textView.font = font
        }
        let targetAppearance: UIKeyboardAppearance = isDarkTheme ? .dark : .light
        if textView.keyboardAppearance != targetAppearance {
            textView.keyboardAppearance = targetAppearance
        }
        let side = max(12, horizontalMargin)
        let currentInset = textView.textContainerInset
        if currentInset.left != side || currentInset.right != side || currentInset.top != 12 {
            textView.textContainerInset = UIEdgeInsets(top: 12, left: side, bottom: max(currentInset.bottom, 28), right: side)
        }
    }

    static func dismantleUIView(_ uiView: ChapterEditorUITextView, coordinator: Coordinator) {
        coordinator.stopObservingKeyboard()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NovelChapterTextViewRepresentable
        private weak var trackedTextView: ChapterEditorUITextView?
        private var keyboardObservers: [NSObjectProtocol] = []
        private var undoButton: UIBarButtonItem?
        private var redoButton: UIBarButtonItem?
        private weak var accessoryToolbar: UIToolbar?

        init(parent: NovelChapterTextViewRepresentable) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            let updated = textView.text ?? ""
            if parent.text != updated {
                parent.text = updated
            }
            updateUndoRedoButtons(for: textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            updateUndoRedoButtons(for: textView)
        }

        func makeAccessoryToolbar(for textView: ChapterEditorUITextView, isDarkTheme: Bool) -> UIToolbar {
            let toolbar = UIToolbar()
            toolbar.sizeToFit()
            toolbar.barStyle = isDarkTheme ? .black : .default

            let undoItem = UIBarButtonItem(
                image: UIImage(systemName: "arrow.uturn.backward"),
                style: .plain,
                target: self,
                action: #selector(handleUndo)
            )
            undoItem.accessibilityLabel = "撤销"

            let redoItem = UIBarButtonItem(
                image: UIImage(systemName: "arrow.uturn.forward"),
                style: .plain,
                target: self,
                action: #selector(handleRedo)
            )
            redoItem.accessibilityLabel = "重做"

            let spacer = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)

            let dismissItem = UIBarButtonItem(
                title: "完成",
                style: .done,
                target: self,
                action: #selector(handleDismissKeyboard)
            )

            toolbar.items = [undoItem, redoItem, spacer, dismissItem]
            self.undoButton = undoItem
            self.redoButton = redoItem
            self.accessoryToolbar = toolbar
            updateUndoRedoButtons(for: textView)
            return toolbar
        }

        func updateAccessoryTheme(isDarkTheme: Bool) {
            guard let toolbar = accessoryToolbar else { return }
            let targetStyle: UIBarStyle = isDarkTheme ? .black : .default
            if toolbar.barStyle != targetStyle {
                toolbar.barStyle = targetStyle
            }
        }

        func updateUndoRedoButtons(for textView: UITextView) {
            undoButton?.isEnabled = textView.undoManager?.canUndo ?? false
            redoButton?.isEnabled = textView.undoManager?.canRedo ?? false
        }

        @objc private func handleUndo() {
            guard let textView = trackedTextView, let manager = textView.undoManager, manager.canUndo else { return }
            manager.undo()
            textViewDidChange(textView)
        }

        @objc private func handleRedo() {
            guard let textView = trackedTextView, let manager = textView.undoManager, manager.canRedo else { return }
            manager.redo()
            textViewDidChange(textView)
        }

        @objc private func handleDismissKeyboard() {
            trackedTextView?.resignFirstResponder()
        }

        func observeKeyboard(for textView: ChapterEditorUITextView) {
            stopObservingKeyboard()
            trackedTextView = textView

            let nc = NotificationCenter.default
            let changeObs = nc.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.handleKeyboardNotification(notification)
            }
            let hideObs = nc.addObserver(
                forName: UIResponder.keyboardWillHideNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.handleKeyboardHide(notification)
            }
            keyboardObservers = [changeObs, hideObs]
        }

        func stopObservingKeyboard() {
            for observer in keyboardObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            keyboardObservers.removeAll()
        }

        private func handleKeyboardNotification(_ notification: Notification) {
            guard let textView = trackedTextView,
                  let window = textView.window,
                  let userInfo = notification.userInfo,
                  let endFrameValue = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else {
                return
            }

            let keyboardFrameInWindow = window.convert(endFrameValue.cgRectValue, from: nil)
            let textViewFrameInWindow = textView.convert(textView.bounds, to: window)
            let overlap = max(0, textViewFrameInWindow.maxY - keyboardFrameInWindow.minY)
            let targetBottom = overlap > 0 ? overlap + 12 : 0

            let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
            let curveRaw = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 7
            let options = UIView.AnimationOptions(rawValue: curveRaw << 16)

            UIView.animate(withDuration: duration, delay: 0, options: options) {
                var contentInset = textView.contentInset
                contentInset.bottom = targetBottom
                textView.contentInset = contentInset

                var indicatorInset = textView.verticalScrollIndicatorInsets
                indicatorInset.bottom = targetBottom
                textView.verticalScrollIndicatorInsets = indicatorInset
            }
        }

        private func handleKeyboardHide(_ notification: Notification) {
            guard let textView = trackedTextView else { return }
            let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
            UIView.animate(withDuration: duration) {
                var contentInset = textView.contentInset
                contentInset.bottom = 0
                textView.contentInset = contentInset

                var indicatorInset = textView.verticalScrollIndicatorInsets
                indicatorInset.bottom = 0
                textView.verticalScrollIndicatorInsets = indicatorInset
            }
        }
    }
}

private final class ChapterEditorUITextView: UITextView {
    var initialScrollFraction: Double = 0
    var initialAnchorText: String?
    var hasPerformedInitialScroll: Bool = false

    override func layoutSubviews() {
        super.layoutSubviews()
        performInitialScrollIfNeeded()
    }

    private func performInitialScrollIfNeeded() {
        guard !hasPerformedInitialScroll, bounds.width > 10, bounds.height > 10 else { return }
        hasPerformedInitialScroll = true

        let nsText = (text ?? "") as NSString
        let totalLen = nsText.length
        guard totalLen > 0 else { return }

        let targetOffset = resolveInitialOffset(in: nsText)
        let clampedOffset = max(0, min(targetOffset, max(0, totalLen - 1)))
        let targetRange = NSRange(location: clampedOffset, length: 0)
        selectedRange = targetRange

        guard clampedOffset > 0 else {
            setContentOffset(CGPoint(x: 0, y: -adjustedContentInset.top), animated: false)
            return
        }

        layoutManager.ensureLayout(for: textContainer)
        if let position = position(from: beginningOfDocument, offset: clampedOffset) {
            let caret = caretRect(for: position)
            if !caret.isNull && !caret.isInfinite {
                let desiredY = caret.origin.y - 24
                let minY = -adjustedContentInset.top
                let maxY = max(minY, contentSize.height - bounds.height + adjustedContentInset.bottom)
                let clampedY = max(minY, min(maxY, desiredY))
                setContentOffset(CGPoint(x: 0, y: clampedY), animated: false)
                return
            }
        }

        scrollRangeToVisible(targetRange)
    }

    private func resolveInitialOffset(in nsText: NSString) -> Int {
        let totalLen = nsText.length
        let clampedFrac = min(1.0, max(0.0, initialScrollFraction))
        let approxOffset = totalLen > 1 ? Int(round(clampedFrac * Double(totalLen - 1))) : 0

        if let rawAnchor = initialAnchorText?.trimmingCharacters(in: .whitespacesAndNewlines),
           (rawAnchor as NSString).length >= 4 {
            let radius = 1200
            let windowStart = max(0, approxOffset - radius)
            let windowEnd = min(totalLen, approxOffset + radius)
            let windowRange = NSRange(location: windowStart, length: max(0, windowEnd - windowStart))

            var candidates: [String] = [rawAnchor]
            let simplified = TxtTextProcessor.convertScript(rawAnchor, mode: .toSimplified)
            if simplified != rawAnchor {
                candidates.append(simplified)
            }
            let traditional = TxtTextProcessor.convertScript(rawAnchor, mode: .toTraditional)
            if traditional != rawAnchor && traditional != simplified {
                candidates.append(traditional)
            }

            for candidate in candidates {
                let match = nsText.range(of: candidate, options: [], range: windowRange)
                if match.location != NSNotFound {
                    return nsText.paragraphRange(for: NSRange(location: match.location, length: 0)).location
                }
            }

            for candidate in candidates {
                let match = nsText.range(of: candidate, options: [])
                if match.location != NSNotFound {
                    return nsText.paragraphRange(for: NSRange(location: match.location, length: 0)).location
                }
            }
        }

        guard approxOffset > 0 else { return 0 }
        return nsText.paragraphRange(for: NSRange(location: min(approxOffset, totalLen - 1), length: 0)).location
    }
}
