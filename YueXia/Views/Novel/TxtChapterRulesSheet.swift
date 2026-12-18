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
    @State private var selectedEncodingRaw: UInt
    @State private var config: TxtChapterRuleConfig
    @State private var selectedTab: RuleTab

    // Tab 1: 智能识别
    @State private var smartPlans: [SmartChapterPlan] = []
    @State private var selectedSmartPlanID: String?
    @State private var isDetectingPlans: Bool = false
    @State private var detectTask: Task<Void, Never>?

    // Tab 2: 自定义正则
    @State private var customPreviewChapters: [ChapterItem] = []
    @State private var customMatchCount: Int = 0
    @State private var customUsedFallback: Bool = false
    @State private var customPreviewTask: Task<Void, Never>?

    // Tab 3: 按字数分段
    @State private var selectedWordCountTier: Int
    @State private var wordCountPreviewChapters: [ChapterItem] = []
    @State private var wordCountPreviewTask: Task<Void, Never>?

    let onApply: (UInt, TxtChapterRuleConfig, [ChapterItem]) -> Void

    init(
        fullText: String,
        currentEncodingRaw: UInt,
        currentConfig: TxtChapterRuleConfig,
        onApply: @escaping (UInt, TxtChapterRuleConfig, [ChapterItem]) -> Void
    ) {
        self.fullText = fullText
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
                    .disabled(selectedTab == .custom && !customRegexValid)
                }
            }
            .onAppear {
                loadSmartPlans()
                refreshCustomPreview()
                refreshWordCountPreview()
            }
            .onDisappear {
                detectTask?.cancel()
                customPreviewTask?.cancel()
                wordCountPreviewTask?.cancel()
            }
            .onChange(of: config.customPattern) { _, _ in
                refreshCustomPreview(debounced: true)
            }
            .onChange(of: selectedWordCountTier) { _, _ in
                refreshWordCountPreview()
            }
        }
    }

    // MARK: - Tab 1: 智能识别

    @ViewBuilder
    private var smartRecognitionTabContent: some View {
        Section {
            if isDetectingPlans && smartPlans.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在智能分析章节结构...")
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
                        refreshCustomPreview()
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
                    .disabled(!customRegexValid)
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
            if chapters.isEmpty {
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

    private func loadSmartPlans() {
        detectTask?.cancel()
        isDetectingPlans = true
        let snapshotText = fullText
        let fallbackSize = config.chunkSize

        detectTask = Task {
            let detected = await TxtParserService.shared.detectSmartPlansAsync(
                in: snapshotText,
                fallbackChunkSize: fallbackSize
            )
            guard !Task.isCancelled else { return }
            let topThree = Array(detected.prefix(3))
            await MainActor.run {
                smartPlans = topThree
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
        let snapshotText = fullText
        let pattern = config.customPattern
        let fallbackSize = config.chunkSize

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
                customPreviewChapters = result.chapters
                customMatchCount = result.matchedCount
                customUsedFallback = result.usedFallback
            }
        }
    }

    private func refreshWordCountPreview() {
        wordCountPreviewTask?.cancel()
        let snapshotText = fullText
        let tier = selectedWordCountTier

        wordCountPreviewTask = Task {
            let plan = await TxtParserService.shared.splitByWordCountAsync(
                in: snapshotText,
                targetSize: tier
            )
            let mapped = TxtParserService.shared.mapSmartItemsToChapters(plan.chapters)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                wordCountPreviewChapters = mapped
            }
        }
    }

    private func applyCurrentTab() {
        switch selectedTab {
        case .smart:
            if let plan = activeSmartPlan {
                applySmartPlan(plan)
            } else {
                var applied = config
                applied.preset = .smartAuto
                let chapters = TxtParserService.shared.segmentChapters(in: fullText, config: applied)
                onApply(selectedEncodingRaw, applied, chapters)
                dismiss()
            }
        case .custom:
            applyCustomRegex()
        case .wordCount:
            applyWordCountSplit()
        }
    }

    private func applySmartPlan(_ plan: SmartChapterPlan) {
        var applied = config
        applied.preset = .smartAuto
        applied.selectedSmartPlanID = plan.id
        applied.inferredPattern = plan.inferredPattern
        let chapters = TxtParserService.shared.mapSmartItemsToChapters(plan.chapters)
        onApply(selectedEncodingRaw, applied, chapters)
        dismiss()
    }

    private func applyCustomRegex() {
        guard customRegexValid else { return }
        var applied = config
        applied.preset = .custom
        let result = TxtParserService.shared.segmentByCustomRegex(
            in: fullText,
            pattern: applied.customPattern,
            fallbackChunkSize: applied.chunkSize
        )
        onApply(selectedEncodingRaw, applied, result.chapters)
        dismiss()
    }

    private func applyWordCountSplit() {
        var applied = config
        applied.preset = .fixedLength
        applied.chunkSize = selectedWordCountTier
        let plan = TxtParserService.shared.splitByWordCount(
            in: fullText,
            targetSize: selectedWordCountTier
        )
        let chapters = TxtParserService.shared.mapSmartItemsToChapters(plan.chapters)
        onApply(selectedEncodingRaw, applied, chapters)
        dismiss()
    }
}
