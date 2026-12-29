import SwiftUI

struct TxtChapterRulesSheet: View {
    private enum RuleTab: String, CaseIterable, Identifiable {
        case smart = "智能识别"
        case custom = "自定义正则"
        case wordCount = "按字数分段"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss

    let fullText: String
    let fileURL: URL?
    private let initialEncodingRaw: UInt
    @State private var activeText: String
    @State private var textVersion: Int = 0
    @State private var isDecodingEncoding: Bool = false
    @State private var decodeTask: Task<Void, Never>?
    @State private var isApplying: Bool = false
    @State private var applyTask: Task<Void, Never>?

    @State private var selectedEncodingRaw: UInt
    @State private var config: TxtChapterRuleConfig
    @State private var selectedTab: RuleTab

    // Tab 1: 智能识别
    @State private var smartPlans: [SmartChapterPlan] = []
    @State private var selectedSmartPlanID: String?
    @State private var isDetectingPlans: Bool = false
    @State private var smartLoadedVersion: Int?
    @State private var detectTask: Task<Void, Never>?

    // Tab 2: 自定义正则
    @State private var customPreviewChapters: [ChapterItem] = []
    @State private var customMatchCount: Int = 0
    @State private var customUsedFallback: Bool = false
    @State private var customLoadedVersion: Int?
    @State private var customLoadedPattern: String?
    @State private var customPreviewTask: Task<Void, Never>?

    // Tab 3: 按字数分段
    @State private var selectedWordCountTier: Int
    @State private var wordCountPreviewChapters: [ChapterItem] = []
    @State private var wordCountLoadedVersion: Int?
    @State private var wordCountLoadedTier: Int?
    @State private var wordCountPreviewTask: Task<Void, Never>?

    let onApply: (UInt, TxtChapterRuleConfig, [ChapterItem]) -> Void

    init(
        fullText: String,
        currentEncodingRaw: UInt,
        currentConfig: TxtChapterRuleConfig,
        fileURL: URL? = nil,
        onApply: @escaping (UInt, TxtChapterRuleConfig, [ChapterItem]) -> Void
    ) {
        self.fullText = fullText
        self.fileURL = fileURL
        self.initialEncodingRaw = currentEncodingRaw
        _activeText = State(initialValue: fullText)
        _selectedEncodingRaw = State(initialValue: currentEncodingRaw)
        _config = State(initialValue: currentConfig)
        _selectedSmartPlanID = State(initialValue: currentConfig.selectedSmartPlanID)

        let initialTab: RuleTab
        switch currentConfig.preset {
        case .fixedLength:
            initialTab = .wordCount
        case .custom:
            initialTab = .custom
        case .smartAuto, .chineseTraditional, .englishChapter, .numericHeading:
            initialTab = .smart
        }
        _selectedTab = State(initialValue: initialTab)

        let initialTier = TxtChapterRuleConfig.wordCountTiers.contains(currentConfig.chunkSize)
            ? currentConfig.chunkSize
            : 5000
        _selectedWordCountTier = State(initialValue: initialTier)

        self.onApply = onApply
    }

    private var customRegexValid: Bool {
        TxtParserService.shared.isValidRegex(config.customPattern)
    }

    private var activeSmartPlan: SmartChapterPlan? {
        if let id = selectedSmartPlanID,
           let matched = smartPlans.first(where: { $0.id == id }) {
            return matched
        }
        return smartPlans.first
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("文本编码", selection: $selectedEncodingRaw) {
                        ForEach(TxtEncodingOption.allOptions) { opt in
                            Text(opt.title).tag(opt.rawValue)
                        }
                    }
                } header: {
                    Text("文件编码（乱码时切换）")
                }

