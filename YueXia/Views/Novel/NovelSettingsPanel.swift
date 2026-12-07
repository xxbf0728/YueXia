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

    private var prefs: ReaderPreferences { store.preferences }

    var body: some View {
        VStack(spacing: 0) {
            if panelMode == .typography {
                typographyCard
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                Divider().opacity(0.35)
            } else if panelMode == .progress {
                progressCard
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                Divider().opacity(0.35)
            }

            bottomIconBar
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 6)
        .background {
            Color.clear
                .liquidGlassBottomDock(topRadius: 24)
                .ignoresSafeArea(edges: .bottom)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: panelMode)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: showSpacingControls)
    }

    // MARK: - Expandable Typography Section

    private var typographyCard: some View {
        VStack(spacing: 15) {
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

                Image(systemName: "sun.max")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            // Font Size Capsule + Spacing/Margin Toggle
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

                Button {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        showSpacingControls.toggle()
                    }
                } label: {
                    Label("间距边距", systemImage: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 38)
                        .background(
                            showSpacingControls ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.07),
                            in: Capsule()
                        )
                        .foregroundStyle(showSpacingControls ? Color.accentColor : .primary)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            if showSpacingControls {
                spacingSubPanel
            }

            // Single Row of 5 Minimalist Circular Swatches
            HStack {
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
                                    .stroke(selected ? Color.accentColor : Color.primary.opacity(0.22), lineWidth: selected ? 2.5 : 1)
                            )
                    }
                    .buttonStyle(.plain)

                    if preset != NovelThemePreset.presetSwatches.last {
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 6)

            // Page Turn Style Selector
            HStack(spacing: 6) {
                ForEach(PageTurnStyle.allCases) { style in
                    let isSelected = prefs.pageTurnStyle == style
                    Button {
                        store.preferences.pageTurnStyle = style
                        store.saveDatabase()
                    } label: {
                        Text(style.title)
                            .font(.system(size: 13, weight: .medium))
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
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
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
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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

    // MARK: - Expandable Progress Section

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
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
    }

    // MARK: - Full-Width Horizontal 4-Button Bottom Dock Bar

    private var bottomIconBar: some View {
        HStack(spacing: 0) {
            bottomBarButton(title: "目录", systemImage: "list.bullet", isActive: false) {
                onOpenTOC()
            }

            Button {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    panelMode = (panelMode == .progress) ? .none : .progress
                }
            } label: {
                VStack(spacing: 3) {
                    ProgressTrackSliderIcon(isActive: panelMode == .progress)
                        .frame(height: 20)
                    Text("进度")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(panelMode == .progress ? Color.accentColor : .primary)
                }
                .frame(maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            bottomBarButton(
                title: prefs.novelThemePreset.isDark ? "日间" : "夜间",
                systemImage: prefs.novelThemePreset.isDark ? "sun.max" : "moon",
                isActive: false
            ) {
                store.preferences.novelThemePreset = prefs.novelThemePreset.isDark ? .warmSepia : .pureBlack
                store.saveDatabase()
            }

            bottomBarButton(title: "设置", systemImage: "gearshape", isActive: panelMode == .typography) {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    panelMode = (panelMode == .typography) ? .none : .typography
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
    }

    private func bottomBarButton(title: String, systemImage: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(isActive ? Color.accentColor : .primary)
                    .frame(height: 20)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isActive ? Color.accentColor : .primary)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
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
