import SwiftUI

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
    let onOpenTOC: () -> Void
    let onJumpToChapter: (Int) -> Void

    @State private var showSpacingControls = false
    @Namespace private var glassNamespace

    private var prefs: ReaderPreferences { store.preferences }

    var body: some View {
        floatingContainer
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: panelMode)
            .animation(.spring(response: 0.30, dampingFraction: 0.86), value: showSpacingControls)
    }

    @ViewBuilder
    private var floatingContainer: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 12) {
                VStack(spacing: 10) {
                    if panelMode == .typography {
                        typographyCard
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                            .glassEffectID("novelExpandedCard", in: glassNamespace)
                            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                    } else if panelMode == .progress {
                        progressCard
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                            .glassEffectID("novelExpandedCard", in: glassNamespace)
                            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                    }

                    bottomIconBar
                        .glassEffect(.regular.interactive(), in: ConcentricRectangle(corners: .concentric(minimum: 28), isUniform: true))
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
            if panelMode == .typography {
                typographyCard
                    .liquidGlassCard(cornerRadius: 28)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if panelMode == .progress {
                progressCard
                    .liquidGlassCard(cornerRadius: 28)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            bottomIconBar
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 36, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 36, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
        }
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

            // Page Turn Style Selector (Slide / Curl / Cover / Scroll / None)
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

            spacingSlider("上下边距", value: Binding(
                get: { store.preferences.novelVerticalMargin },
                set: { store.preferences.novelVerticalMargin = $0; store.saveDatabase() }
            ), range: 8...60, format: "%.0f")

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
                title: prefs.novelThemePreset.isDark ? "日间" : "夜间",
                systemImage: prefs.novelThemePreset.isDark ? "sun.max" : "moon",
                isActive: false
            ) {
                store.preferences.novelThemePreset = prefs.novelThemePreset.isDark ? .warmSepia : .pureBlack
                store.saveDatabase()
            }

            bottomBarButton(title: "设置", systemImage: "gearshape", isActive: panelMode == .typography) {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    panelMode = (panelMode == .typography) ? .none : .typography
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 58)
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
