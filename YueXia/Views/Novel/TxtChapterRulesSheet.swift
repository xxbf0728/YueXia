import SwiftUI

struct TxtChapterRulesSheet: View {
    private enum RuleEditorMode: String, CaseIterable, Identifiable {
        case smart = "智能识别"
        case custom = "自定义正则"
        case fixedLength = "按字数分章"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss

    let fullText: String
    @State private var selectedEncodingRaw: UInt
    @State private var config: TxtChapterRuleConfig
    @State private var ruleMode: RuleEditorMode
    @State private var candidates: [TxtChapterCandidate] = []
    @State private var selectedCandidateIDs: Set<String> = []
    @State private var isDetectingCandidates: Bool = false
    @State private var detectionTask: Task<Void, Never>?
    @State private var previewChapters: [ChapterItem] = []
    @State private var usedFallback: Bool = false
    @State private var previewTask: Task<Void, Never>?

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

        if currentConfig.preset == .fixedLength {
            _ruleMode = State(initialValue: .fixedLength)
        } else if currentConfig.preset == .custom,
                  !TxtParserService.shared.isKnownAtomicPattern(currentConfig.customPattern) {
            _ruleMode = State(initialValue: .custom)
        } else {
            _ruleMode = State(initialValue: .smart)
        }

        self.onApply = onApply
    }

    private var customRegexValid: Bool {
        ruleMode != .custom || TxtParserService.shared.isValidRegex(config.customPattern)
    }

    private var recommendedCandidateIDs: Set<String> {
        let recommended = Set(candidates.filter(\.isRecommendedByAuto).map(\.id))
        if !recommended.isEmpty {
            return recommended
        }
        if let first = candidates.first {
            return [first.id]
        }
        return []
    }

    private var effectiveSelectedCandidates: [TxtChapterCandidate] {
        let activeIDs = selectedCandidateIDs.isEmpty ? recommendedCandidateIDs : selectedCandidateIDs
        return candidates.filter { activeIDs.contains($0.id) }
    }

