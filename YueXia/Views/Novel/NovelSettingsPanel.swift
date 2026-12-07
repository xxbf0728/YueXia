import SwiftUI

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
    let onOpenTOC: () -> Void
    let onJumpToChapter: (Int) -> Void

    @State private var showSpacingControls = false
    @State private var showFontPicker = false

    private var prefs: ReaderPreferences { store.preferences }

    var body: some View {
        VStack(spacing: 10) {
            if panelMode == .typography {
                typographyCard
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if panelMode == .progress {
                progressCard
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            bottomIconBar
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Typography Card (Aligned with Screenshot 6)

    private var typographyCard: some View {
        VStack(spacing: 14) {
            // Brightness Slider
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
                .tint(.white)

                Image(systemName: "sun.max.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            // Font Size / Font / Spacing Row
            HStack(spacing: 8) {
                pillButton("A-") {
                    store.preferences.novelFontSize = max(12.0, store.preferences.novelFontSize - 0.5)
                    store.saveDatabase()
                }

                Text(String(format: "%.1f", prefs.novelFontSize))
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .frame(minWidth: 42)

                pillButton("A+") {
                    store.preferences.novelFontSize = min(32.0, store.preferences.novelFontSize + 0.5)
                    store.saveDatabase()
                }

                pillButton("字体", isSelected: showFontPicker) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showFontPicker.toggle()
                        if showFontPicker { showSpacingControls = false }
                    }
                }

                pillButton("间距", isSelected: showSpacingControls) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showSpacingControls.toggle()
                        if showSpacingControls { showFontPicker = false }
                    }
                }
            }

            if showFontPicker {
                fontPickerSubPanel
            }

            if showSpacingControls {
                spacingSubPanel
            }

            // Custom Background + Circular Theme Swatches
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ColorPicker(
                        "",
                        selection: Binding(
                            get: { ColorHexHelper.color(from: store.preferences.customBackgroundHex) },
                            set: { newColor in
                                store.preferences.customBackgroundHex = ColorHexHelper.hexString(from: newColor)
                                store.preferences.novelThemePreset = .custom
                                store.saveDatabase()
                            }
                        ),
                        supportsOpacity: false
                    )
                    .labelsHidden()
                    .overlay {
                        Text("自定义背景")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(prefs.novelThemePreset == .custom ? Color.accentColor : Color.white.opacity(0.22), lineWidth: 1)
                            )
                            .allowsHitTesting(false)
                    }
                    .frame(width: 92, height: 34)

                    ForEach(NovelThemePreset.presetSwatches) { preset in
                        let selected = prefs.novelThemePreset == preset
                        Button {
                            store.preferences.novelThemePreset = preset
                            store.saveDatabase()
                        } label: {
                            Circle()
                                .fill(ColorHexHelper.color(from: preset.backgroundHex))
                                .frame(width: 34, height: 34)
                                .overlay(
                                    Circle()
                                        .stroke(selected ? Color.accentColor : Color.white.opacity(0.28), lineWidth: selected ? 2.5 : 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Page Turn Style Pills
            HStack(spacing: 8) {
                ForEach(PageTurnStyle.allCases) { style in
                    let isSelected = prefs.pageTurnStyle == style
                    Button {
                        store.preferences.pageTurnStyle = style
                        store.saveDatabase()
                    } label: {
                        Text(style.title)
                            .font(.system(size: 13, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.24) : Color.white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(isSelected ? Color.accentColor : Color.white.opacity(0.18), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.24), .white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
        )
    }

    private var fontPickerSubPanel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NovelFontFamily.allCases.filter { $0 != .custom }) { family in
                    let selected = prefs.novelFontFamily == family
                    Button {
                        store.preferences.novelFontFamily = family
                        store.saveDatabase()
                    } label: {
                        Text(family.title)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(selected ? Color.accentColor.opacity(0.25) : Color.white.opacity(0.07), in: Capsule())
                            .overlay(Capsule().stroke(selected ? Color.accentColor : Color.white.opacity(0.18), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                ForEach(store.customFonts) { custom in
                    let selected = prefs.novelFontFamily == .custom && prefs.customFontFileName == custom.fileName
                    Button {
                        store.preferences.novelFontFamily = .custom
                        store.preferences.customFontFileName = custom.fileName
                        store.saveDatabase()
                    } label: {
                        Text(custom.displayName)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(selected ? Color.accentColor.opacity(0.25) : Color.white.opacity(0.07), in: Capsule())
                            .overlay(Capsule().stroke(selected ? Color.accentColor : Color.white.opacity(0.18), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var spacingSubPanel: some View {
        VStack(spacing: 10) {
            spacingSlider("行距", value: Binding(
                get: { store.preferences.novelLineSpacing },
                set: { store.preferences.novelLineSpacing = $0; store.saveDatabase() }
            ), range: 2...24, format: "%.0f")

            spacingSlider("段距", value: Binding(
                get: { store.preferences.novelParagraphSpacing },
                set: { store.preferences.novelParagraphSpacing = $0; store.saveDatabase() }
            ), range: 0...32, format: "%.0f")

            spacingSlider("字距", value: Binding(
                get: { store.preferences.novelLetterSpacing },
                set: { store.preferences.novelLetterSpacing = $0; store.saveDatabase() }
            ), range: -0.5...3.0, format: "%.1f")

            spacingSlider("左右边距", value: Binding(
                get: { store.preferences.novelHorizontalMargin },
                set: { store.preferences.novelHorizontalMargin = $0; store.saveDatabase() }
            ), range: 10...48, format: "%.0f")

            Toggle("段落首行缩进两字", isOn: Binding(
                get: { store.preferences.novelFirstLineIndent },
                set: { store.preferences.novelFirstLineIndent = $0; store.saveDatabase() }
            ))
            .font(.caption)
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func spacingSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: format, value.wrappedValue))
                .font(.caption.monospacedDigit())
                .frame(width: 30, alignment: .trailing)
        }
    }

    // MARK: - Progress Card

    private var progressCard: some View {
        VStack(spacing: 12) {
            Text(currentChapterTitle)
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
                        get: { Double(currentChapterIndex) },
                        set: { onJumpToChapter(Int(round($0))) }
                    ),
                    in: 0...Double(max(1, totalChapters - 1)),
                    step: 1
                )

                Button("下一章") {
                    onJumpToChapter(min(max(0, totalChapters - 1), currentChapterIndex + 1))
                }
                .font(.caption.weight(.semibold))
                .disabled(currentChapterIndex >= totalChapters - 1)
            }

            Text("第 \(currentChapterIndex + 1) / \(max(1, totalChapters)) 章")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.24), .white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
        )
    }

    // MARK: - 4-Icon Bottom Bar (Screenshot 6 + Custom Progress & Gear Icons)

    private var bottomIconBar: some View {
        HStack {
            bottomBarButton(systemImage: "list.bullet", isActive: false) {
                onOpenTOC()
            }
            Spacer()
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    panelMode = (panelMode == .progress) ? .none : .progress
                }
            } label: {
                ProgressTrackSliderIcon(isActive: panelMode == .progress)
                    .frame(width: 40, height: 32)
            }
            .buttonStyle(.plain)
            Spacer()
            bottomBarButton(
                systemImage: prefs.novelThemePreset.isDark ? "sun.max" : "moon",
                isActive: false
            ) {
                store.preferences.novelThemePreset = prefs.novelThemePreset.isDark ? .warmSepia : .pureBlack
                store.saveDatabase()
            }
            Spacer()
            bottomBarButton(systemImage: "gearshape", isActive: panelMode == .typography) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    panelMode = (panelMode == .typography) ? .none : .typography
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.24), .white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
        )
    }

    private func bottomBarButton(systemImage: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : .primary)
                .frame(width: 40, height: 32)
        }
        .buttonStyle(.plain)
    }

    private func pillButton(_ title: String, isSelected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    isSelected ? Color.accentColor.opacity(0.24) : Color.white.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(isSelected ? Color.accentColor : Color.white.opacity(0.2), lineWidth: 1)
                )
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
                    .frame(width: 7, height: 1.8)
                Spacer(minLength: 7)
                Capsule()
                    .fill(strokeColor)
                    .frame(width: 7, height: 1.8)
            }
            .frame(width: 22)

            Circle()
                .stroke(strokeColor, lineWidth: 1.8)
                .frame(width: 8, height: 8)
        }
    }
}
