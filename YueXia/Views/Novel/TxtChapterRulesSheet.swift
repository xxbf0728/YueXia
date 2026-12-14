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
    @State private var selectedCandidateID: String?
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

    private var activeCandidate: TxtChapterCandidate? {
        if let selectedCandidateID,
           let matched = candidates.first(where: { $0.id == selectedCandidateID }) {
            return matched
        }
        return candidates.first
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
                                    if let pattern = activeCandidate?.pattern, !pattern.isEmpty {
                                        config.customPattern = pattern
                                    }
                                } label: {
                                    Label("填入当前识别正则", systemImage: "wand.and.stars")
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(activeCandidate == nil)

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
        if isDetectingCandidates && candidates.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在智能分析章节结构...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } else if let candidate = activeCandidate {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.accentColor)
                    Text("自动识别：\(candidate.name)")
                        .font(.subheadline.weight(.semibold))
                    if candidate.isSkeletonFallback {
                        Text("结构聚类")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer()
                    Text("\(candidate.matchCount) 章")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Text("首章示例：\(candidate.sampleTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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
        let isSelected = activeCandidate?.id == candidate.id
        Button {
            selectCandidate(candidate, isTopRecommended: isTopRecommended)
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

    private func selectCandidate(_ candidate: TxtChapterCandidate, isTopRecommended: Bool) {
        selectedCandidateID = candidate.id
        if isTopRecommended {
            config.preset = .smartAuto
        } else {
            config.preset = .custom
            config.customPattern = candidate.pattern
        }
    }

    private func syncConfigFromMode() {
        switch ruleMode {
        case .smart:
            if let top = candidates.first {
                if let selectedID = selectedCandidateID,
                   let chosen = candidates.first(where: { $0.id == selectedID }),
                   chosen.id != top.id {
                    config.preset = .custom
                    config.customPattern = chosen.pattern
                } else {
                    selectedCandidateID = top.id
                    config.preset = .smartAuto
                }
            } else {
                config.preset = .smartAuto
            }

        case .custom:
            if config.customPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let fallbackPattern = activeCandidate?.pattern {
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

                if ruleMode == .smart {
                    if config.preset == .custom,
                       let matched = detected.first(where: { $0.pattern == config.customPattern }) {
                        selectedCandidateID = matched.id
                    } else if let currentSelectedID = selectedCandidateID,
                              let updatedSelected = detected.first(where: { $0.id == currentSelectedID }) {
                        if updatedSelected.id == detected.first?.id {
                            config.preset = .smartAuto
                        } else {
                            config.preset = .custom
                            config.customPattern = updatedSelected.pattern
                        }
                    } else {
                        selectedCandidateID = detected.first?.id
                    }
                } else if selectedCandidateID == nil {
                    selectedCandidateID = detected.first?.id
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