                Section {
                    Picker("分章方式", selection: $selectedTab) {
                        ForEach(RuleTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("分章模式")
                }

                switch selectedTab {
                case .smart:
                    smartRecognitionTabContent
                case .custom:
                    customRegexTabContent
                case .wordCount:
                    wordCountTabContent
                }
            }
            .navigationTitle("编码与分章规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    GlassSaveButton(accessibilityLabel: "应用", inToolbar: true) {
                        applyCurrentTab()
                    }
                    .disabled(isDecodingEncoding || isApplying || (selectedTab == .custom && !customRegexValid))
                }
            }
            .onAppear {
                loadActiveTabPreviewIfNeeded()
            }
            .onDisappear {
                decodeTask?.cancel()
                detectTask?.cancel()
                customPreviewTask?.cancel()
                wordCountPreviewTask?.cancel()
                applyTask?.cancel()
            }
            .onChange(of: selectedEncodingRaw) { _, newEncodingRaw in
                handleEncodingChanged(to: newEncodingRaw)
            }
            .onChange(of: selectedTab) { _, _ in
                loadActiveTabPreviewIfNeeded()
            }
            .onChange(of: config.customPattern) { _, _ in
                customLoadedVersion = nil
                customLoadedPattern = nil
                if selectedTab == .custom && !isDecodingEncoding {
                    refreshCustomPreview(debounced: true)
                }
            }
            .onChange(of: selectedWordCountTier) { _, _ in
                wordCountLoadedVersion = nil
                wordCountLoadedTier = nil
                if selectedTab == .wordCount && !isDecodingEncoding {
                    refreshWordCountPreview()
                }
            }
        }
    }

    // MARK: - Tab 1: 智能识别

    @ViewBuilder
    private var smartRecognitionTabContent: some View {
        Section {
            if (isDecodingEncoding || isDetectingPlans) && smartPlans.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(isDecodingEncoding ? "正在按新编码重新解码..." : "正在智能分析章节结构...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if smartPlans.isEmpty {
                Text("当前文本暂无可用分章方案")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                let firstNonFallbackID = smartPlans.first(where: { $0.id != "word_count" })?.id
                ForEach(smartPlans) { plan in
                    smartPlanCard(
                        plan: plan,
                        isRecommended: plan.id == firstNonFallbackID,
                        isSelected: activeSmartPlan?.id == plan.id
                    )
                }
            }
        } header: {
            Text("候选方案（Top \(max(1, smartPlans.count))）")
        } footer: {
            Text("点击方案右侧“切换”可立即应用该分章结果")
        }
    }

    @ViewBuilder
    private func smartPlanCard(
        plan: SmartChapterPlan,
        isRecommended: Bool,
        isSelected: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(plan.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)

                        if isRecommended {
                            badgePill("推荐", tint: .accentColor)
                        } else if plan.source == .wordCount || plan.id == "word_count" {
                            badgePill("兜底", tint: .orange)
                        }

                        if plan.source == .inferred {
                            badgePill("自动推演", tint: .purple)
                        }

                        if isSelected {
                            badgePill("当前", tint: .green)
                        }
                    }

                    HStack(spacing: 10) {
                        Label("\(plan.chapters.count) 章", systemImage: "list.bullet")
                        Label("中位 \(plan.medianWordCount) 字", systemImage: "textformat.size")
                        Text("评分 \(Int(plan.score.rounded()))")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }

                Spacer(minLength: 8)

                Button {
                    applySmartPlan(plan)
                } label: {
                    Text(isSelected ? "使用" : "切换")
                        .font(.caption.weight(.semibold))
                }
                .liquidGlassButton(prominent: isSelected)
                .controlSize(.small)
                .disabled(isDecodingEncoding || isApplying)
            }

            if !plan.previewTitles.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(plan.previewTitles.enumerated()), id: \.offset) { idx, title in
                        Text("\(idx + 1). \(title)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.top, 2)
            }

            if let pattern = plan.inferredPattern, !pattern.isEmpty {
                HStack(spacing: 8) {
                    Text(pattern)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    Button("微调正则") {
                        config.customPattern = pattern
                        selectedTab = .custom
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            selectedSmartPlanID = plan.id
        }
    }

    private func badgePill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }

    // MARK: - Tab 2: 自定义正则

    @ViewBuilder
    private var customRegexTabContent: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                TextField("输入正则表达式", text: $config.customPattern, axis: .vertical)
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .lineLimit(2...5)

                if !customRegexValid {
                    Text("正则表达式语法无效")
                        .font(.caption2)
                        .foregroundStyle(.red)
                } else if customUsedFallback {
                    Text("未匹配到章节，应用时将按每节 \(config.chunkSize) 字兜底分段")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("实时匹配 \(customMatchCount) 处标题（共生成 \(customPreviewChapters.count) 章）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                HStack {
                    Spacer()
                    Button {
                        applyCustomRegex()
                    } label: {
                        Label("应用自定义正则", systemImage: "checkmark.circle")
                            .font(.subheadline.weight(.medium))
                    }
                    .liquidGlassButton(prominent: true)
                    .disabled(!customRegexValid || isDecodingEncoding || isApplying)
                }
                .padding(.top, 4)
            }
            .padding(.vertical, 2)
        } header: {
            Text("正则表达式（按行匹配）")
        }

        chapterPreviewSection(
            chapters: customPreviewChapters,
            title: customUsedFallback
                ? "分段预览（未匹配，兜底 \(customPreviewChapters.count) 节）"
                : "匹配预览（共 \(customPreviewChapters.count) 章）"
        )
    }

    // MARK: - Tab 3: 按字数分段

    @ViewBuilder
    private var wordCountTabContent: some View {
        Section {
            ForEach(TxtChapterRuleConfig.wordCountTiers, id: \.self) { tier in
                let isSelected = selectedWordCountTier == tier
                Button {
                    selectedWordCountTier = tier
                } label: {
                    HStack {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 19))
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        Text("约 \(tier) 字 / 节")
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        Spacer()
                        if tier == 5000 {
                            badgePill("默认", tint: .secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("共 \(wordCountPreviewChapters.count) 节 · 每节约 \(selectedWordCountTier) 字（段落对齐）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                HStack {
                    Spacer()
                    Button {
                        applyWordCountSplit()
                    } label: {
                        Label("应用按字数分段", systemImage: "checkmark.circle")
                            .font(.subheadline.weight(.medium))
                    }
                    .liquidGlassButton(prominent: true)
                    .disabled(isDecodingEncoding || isApplying)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("分段字数档位")
        }

        chapterPreviewSection(
            chapters: wordCountPreviewChapters,
            title: "分段预览（共 \(wordCountPreviewChapters.count) 节）"
        )
    }

    @ViewBuilder
    private func chapterPreviewSection(chapters: [ChapterItem], title: String) -> some View {
        Section {
            if isDecodingEncoding {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在按新编码重新解码...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else if chapters.isEmpty {
                Text("暂无预览内容")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(chapters.prefix(10)) { chapter in
                    HStack {
                        Text(chapter.title)
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer()
                        Text("\(chapter.charLength) 字")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                if chapters.count > 10 {
                    Text("... 还有 \(chapters.count - 10) 章")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(title)
        }
    }

    // MARK: - Actions & Async Loading

    private func handleEncodingChanged(to newEncodingRaw: UInt) {
        decodeTask?.cancel()
        detectTask?.cancel()
        customPreviewTask?.cancel()
        wordCountPreviewTask?.cancel()

        isDetectingPlans = false
        smartPlans = []
        smartLoadedVersion = nil
        customPreviewChapters = []
        customMatchCount = 0
        customUsedFallback = false
        customLoadedVersion = nil
        customLoadedPattern = nil
        wordCountPreviewChapters = []
        wordCountLoadedVersion = nil
        wordCountLoadedTier = nil

        // 切换编码后清空旧的智能方案选择，避免沿用旧编码下的 "word_count" 兜底方案
        selectedSmartPlanID = nil
        config.selectedSmartPlanID = nil
        config.inferredPattern = nil

        if newEncodingRaw == initialEncodingRaw {
            activeText = fullText
            textVersion += 1
            isDecodingEncoding = false
            loadActiveTabPreviewIfNeeded()
            return
        }

        guard let fileURL else {
            textVersion += 1
            isDecodingEncoding = false
            loadActiveTabPreviewIfNeeded()
            return
        }

        isDecodingEncoding = true
        decodeTask = Task {
            let reloaded = try? await TxtParserService.shared.loadTextAsync(
                from: fileURL,
                preferredEncodingRaw: newEncodingRaw
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if let reloaded, !reloaded.text.isEmpty {
                    activeText = reloaded.text
                }
                textVersion += 1
                isDecodingEncoding = false
                loadActiveTabPreviewIfNeeded()
            }
        }
    }

    private func loadActiveTabPreviewIfNeeded() {
        guard !isDecodingEncoding else { return }
        switch selectedTab {
        case .smart:
            if smartLoadedVersion != textVersion {
                loadSmartPlans()
            }
        case .custom:
            if customLoadedVersion != textVersion || customLoadedPattern != config.customPattern {
                refreshCustomPreview()
            }
        case .wordCount:
            if wordCountLoadedVersion != textVersion || wordCountLoadedTier != selectedWordCountTier {
                refreshWordCountPreview()
            }
        }
    }

    private func loadSmartPlans() {
        detectTask?.cancel()
        isDetectingPlans = true
        let snapshotText = activeText
        let fallbackSize = config.chunkSize
        let version = textVersion

        detectTask = Task {
            let detected = await TxtParserService.shared.detectSmartPlansAsync(
                in: snapshotText,
                fallbackChunkSize: fallbackSize
            )
            guard !Task.isCancelled else { return }
            let topThree = Array(detected.prefix(3))
            await MainActor.run {
                guard textVersion == version else { return }
                smartPlans = topThree
                smartLoadedVersion = version
                isDetectingPlans = false
                if let savedID = config.selectedSmartPlanID,
                   topThree.contains(where: { $0.id == savedID }) {
                    selectedSmartPlanID = savedID
                } else {
                    selectedSmartPlanID = topThree.first?.id
                }
            }
        }
    }

    private func refreshCustomPreview(debounced: Bool = false) {
        customPreviewTask?.cancel()
        let snapshotText = activeText
        let pattern = config.customPattern
        let fallbackSize = config.chunkSize
        let version = textVersion

        customPreviewTask = Task {
            if debounced {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
            }
            let result = await TxtParserService.shared.segmentByCustomRegexAsync(
                in: snapshotText,
                pattern: pattern,
                fallbackChunkSize: fallbackSize
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard textVersion == version, config.customPattern == pattern else { return }
                customPreviewChapters = result.chapters
                customMatchCount = result.matchedCount
                customUsedFallback = result.usedFallback
                customLoadedVersion = version
                customLoadedPattern = pattern
            }
        }
    }

    private func refreshWordCountPreview() {
        wordCountPreviewTask?.cancel()
        let snapshotText = activeText
        let tier = selectedWordCountTier
        let version = textVersion

        wordCountPreviewTask = Task {
            let plan = await TxtParserService.shared.splitByWordCountAsync(
                in: snapshotText,
                targetSize: tier
            )
            let mapped = TxtParserService.shared.mapSmartItemsToChapters(plan.chapters)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard textVersion == version, selectedWordCountTier == tier else { return }
                wordCountPreviewChapters = mapped
                wordCountLoadedVersion = version
                wordCountLoadedTier = tier
            }
        }
    }

    private func applyCurrentTab() {
        guard !isDecodingEncoding, !isApplying else { return }
        switch selectedTab {
        case .smart:
            if smartLoadedVersion == textVersion, let plan = activeSmartPlan {
                applySmartPlan(plan)
            } else {
                isApplying = true
                var applied = config
                applied.preset = .smartAuto
                if selectedEncodingRaw != initialEncodingRaw {
                    applied.selectedSmartPlanID = nil
                    applied.inferredPattern = nil
                }
                let finalConfig = applied
                let snapshotText = activeText
                let encodingRaw = selectedEncodingRaw
                applyTask?.cancel()
                applyTask = Task {
                    let chapters = await TxtParserService.shared.segmentChaptersAsync(
                        in: snapshotText,
                        config: finalConfig
                    )
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        isApplying = false
                        onApply(encodingRaw, finalConfig, chapters)
                        dismiss()
                    }
                }
            }
        case .custom:
            applyCustomRegex()
        case .wordCount:
            applyWordCountSplit()
        }
    }

    private func applySmartPlan(_ plan: SmartChapterPlan) {
        guard !isDecodingEncoding, !isApplying else { return }
        var applied = config
        applied.preset = .smartAuto
        applied.selectedSmartPlanID = plan.id
        applied.inferredPattern = plan.inferredPattern
        let chapters = TxtParserService.shared.mapSmartItemsToChapters(plan.chapters)
        onApply(selectedEncodingRaw, applied, chapters)
        dismiss()
    }

    private func applyCustomRegex() {
        guard customRegexValid, !isDecodingEncoding, !isApplying else { return }
        var applied = config
        applied.preset = .custom
        let finalConfig = applied
        let encodingRaw = selectedEncodingRaw

        if customLoadedVersion == textVersion,
           customLoadedPattern == finalConfig.customPattern,
           !customPreviewChapters.isEmpty {
            onApply(encodingRaw, finalConfig, customPreviewChapters)
            dismiss()
            return
        }

        isApplying = true
        let snapshotText = activeText
        let pattern = finalConfig.customPattern
        let fallbackSize = finalConfig.chunkSize
        applyTask?.cancel()
        applyTask = Task {
            let result = await TxtParserService.shared.segmentByCustomRegexAsync(
                in: snapshotText,
                pattern: pattern,
                fallbackChunkSize: fallbackSize
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                isApplying = false
                onApply(encodingRaw, finalConfig, result.chapters)
                dismiss()
            }
        }
    }

    private func applyWordCountSplit() {
        guard !isDecodingEncoding, !isApplying else { return }
        var applied = config
        applied.preset = .fixedLength
        applied.chunkSize = selectedWordCountTier
        let finalConfig = applied
        let encodingRaw = selectedEncodingRaw

        if wordCountLoadedVersion == textVersion,
           wordCountLoadedTier == selectedWordCountTier,
           !wordCountPreviewChapters.isEmpty {
            onApply(encodingRaw, finalConfig, wordCountPreviewChapters)
            dismiss()
            return
        }

        isApplying = true
        let snapshotText = activeText
        let tier = selectedWordCountTier
        applyTask?.cancel()
        applyTask = Task {
            let plan = await TxtParserService.shared.splitByWordCountAsync(
                in: snapshotText,
                targetSize: tier
            )
            let chapters = TxtParserService.shared.mapSmartItemsToChapters(plan.chapters)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                isApplying = false
                onApply(encodingRaw, finalConfig, chapters)
                dismiss()
            }
        }
    }
}