    private var combinedSelectedPattern: String? {
        let patterns = effectiveSelectedCandidates
            .map(\.pattern)
            .filter { !$0.isEmpty }
        return patterns.isEmpty ? nil : patterns.joined(separator: "|")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("文件编码（乱码时切换）") {
                    Picker("文本编码", selection: $selectedEncodingRaw) {
                        ForEach(TxtEncodingOption.allOptions) { opt in
                            Text(opt.title).tag(opt.rawValue)
                        }
                    }
                }

                Section("TXT 分章规则") {
                    Picker("分章方式", selection: $ruleMode) {
                        ForEach(RuleEditorMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    switch ruleMode {
                    case .smart:
                        smartRecognitionSummary

                        if !candidates.isEmpty {
                            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                                candidateRow(candidate, isTopRecommended: index == 0)
                            }
                        }

                        Toggle("同时识别序章与番外", isOn: $config.includePrologueAndExtra)

                        VStack(alignment: .leading, spacing: 4) {
                            Stepper("兜底每节字数：\(config.chunkSize)", value: $config.chunkSize, in: 1500...30000, step: 1000)
                            Text("未匹配到章节标题时，自动按字数兜底分章")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                    case .custom:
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
                            }

                            HStack {
                                Button {
                                    if let pattern = combinedSelectedPattern, !pattern.isEmpty {
                                        config.customPattern = pattern
                                    }
                                } label: {
                                    Label("填入当前识别正则", systemImage: "wand.and.stars")
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(combinedSelectedPattern == nil)

                                Spacer()
                            }
                        }

                        Stepper("兜底每节字数：\(config.chunkSize)", value: $config.chunkSize, in: 1500...30000, step: 1000)

                    case .fixedLength:
                        Stepper("每节字数：\(config.chunkSize)", value: $config.chunkSize, in: 1500...30000, step: 1000)
                    }
                }

                Section(previewSectionTitle) {
                    ForEach(previewChapters.prefix(15)) { chapter in
                        HStack {
                            Text(chapter.title)
                                .font(.subheadline)
                                .lineLimit(1)
                            Spacer()
                            Text("\(chapter.charLength) 字")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if previewChapters.count > 15 {
                        Text("... 还有 \(previewChapters.count - 15) 章")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("编码与智能分章")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    GlassSaveButton(accessibilityLabel: "应用", inToolbar: true) {
                        onApply(selectedEncodingRaw, config, previewChapters)
                        dismiss()
                    }
                    .disabled(!customRegexValid)
                }
            }
            .onAppear {
                detectCandidates()
                recomputePreview()
            }
            .onDisappear {
                detectionTask?.cancel()
                previewTask?.cancel()
            }
            .onChange(of: ruleMode) { _, _ in
                syncConfigFromMode()
            }
            .onChange(of: config.includePrologueAndExtra) { _, _ in
                detectCandidates()
            }
            .onChange(of: config) { _, _ in
                recomputePreview()
            }
        }
    }

    @ViewBuilder
    private var smartRecognitionSummary: some View {
        let selected = effectiveSelectedCandidates
        if isDetectingCandidates && candidates.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在智能分析章节结构...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } else if !selected.isEmpty {
            let displayCount = previewChapters.isEmpty
                ? selected.reduce(0) { $0 + $1.matchCount }
                : previewChapters.count
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.accentColor)
                    if selected.count >= 2 {
                        Text("已组合 \(selected.count) 种格式")
                            .font(.subheadline.weight(.semibold))
                    } else {
                        let single = selected[0]
                        Text("自动识别：\(single.name)")
                            .font(.subheadline.weight(.semibold))
                        if single.isSkeletonFallback {
                            Text("结构聚类")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    Spacer()
                    Text("\(displayCount) 章")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                if selected.count >= 2 {
                    Text(selected.map(\.name).joined(separator: " + "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("首章示例：\(selected[0].sampleTitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "text.alignleft")
                        .foregroundStyle(.secondary)
                    Text("未检测到明显章节标题")
                        .font(.subheadline.weight(.medium))
                }
                Text("将按每节 \(config.chunkSize) 字自动兜底分章")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func candidateRow(_ candidate: TxtChapterCandidate, isTopRecommended: Bool) -> some View {
        let isSelected = selectedCandidateIDs.contains(candidate.id)
        Button {
            toggleCandidate(candidate)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(candidate.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if isTopRecommended {
                            Text("最佳")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        } else if candidate.isRecommendedByAuto {
                            Text("自动合并")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                    Text("示例：\(candidate.sampleTitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text("\(candidate.matchCount) 章")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var previewSectionTitle: String {
        if usedFallback {
            return "实时匹配预览（未匹配到标题，已按字数兜底分 \(previewChapters.count) 节）"
        }
        return "实时匹配预览（共 \(previewChapters.count) 章）"
    }

    private func toggleCandidate(_ candidate: TxtChapterCandidate) {
        if selectedCandidateIDs.contains(candidate.id) {
            if selectedCandidateIDs.count == 1 {
                return
            }
            selectedCandidateIDs.remove(candidate.id)
        } else {
            selectedCandidateIDs.insert(candidate.id)
        }
        applySmartSelectionToConfig()
    }

    private func applySmartSelectionToConfig() {
        config.preset = .smartAuto
        let recommended = recommendedCandidateIDs
        if !recommended.isEmpty && selectedCandidateIDs == recommended {
            config.selectedSmartPatterns = []
        } else {
            config.selectedSmartPatterns = candidates
                .filter { selectedCandidateIDs.contains($0.id) }
                .map(\.pattern)
        }
    }

    private func syncConfigFromMode() {
        switch ruleMode {
        case .smart:
            if !candidates.isEmpty {
                if selectedCandidateIDs.isEmpty {
                    selectedCandidateIDs = recommendedCandidateIDs
                }
                applySmartSelectionToConfig()
            } else {
                config.preset = .smartAuto
            }

        case .custom:
            if config.customPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let fallbackPattern = combinedSelectedPattern {
                config.customPattern = fallbackPattern
            }
            config.preset = .custom

        case .fixedLength:
            config.preset = .fixedLength
        }
    }

    private func detectCandidates() {
        detectionTask?.cancel()
        isDetectingCandidates = true
        let snapshotText = fullText
        let includePrologue = config.includePrologueAndExtra

        detectionTask = Task {
            let detected = await TxtParserService.shared.detectChapterCandidatesAsync(
                in: snapshotText,
                includePrologueAndExtra: includePrologue
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                candidates = detected
                isDetectingCandidates = false

                let recommended = Set(detected.filter(\.isRecommendedByAuto).map(\.id))
                let defaultSelection: Set<String>
                if !recommended.isEmpty {
                    defaultSelection = recommended
                } else if let first = detected.first {
                    defaultSelection = [first.id]
                } else {
                    defaultSelection = []
                }

                if config.preset == .smartAuto && !config.selectedSmartPatterns.isEmpty {
                    let savedNormalized = Set(
                        config.selectedSmartPatterns.map { TxtParserService.shared.normalizedPrimaryPattern(from: $0) }
                    )
                    let restored = Set(
                        detected
                            .filter { savedNormalized.contains(TxtParserService.shared.normalizedPrimaryPattern(from: $0.pattern)) }
                            .map(\.id)
                    )
                    selectedCandidateIDs = restored.isEmpty ? defaultSelection : restored
                    if ruleMode == .smart {
                        applySmartSelectionToConfig()
                    }
                } else if ruleMode == .smart && config.preset == .custom {
                    let savedNormalized = TxtParserService.shared.normalizedPrimaryPattern(from: config.customPattern)
                    if let matched = detected.first(where: {
                        TxtParserService.shared.normalizedPrimaryPattern(from: $0.pattern) == savedNormalized
                    }) {
                        selectedCandidateIDs = [matched.id]
                    } else {
                        selectedCandidateIDs = defaultSelection
                    }
                    applySmartSelectionToConfig()
                } else if config.preset == .smartAuto {
                    selectedCandidateIDs = defaultSelection
                } else {
                    let validIDs = Set(detected.map(\.id))
                    let kept = selectedCandidateIDs.intersection(validIDs)
                    selectedCandidateIDs = kept.isEmpty ? defaultSelection : kept
                }
            }
        }
    }

    private func recomputePreview() {
        previewTask?.cancel()
        let snapshotConfig = config
        let snapshotText = fullText
        previewTask = Task {
            let result = await TxtParserService.shared.segmentChaptersWithStatusAsync(in: snapshotText, config: snapshotConfig)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                previewChapters = result.chapters
                usedFallback = result.usedFallback
            }
        }
    }
}
