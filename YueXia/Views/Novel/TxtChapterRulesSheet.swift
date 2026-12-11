import SwiftUI

struct TxtChapterRulesSheet: View {
    private enum RuleEditorMode: String, CaseIterable, Identifiable {
        case builtIn = "内置规则"
        case custom = "自定义正则"
        case fixedLength = "按字数分章"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss

    let fullText: String
    @State private var selectedEncodingRaw: UInt
    @State private var config: TxtChapterRuleConfig
    @State private var ruleMode: RuleEditorMode
    @State private var enabledRuleIDs: Set<TxtBuiltInChapterRule.RuleID>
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
            _enabledRuleIDs = State(initialValue: TxtBuiltInChapterRule.defaultEnabledIDs)
        } else if let matched = TxtParserService.shared.matchedBuiltInRuleIDs(for: currentConfig) {
            _ruleMode = State(initialValue: .builtIn)
            _enabledRuleIDs = State(initialValue: matched)
        } else {
            _ruleMode = State(initialValue: .custom)
            _enabledRuleIDs = State(initialValue: TxtBuiltInChapterRule.defaultEnabledIDs)
        }

        self.onApply = onApply
    }

    private var customRegexValid: Bool {
        ruleMode != .custom || TxtParserService.shared.isValidRegex(config.customPattern)
    }

    private var allBuiltInSelected: Bool {
        enabledRuleIDs.count == TxtBuiltInChapterRule.allRules.count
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
                    case .builtIn:
                        HStack {
                            Button("推荐默认") {
                                enabledRuleIDs = TxtBuiltInChapterRule.defaultEnabledIDs
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderless)

                            Spacer()

                            Button(allBuiltInSelected ? "全不选" : "全选") {
                                if allBuiltInSelected {
                                    enabledRuleIDs = []
                                } else {
                                    enabledRuleIDs = Set(TxtBuiltInChapterRule.RuleID.allCases)
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderless)
                        }

                        ForEach(TxtBuiltInChapterRule.allRules) { rule in
                            let isEnabled = enabledRuleIDs.contains(rule.id)
                            Button {
                                if isEnabled {
                                    enabledRuleIDs.remove(rule.id)
                                } else {
                                    enabledRuleIDs.insert(rule.id)
                                }
                            } label: {
                                HStack(alignment: .center, spacing: 10) {
                                    Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 20))
                                        .foregroundStyle(isEnabled ? Color.accentColor : .secondary)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(rule.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(rule.example)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }

                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Stepper("兜底每节字数：\(config.chunkSize)", value: $config.chunkSize, in: 1500...30000, step: 1000)
                            Text("未匹配到章节标题时，自动按字数兜底分章")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                    case .fixedLength:
                        Stepper("每节字数：\(config.chunkSize)", value: $config.chunkSize, in: 1500...30000, step: 1000)

                    case .custom:
                        VStack(alignment: .leading, spacing: 6) {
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
                        }

                        Stepper("兜底每节字数：\(config.chunkSize)", value: $config.chunkSize, in: 1500...30000, step: 1000)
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
                syncConfigFromMode()
                recomputePreview()
            }
            .onDisappear {
                previewTask?.cancel()
            }
            .onChange(of: ruleMode) { _, newMode in
                if newMode == .custom && config.customPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let seed = enabledRuleIDs.isEmpty ? TxtBuiltInChapterRule.defaultEnabledIDs : enabledRuleIDs
                    config.customPattern = TxtParserService.shared.combinedPattern(for: seed)
                }
                syncConfigFromMode()
            }
            .onChange(of: enabledRuleIDs) { _, _ in
                if ruleMode == .builtIn {
                    syncConfigFromMode()
                }
            }
            .onChange(of: config) { _, _ in recomputePreview() }
        }
    }

    private var previewSectionTitle: String {
        if usedFallback {
            return "实时匹配预览（未匹配到标题，已按字数兜底分 \(previewChapters.count) 节）"
        }
        return "实时匹配预览（共 \(previewChapters.count) 章）"
    }

    private func syncConfigFromMode() {
        switch ruleMode {
        case .builtIn:
            if enabledRuleIDs == TxtBuiltInChapterRule.defaultEnabledIDs {
                config.preset = .smartAuto
            } else {
                config.preset = .custom
                config.customPattern = TxtParserService.shared.combinedPattern(for: enabledRuleIDs)
            }
        case .fixedLength:
            config.preset = .fixedLength
        case .custom:
            config.preset = .custom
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
