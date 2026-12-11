import SwiftUI

struct TxtChapterRulesSheet: View {
    @Environment(\.dismiss) private var dismiss

    let fullText: String
    @State private var selectedEncodingRaw: UInt
    @State private var config: TxtChapterRuleConfig
    @State private var previewChapters: [ChapterItem] = []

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
        self.onApply = onApply
    }

    private var customRegexValid: Bool {
        config.preset != .custom || TxtParserService.shared.isValidRegex(config.customPattern)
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
                    Picker("规则模板", selection: $config.preset) {
                        ForEach(TxtChapterRulePreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }

                    if config.preset == .fixedLength {
                        Stepper("每节字数：\(config.chunkSize)", value: $config.chunkSize, in: 1500...30000, step: 1000)
                    }

                    if config.preset == .custom {
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("输入正则表达式", text: $config.customPattern)
                                .font(.system(.footnote, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            if !customRegexValid {
                                Text("正则表达式语法无效")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }

                Section("实时匹配预览（共 \(previewChapters.count) 章）") {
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
                    GlassSaveButton(accessibilityLabel: "应用") {
                        onApply(selectedEncodingRaw, config, previewChapters)
                        dismiss()
                    }
                    .disabled(!customRegexValid)
                }
            }
            .onAppear { recomputePreview() }
            .onChange(of: config) { _, _ in recomputePreview() }
        }
    }

    private func recomputePreview() {
        previewChapters = TxtParserService.shared.segmentChapters(in: fullText, config: config)
    }
}
