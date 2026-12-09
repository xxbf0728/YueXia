import SwiftUI
import UIKit

enum NovelBottomPanelMode: Hashable {
    case none
    case typography
    case progress
}

private enum NovelPageTurnOption: String, CaseIterable, Identifiable {
    case slide
    case curl
    case cover
    case scroll
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slide: return "左右"
        case .curl: return "仿真"
        case .cover: return "覆盖"
        case .scroll: return "上下"
        case .none: return "无效果"
        }
    }

    static func current(from prefs: ReaderPreferences) -> NovelPageTurnOption {
        if prefs.novelUsePageCurl { return .curl }
        switch prefs.pageTurnStyle {
        case .slide: return .slide
        case .cover: return .cover
        case .scroll: return .scroll
        case .none: return .none
        }
    }
}

struct NovelSettingsPanel: View {
    @Environment(LibraryStore.self) private var store

    @Binding var panelMode: NovelBottomPanelMode
    let currentChapterIndex: Int
    let totalChapters: Int
    let currentChapterTitle: String
    let overallProgress: Double
    let chapterTitleAt: (Int) -> String
    let onOpenTOC: () -> Void
    let onJumpToChapter: (Int) -> Void

    @State private var showSpacingControls = false
    @State private var isDraggingSlider = false
    @State private var sliderDraftIndex: Double = 0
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
            )) {
                typographySettingsSheet
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
                    .environment(\.colorScheme, isDarkTheme ? .dark : .light)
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
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                            .glassEffectID("novelExpandedCard", in: glassNamespace)
                            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                    }

                    bottomIconBar
                        .glassEffect(.regular.interactive(), in: ConcentricRectangle(corners: .concentric(minimum: 31), isUniform: true))
                        .glassEffectID("novelBottomBar", in: glassNamespace)
                }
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
                    .liquidGlassCard(cornerRadius: 28)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            bottomIconBar
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
        }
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
                                        store.saveDatabase()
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

                        // Theme Swatches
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
                        }

                        // Page Turn Style Selector
                        HStack(spacing: 6) {
                            let currentOption = NovelPageTurnOption.current(from: prefs)
                            ForEach(NovelPageTurnOption.allCases) { option in
                                let isSelected = currentOption == option
                                Button {
                                    switch option {
                                    case .slide:
                                        store.preferences.novelUsePageCurl = false
                                        store.preferences.pageTurnStyle = .slide
                                    case .curl:
                                        store.preferences.novelUsePageCurl = true
                                        store.preferences.pageTurnStyle = .slide
                                    case .cover:
                                        store.preferences.novelUsePageCurl = false
                                        store.preferences.pageTurnStyle = .cover
                                    case .scroll:
                                        store.preferences.novelUsePageCurl = false
                                        store.preferences.pageTurnStyle = .scroll
                                    case .none:
                                        store.preferences.novelUsePageCurl = false
                                        store.preferences.pageTurnStyle = .none
                                    }
                                    store.saveDatabase()
                                } label: {
                                    Text(option.title)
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

                    // 2. Integrated Reader Settings & Footer Progress Mode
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
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("排版与阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        panelMode = .none
                    }
                }
            }
        }
    }

    private var spacingSubPanel: some View {
        VStack(spacing: 10) {
            spacingSlider("行距", value: Binding(
                get: { store.preferences.novelLineSpacing },
                set: { store.preferences.novelLineSpacing = $0; store.saveDatabase() }
            ), range: 2...24, step: 0.5, format: "%.1f")

            spacingSlider("段距", value: Binding(
                get: { store.preferences.novelParagraphSpacing },
                set: { store.preferences.novelParagraphSpacing = $0; store.saveDatabase() }
            ), range: 0...32, step: 0.5, format: "%.1f")

            spacingSlider("字距", value: Binding(
                get: { store.preferences.novelLetterSpacing },
                set: { store.preferences.novelLetterSpacing = $0; store.saveDatabase() }
            ), range: -0.5...3.0, step: 0.1, format: "%.1f")

            spacingSlider("左右边距", value: Binding(
                get: { store.preferences.novelHorizontalMargin },
                set: { store.preferences.novelHorizontalMargin = $0; store.saveDatabase() }
            ), range: 10...48, step: 1, format: "%.0f")

            spacingSlider("上下边距", value: Binding(
                get: { store.preferences.novelVerticalMargin },
                set: { store.preferences.novelVerticalMargin = $0; store.saveDatabase() }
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

    private var progressCard: some View {
        let safeTotal = max(1, totalChapters)
        let displayedIndex = isDraggingSlider
            ? max(0, min(safeTotal - 1, Int(round(sliderDraftIndex))))
            : max(0, min(safeTotal - 1, currentChapterIndex))
        let previewTitle = isDraggingSlider ? chapterTitleAt(displayedIndex) : currentChapterTitle
        let previewPercent: Double = {
            if isDraggingSlider {
                return min(100.0, max(0.0, (Double(displayedIndex) / Double(safeTotal)) * 100.0))
            }
            return min(100.0, max(0.0, overallProgress * 100.0))
        }()

        return VStack(spacing: 12) {
            Text(previewTitle)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)

            HStack(spacing: 14) {
                Button("上一章") {
                    onJumpToChapter(max(0, currentChapterIndex - 1))
                }
                .font(.caption.weight(.semibold))
                .disabled(currentChapterIndex <= 0)

                Slider(
                    value: Binding(
                        get: { isDraggingSlider ? sliderDraftIndex : Double(currentChapterIndex) },
                        set: { newValue in
                            sliderDraftIndex = newValue
                        }
                    ),
                    in: 0...Double(max(1, totalChapters - 1)),
                    step: 1,
                    onEditingChanged: { editing in
                        if editing {
                            sliderDraftIndex = Double(currentChapterIndex)
                            isDraggingSlider = true
                        } else {
                            let target = max(0, min(safeTotal - 1, Int(round(sliderDraftIndex))))
                            isDraggingSlider = false
                            if target != currentChapterIndex {
                                onJumpToChapter(target)
                            }
                        }
                    }
                )
                .disabled(totalChapters <= 1)

                Button("下一章") {
                    onJumpToChapter(min(max(0, totalChapters - 1), currentChapterIndex + 1))
                }
                .font(.caption.weight(.semibold))
                .disabled(currentChapterIndex >= totalChapters - 1)
            }

            Text("第 \(displayedIndex + 1) / \(safeTotal) 章 · \(String(format: "%.2f%%", previewPercent))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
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
