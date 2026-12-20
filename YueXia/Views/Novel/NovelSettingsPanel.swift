import SwiftUI
import UIKit

enum NovelBottomPanelMode: Hashable {
    case none
    case typography
    case progress
}

struct NovelSettingsPanel: View {
    @Environment(LibraryStore.self) private var store

    @Binding var panelMode: NovelBottomPanelMode
    let currentChapterIndex: Int
    let totalChapters: Int
    let currentChapterTitle: String
    let overallProgress: Double
    let currentPageInChapter: Int
    let totalPagesInChapter: Int
    let chapterProgress: Double
    let isScrollMode: Bool
    var isRTLProgress: Bool = false
    let onOpenTOC: () -> Void
    let onJumpToChapter: (Int) -> Void
    let onJumpToPageInChapter: (Int) -> Void
    let onJumpToChapterProgress: (Double) -> Void

    @State private var showSpacingControls = false
    @State private var isDraggingSlider = false
    @State private var sliderValue: Double = 0
    @State private var settingsSheetDetent: PresentationDetent = .medium
    @Namespace private var glassNamespace

    private var prefs: ReaderPreferences { store.preferences }
    private var isDarkTheme: Bool { prefs.isActiveThemeDark }

    var body: some View {
        floatingContainer
            .padding(.horizontal, 21)
            .padding(.bottom, 21)
            .environment(\.colorScheme, isDarkTheme ? .dark : .light)
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: panelMode)
            .sheet(isPresented: Binding(
                get: { panelMode == .typography },
                set: { isPresented in
                    if !isPresented && panelMode == .typography {
                        panelMode = .none
                    }
                }
            ), onDismiss: {
                settingsSheetDetent = .medium
            }) {
                typographySettingsSheet
                    .presentationDetents([.medium, .large], selection: $settingsSheetDetent)
                    .presentationDragIndicator(.visible)
                    .presentationContentInteraction(.scrolls)
                    .preferredColorScheme(isDarkTheme ? .dark : .light)
            }
    }

    @ViewBuilder
    private var floatingContainer: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 12) {
                VStack(spacing: 10) {
                    if panelMode == .progress {
                        progressCard
                            .contentShape(Rectangle())
                            .onTapGesture {}
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                            .glassEffectID("novelExpandedCard", in: glassNamespace)
                            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                    }

                    bottomIconBar
                        .contentShape(Rectangle())
                        .onTapGesture {}
                        .glassEffect(.regular.interactive(), in: ConcentricRectangle(corners: .concentric(minimum: 31), isUniform: true))
                        .glassEffectID("novelBottomBar", in: glassNamespace)
                }
                .contentShape(Rectangle())
                .onTapGesture {}
            }
        } else {
            fallbackFloatingStack
        }
        #else
        fallbackFloatingStack
        #endif
    }

    private var fallbackFloatingStack: some View {
        VStack(spacing: 10) {
            if panelMode == .progress {
                progressCard
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .liquidGlassCard(cornerRadius: 28)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            bottomIconBar
                .contentShape(Rectangle())
                .onTapGesture {}
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
        }
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    // MARK: - Half-Screen Locked Typography & Settings Sheet

    private var typographySettingsSheet: some View {
        let availableFonts = NovelFontFamily.allCases.filter {
            $0 != .custom || !(prefs.customFontFileName ?? "").isEmpty
        }

        return NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    // 1. Brightness + Font Size & Family + Themes + Page Turn
                    VStack(spacing: 15) {
                        HStack(spacing: 12) {
                            Image(systemName: "sun.min")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            Slider(
                                value: Binding(
                                    get: { store.preferences.readerBrightness },
                                    set: { newValue in
                                        store.preferences.readerBrightness = newValue
                                        store.preferences.useSystemBrightness = false
                                        BrightnessHelper.apply(newValue)
                                        store.scheduleDebouncedSave()
                                    }
                                ),
                                in: 0.05...1.0
                            )

                            Image(systemName: "sun.max")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 10) {
                            HStack(spacing: 0) {
                                Button {
                                    store.preferences.novelFontSize = max(12.0, store.preferences.novelFontSize - 0.5)
                                    store.saveDatabase()
                                } label: {
                                    Text("A-")
                                        .font(.system(size: 14, weight: .semibold))
                                        .frame(maxWidth: .infinity, minHeight: 38)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().frame(height: 18)

                                Text(String(format: "%.1f", prefs.novelFontSize))
                                    .font(.system(size: 13.5, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .frame(minWidth: 46)

                                Divider().frame(height: 18)

                                Button {
                                    store.preferences.novelFontSize = min(32.0, store.preferences.novelFontSize + 0.5)
                                    store.saveDatabase()
                                } label: {
                                    Text("A+")
                                        .font(.system(size: 14, weight: .semibold))
                                        .frame(maxWidth: .infinity, minHeight: 38)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .background(Color.primary.opacity(0.07), in: Capsule())

                            Menu {
                                ForEach(availableFonts) { family in
                                    Button {
                                        store.preferences.novelFontFamily = family
                                        store.saveDatabase()
                                    } label: {
                                        if prefs.novelFontFamily == family {
                                            Label(family.title, systemImage: "checkmark")
                                        } else {
                                            Text(family.title)
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(prefs.novelFontFamily.title)
                                        .font(.system(size: 13, weight: .semibold))
                                        .lineLimit(1)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 38)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                                .foregroundStyle(.primary)
                            }
                        }

                        // Theme Swatches + Paper Texture Button
                        HStack(spacing: 6) {
                            ForEach(NovelThemePreset.presetSwatches) { preset in
                                let selected = prefs.novelThemePreset == preset
                                Button {
                                    store.preferences.novelThemePreset = preset
                                    store.saveDatabase()
                                } label: {
                                    VStack(spacing: 5) {
                                        Circle()
                                            .fill(ColorHexHelper.color(from: preset.backgroundHex))
                                            .frame(width: 32, height: 32)
                                            .overlay(
                                                Circle()
                                                    .stroke(selected ? Color.accentColor : Color.primary.opacity(0.22), lineWidth: selected ? 2.5 : 1)
                                            )
                                        Text(preset.title)
                                            .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                            }

                            let textureEnabled = prefs.enablePaperTexture
                            Button {
                                if store.preferences.enableHapticFeedback {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                }
                                store.preferences.enablePaperTexture.toggle()
                                store.saveDatabase()
                            } label: {
                                VStack(spacing: 5) {
                                    ZStack {
                                        if textureEnabled {
                                            Circle()
                                                .fill(prefs.activeBackgroundColor)
                                                .overlay {
                                                    PaperTextureSwatchPattern(isDark: isDarkTheme)
                                                        .clipShape(Circle())
                                                }
                                                .overlay(
                                                    Circle()
                                                        .stroke(Color.accentColor, lineWidth: 2.5)
                                                )
                                        } else {
                                            Circle()
                                                .fill(Color.primary.opacity(0.10))
                                                .overlay {
                                                    Image(systemName: "doc.plaintext")
                                                        .font(.system(size: 13))
                                                        .foregroundStyle(.secondary)
                                                }
                                        }
                                    }
                                    .frame(width: 32, height: 32)

                                    Text("纸纹")
                                        .font(.system(size: 10.5, weight: textureEnabled ? .semibold : .regular))
                                        .foregroundStyle(textureEnabled ? Color.accentColor : .secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }

                        // Page Turn Style Selector
                        HStack(spacing: 6) {
                            ForEach(PageTurnStyle.allCases) { style in
                                let isSelected = prefs.pageTurnStyle == style
                                Button {
                                    store.preferences.pageTurnStyle = style
                                    store.saveDatabase()
                                } label: {
                                    Text(style.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07),
                                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        )
                                        .foregroundStyle(isSelected ? Color.accentColor : .primary)
                                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                showSpacingControls.toggle()
                            }
                        } label: {
                            HStack {
                                Label("间距与边距精细调节", systemImage: "slider.horizontal.3")
                                    .font(.system(size: 13.5, weight: .medium))
                                Spacer()
                                Image(systemName: showSpacingControls ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)

                        if showSpacingControls {
                            spacingSubPanel
                        }
                    }
                    .padding(16)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                    // 2. Text Processing (Script Conversion, Smart Reflow, Cleanup Rules)
                    textProcessingCard

                    // 3. Integrated Reader Settings & Footer Progress Mode
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("显示页眉与页脚", isOn: Binding(
                            get: { store.preferences.showReaderStatusBarHeader },
                            set: {
                                store.preferences.showReaderStatusBarHeader = $0
                                store.saveDatabase()
                            }
                        ))
                        .font(.subheadline)

                        if store.preferences.showReaderStatusBarHeader {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("页脚进度显示")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                Picker("页脚进度显示", selection: Binding(
                                    get: { store.preferences.novelFooterProgressMode },
                                    set: {
                                        store.preferences.novelFooterProgressMode = $0
                                        store.saveDatabase()
                                    }
                                )) {
                                    ForEach(NovelFooterProgressMode.allCases) { mode in
                                        Text(mode.title).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                        }

                        Divider()

                        Toggle("阅读时保持屏幕常亮", isOn: Binding(
                            get: { store.preferences.keepScreenAwakeWhileReading },
                            set: {
                                store.preferences.keepScreenAwakeWhileReading = $0
                                store.saveDatabase()
                            }
                        ))
                        .font(.subheadline)

                        Toggle("跟随系统亮度", isOn: Binding(
                            get: { store.preferences.useSystemBrightness },
                            set: { useSystem in
                                store.preferences.useSystemBrightness = useSystem
                                if !useSystem {
                                    BrightnessHelper.apply(store.preferences.readerBrightness)
                                }
                                store.saveDatabase()
                            }
                        ))
                        .font(.subheadline)

                        Toggle("触感反馈", isOn: Binding(
                            get: { store.preferences.enableHapticFeedback },
                            set: {
                                store.preferences.enableHapticFeedback = $0
                                store.saveDatabase()
                            }
                        ))
                        .font(.subheadline)
                    }
                    .padding(16)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    GlassCloseButton(inToolbar: true) {
                        panelMode = .none
                    }
                }
            }
        }
    }

    private var textProcessingCard: some View {
        let enabledCount = store.preferences.novelCleanupRules.filter(\.isEnabled).count
        let totalCount = store.preferences.novelCleanupRules.count

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("简繁转换")
                        .font(.subheadline)
                    Spacer()
                    Text("仅影响显示")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("简繁转换", selection: Binding(
                    get: { store.preferences.novelScriptConversion },
                    set: {
                        store.preferences.novelScriptConversion = $0
                        store.saveDatabase()
                    }
                )) {
                    ForEach(NovelScriptConversion.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Divider()

            Toggle(isOn: Binding(
                get: { store.preferences.novelSmartReflow },
                set: {
                    store.preferences.novelSmartReflow = $0
                    store.saveDatabase()
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("智能重排")
                        .font(.subheadline)
                    Text("合并非句末断行、压缩多余空行、规范段首空白")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: Binding(
                get: { store.preferences.novelEnableTextCleanup },
                set: {
                    store.preferences.novelEnableTextCleanup = $0
                    store.saveDatabase()
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("正文净化")
                        .font(.subheadline)
                    Text("实时过滤广告与无效符号，不改动原文件")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                NovelCleanupRulesView()
                    .environment(store)
            } label: {
                HStack(spacing: 8) {
                    Label("管理净化规则", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 13.5, weight: .medium))
                    Spacer()
                    Text("\(enabledCount)/\(totalCount) 启用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var spacingSubPanel: some View {
        VStack(spacing: 10) {
            spacingSlider("行距", value: Binding(
                get: { store.preferences.novelLineSpacing },
                set: { store.preferences.novelLineSpacing = $0; store.scheduleDebouncedSave() }
            ), range: 2...24, step: 0.5, format: "%.1f")

            spacingSlider("段距", value: Binding(
                get: { store.preferences.novelParagraphSpacing },
                set: { store.preferences.novelParagraphSpacing = $0; store.scheduleDebouncedSave() }
            ), range: 0...32, step: 0.5, format: "%.1f")

            spacingSlider("字距", value: Binding(
                get: { store.preferences.novelLetterSpacing },
                set: { store.preferences.novelLetterSpacing = $0; store.scheduleDebouncedSave() }
            ), range: -0.5...3.0, step: 0.1, format: "%.1f")

            spacingSlider("左右边距", value: Binding(
                get: { store.preferences.novelHorizontalMargin },
                set: { store.preferences.novelHorizontalMargin = $0; store.scheduleDebouncedSave() }
            ), range: 10...48, step: 1, format: "%.0f")

            spacingSlider("上下边距", value: Binding(
                get: { store.preferences.novelVerticalMargin },
                set: { store.preferences.novelVerticalMargin = $0; store.scheduleDebouncedSave() }
            ), range: 8...60, step: 1, format: "%.0f")

            Toggle("段落首行缩进两字", isOn: Binding(
                get: { store.preferences.novelFirstLineIndent },
                set: { store.preferences.novelFirstLineIndent = $0; store.saveDatabase() }
            ))
            .font(.caption)
        }
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func spacingSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Slider(value: value, in: range, step: step)
            Text(String(format: format, value.wrappedValue))
                .font(.caption.monospacedDigit())
                .frame(width: 34, alignment: .trailing)
        }
    }

    // MARK: - Expandable Progress Section

    private func syncSliderValueFromProps() {
        guard !isDraggingSlider else { return }
        if isScrollMode {
            sliderValue = min(1.0, max(0.0, chapterProgress))
        } else {
            let safeTotalPages = max(1, totalPagesInChapter)
            let safeCurrentPage = max(0, min(safeTotalPages - 1, currentPageInChapter))
            sliderValue = Double(safeCurrentPage)
        }
    }

    private var progressCard: some View {
        let safeTotalChapters = max(1, totalChapters)
        let safeChapterIndex = max(0, min(safeTotalChapters - 1, currentChapterIndex))
        let safeTotalPages = max(1, totalPagesInChapter)
        let safeCurrentPage = max(0, min(safeTotalPages - 1, currentPageInChapter))
        let clampedChapterProgress = min(1.0, max(0.0, chapterProgress))

        let displayedPage = isDraggingSlider
            ? max(0, min(safeTotalPages - 1, Int(round(sliderValue))))
            : safeCurrentPage
        let displayedProgress = isDraggingSlider
            ? min(1.0, max(0.0, sliderValue))
            : clampedChapterProgress

        let isPrevDisabled = safeChapterIndex <= 0
        let isNextDisabled = safeChapterIndex >= safeTotalChapters - 1

        return VStack(spacing: 12) {
            Text(currentChapterTitle)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

            HStack(spacing: 10) {
                Button {
                    isDraggingSlider = false
                    onJumpToChapter(max(0, safeChapterIndex - 1))
                } label: {
                    Circle()
                        .fill(Color.primary.opacity(isPrevDisabled ? 0.04 : 0.08))
                        .frame(width: 34, height: 34)
                        .overlay {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(isPrevDisabled ? Color.secondary.opacity(0.4) : Color.primary)
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isPrevDisabled)
                .accessibilityLabel("上一章")

                if isScrollMode {
                    Slider(
                        value: $sliderValue,
                        in: 0.0...1.0,
                        onEditingChanged: { editing in
                            if editing {
                                isDraggingSlider = true
                            } else {
                                let target = min(1.0, max(0.0, sliderValue))
                                sliderValue = target
                                isDraggingSlider = false
                                onJumpToChapterProgress(target)
                            }
                        }
                    )
                    .environment(\.layoutDirection, isRTLProgress ? .rightToLeft : .leftToRight)
                } else {
                    Slider(
                        value: $sliderValue,
                        in: 0...Double(max(1, safeTotalPages - 1)),
                        step: 1,
                        onEditingChanged: { editing in
                            if editing {
                                isDraggingSlider = true
                            } else {
                                let target = max(0, min(safeTotalPages - 1, Int(round(sliderValue))))
                                sliderValue = Double(target)
                                isDraggingSlider = false
                                if target != safeCurrentPage {
                                    onJumpToPageInChapter(target)
                                }
                            }
                        }
                    )
                    .environment(\.layoutDirection, isRTLProgress ? .rightToLeft : .leftToRight)
                    .disabled(safeTotalPages <= 1)
                }

                Button {
                    isDraggingSlider = false
                    onJumpToChapter(min(safeTotalChapters - 1, safeChapterIndex + 1))
                } label: {
                    Circle()
                        .fill(Color.primary.opacity(isNextDisabled ? 0.04 : 0.08))
                        .frame(width: 34, height: 34)
                        .overlay {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(isNextDisabled ? Color.secondary.opacity(0.4) : Color.primary)
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isNextDisabled)
                .accessibilityLabel("下一章")
            }

            Group {
                if isScrollMode {
                    Text("本章 \(Int(round(displayedProgress * 100.0)))% · 第 \(safeChapterIndex + 1) / \(safeTotalChapters) 章")
                } else {
                    Text("第 \(displayedPage + 1) / \(safeTotalPages) 页 · 第 \(safeChapterIndex + 1) / \(safeTotalChapters) 章")
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .onTapGesture {}
        .onAppear {
            syncSliderValueFromProps()
        }
        .onChange(of: currentPageInChapter) { _, _ in
            syncSliderValueFromProps()
        }
        .onChange(of: totalPagesInChapter) { _, _ in
            syncSliderValueFromProps()
        }
        .onChange(of: chapterProgress) { _, _ in
            syncSliderValueFromProps()
        }
        .onChange(of: currentChapterIndex) { _, _ in
            isDraggingSlider = false
            syncSliderValueFromProps()
        }
        .onChange(of: isScrollMode) { _, _ in
            isDraggingSlider = false
            syncSliderValueFromProps()
        }
    }

    // MARK: - Floating Capsule 4-Button Bottom Bar

    private var bottomIconBar: some View {
        HStack(spacing: 0) {
            bottomBarButton(title: "目录", systemImage: "list.bullet", isActive: false) {
                onOpenTOC()
            }

            Button {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    panelMode = (panelMode == .progress) ? .none : .progress
                }
            } label: {
                VStack(spacing: 3) {
                    ProgressTrackSliderIcon(isActive: panelMode == .progress)
                        .frame(height: 22)
                    Text("进度")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(panelMode == .progress ? Color.accentColor : .primary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            bottomBarButton(
                title: isDarkTheme ? "日间" : "夜间",
                systemImage: isDarkTheme ? "sun.max" : "moon",
                isActive: false
            ) {
                if store.preferences.enableHapticFeedback {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                store.preferences.novelThemePreset = isDarkTheme ? .warmSepia : .warmCharcoal
                store.saveDatabase()
            }

            bottomBarButton(title: "设置", systemImage: "gearshape", isActive: panelMode == .typography) {
                if panelMode != .typography {
                    settingsSheetDetent = .medium
                }
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    panelMode = (panelMode == .typography) ? .none : .typography
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 62)
    }

    private func bottomBarButton(title: String, systemImage: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(isActive ? Color.accentColor : .primary)
                    .frame(height: 22)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isActive ? Color.accentColor : .primary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct NovelCleanupRulesView: View {
    @Environment(LibraryStore.self) private var store
    @State private var editingRule: NovelCleanupRule?
    @State private var showingAddRule = false
    @State private var showingResetConfirm = false

    var body: some View {
        Form {
            Section {
                Toggle("启用正文净化", isOn: Binding(
                    get: { store.preferences.novelEnableTextCleanup },
                    set: {
                        store.preferences.novelEnableTextCleanup = $0
                        store.saveDatabase()
                    }
                ))
            } footer: {
                Text("所有替换与过滤均在渲染层实时执行，绝不会修改磁盘上的原始 TXT 文件。")
            }

            Section("规则列表") {
                if store.preferences.novelCleanupRules.isEmpty {
                    Text("暂无净化规则，点击右上角“+”添加。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.preferences.novelCleanupRules) { rule in
                        let regexError = rule.isRegex ? TxtTextProcessor.validateRegex(rule.pattern) : nil
                        HStack(spacing: 12) {
                            Button {
                                editingRule = rule
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(rule.pattern)
                                        .font(.system(.subheadline, design: rule.isRegex ? .monospaced : .default))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)

                                    HStack(spacing: 6) {
                                        Text(rule.isRegex ? "正则" : "文本")
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                            .foregroundStyle(.secondary)

                                        Text(rule.replacement.isEmpty ? "删除匹配" : "替换为：\(rule.replacement)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)

                                        if regexError != nil {
                                            Text("正则无效")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.red.opacity(0.14), in: Capsule())
                                                .foregroundStyle(.red)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { newValue in
                                        if let idx = store.preferences.novelCleanupRules.firstIndex(where: { $0.id == rule.id }) {
                                            store.preferences.novelCleanupRules[idx].isEnabled = newValue
                                            store.saveDatabase()
                                        }
                                    }
                                )
                            )
                            .labelsHidden()
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { offsets in
                        store.preferences.novelCleanupRules.remove(atOffsets: offsets)
                        store.saveDatabase()
                    }
                }
            }

            Section {
                Button("恢复默认预设") {
                    showingResetConfirm = true
                }
            }
        }
        .navigationTitle("净化规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAddRule = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加规则")
            }
        }
        .sheet(isPresented: $showingAddRule) {
            NovelCleanupRuleEditorSheet(rule: nil) { newRule in
                store.preferences.novelCleanupRules.append(newRule)
                store.saveDatabase()
            }
        }
        .sheet(item: $editingRule) { rule in
            NovelCleanupRuleEditorSheet(
                rule: rule,
                onSave: { updated in
                    if let idx = store.preferences.novelCleanupRules.firstIndex(where: { $0.id == updated.id }) {
                        store.preferences.novelCleanupRules[idx] = updated
                        store.saveDatabase()
                    }
                },
                onDelete: {
                    store.preferences.novelCleanupRules.removeAll(where: { $0.id == rule.id })
                    store.saveDatabase()
                }
            )
        }
        .confirmationDialog("恢复默认净化预设？", isPresented: $showingResetConfirm, titleVisibility: .visible) {
            Button("重置为默认预设", role: .destructive) {
                store.preferences.novelCleanupRules = NovelCleanupRule.defaultPresets
                store.saveDatabase()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前自定义规则将被替换为内置默认预设。")
        }
    }
}

private struct NovelCleanupRuleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existingRule: NovelCleanupRule?
    let onSave: (NovelCleanupRule) -> Void
    var onDelete: (() -> Void)? = nil

    @State private var pattern: String
    @State private var replacement: String
    @State private var isRegex: Bool
    @State private var isEnabled: Bool

    init(
        rule: NovelCleanupRule?,
        onSave: @escaping (NovelCleanupRule) -> Void,
        onDelete: (() -> Void)? = nil
    ) {
        self.existingRule = rule
        self.onSave = onSave
        self.onDelete = onDelete
        _pattern = State(initialValue: rule?.pattern ?? "")
        _replacement = State(initialValue: rule?.replacement ?? "")
        _isRegex = State(initialValue: rule?.isRegex ?? false)
        _isEnabled = State(initialValue: rule?.isEnabled ?? true)
    }

    private var regexError: String? {
        guard isRegex else { return nil }
        return TxtTextProcessor.validateRegex(pattern)
    }

    private var canSave: Bool {
        !pattern.isEmpty && regexError == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("匹配规则") {
                    TextField("输入要匹配的文本或正则表达式", text: $pattern, axis: .vertical)
                        .font(.system(.subheadline, design: isRegex ? .monospaced : .default))
                        .lineLimit(2...6)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Toggle("使用正则表达式", isOn: $isRegex)

                    if let regexError {
                        Label(regexError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("替换为") {
                    TextField("留空表示直接删除", text: $replacement, axis: .vertical)
                        .lineLimit(1...4)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Toggle("启用此规则", isOn: $isEnabled)
                }

                if existingRule != nil, let onDelete {
                    Section {
                        Button("删除规则", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(existingRule == nil ? "新增规则" : "编辑规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let rule = NovelCleanupRule(
                            id: existingRule?.id ?? UUID(),
                            pattern: pattern,
                            replacement: replacement,
                            isRegex: isRegex,
                            isEnabled: isEnabled
                        )
                        onSave(rule)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }
}

private struct ProgressTrackSliderIcon: View {
    let isActive: Bool

    var body: some View {
        let strokeColor: Color = isActive ? Color.accentColor : .primary
        ZStack {
            HStack(spacing: 0) {
                Capsule()
                    .fill(strokeColor)
                    .frame(width: 7.5, height: 1.9)
                Spacer(minLength: 7.5)
                Capsule()
                    .fill(strokeColor)
                    .frame(width: 7.5, height: 1.9)
            }
            .frame(width: 24)

            Circle()
                .stroke(strokeColor, lineWidth: 1.9)
                .frame(width: 8.5, height: 8.5)
        }
    }
}

private struct PaperTextureSwatchPattern: View {
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            let lineColor = (isDark ? Color.white : Color.black).opacity(0.22)
            let dotColor = (isDark ? Color.white : Color.black).opacity(0.26)

            for offset in stride(from: -size.height, through: size.width + size.height, by: 5) {
                var path = Path()
                path.move(to: CGPoint(x: offset, y: 0))
                path.addLine(to: CGPoint(x: offset - size.height * 0.65, y: size.height))
                context.stroke(path, with: .color(lineColor), lineWidth: 0.65)
            }

            let dots: [(CGFloat, CGFloat)] = [
                (0.25, 0.30), (0.58, 0.24), (0.76, 0.48),
                (0.36, 0.68), (0.64, 0.74), (0.20, 0.55)
            ]
            for (rx, ry) in dots {
                let rect = CGRect(x: size.width * rx, y: size.height * ry, width: 1.4, height: 1.4)
                context.fill(Path(ellipseIn: rect), with: .color(dotColor))
            }
        }
    }
}
