import SwiftUI

struct ComicSettingsSheet: View {
    @Binding var pageTransition: ComicPageTransition
    @Binding var scrollDirection: ComicScrollDirection
    @Binding var pageCountMode: ComicPageCountMode
    @Binding var fitMode: ComicFitMode
    @Binding var backgroundHex: String
    @Binding var dockPosition: ComicDockPosition

    let onPageTransitionChanged: (ComicPageTransition) -> Void
    let onScrollDirectionChanged: (ComicScrollDirection) -> Void
    let onPageCountModeChanged: (ComicPageCountMode) -> Void
    let onDockPositionChanged: (ComicDockPosition) -> Void
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("阅读配置")
                    .font(.headline)
                    .foregroundStyle(.primary)

                HStack {
                    closeButton
                    Spacer()
                    confirmButton
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            List {
                Section {
                    menuRow(
                        title: "页面过渡",
                        currentTitle: pageTransition.title
                    ) {
                        Section("页面过渡") {
                            Picker("页面过渡", selection: Binding(
                                get: { pageTransition },
                                set: { newVal in
                                    pageTransition = newVal
                                    onPageTransitionChanged(newVal)
                                }
                            )) {
                                ForEach(ComicPageTransition.allCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    menuRow(
                        title: "滚动方向",
                        currentTitle: scrollDirection.title
                    ) {
                        Section("滚动方向") {
                            Picker("滚动方向", selection: Binding(
                                get: { scrollDirection },
                                set: { newDir in
                                    scrollDirection = newDir
                                    onScrollDirectionChanged(newDir)
                                }
                            )) {
                                ForEach(ComicScrollDirection.allCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    menuRow(
                        title: "页数",
                        currentTitle: pageCountMode.title
                    ) {
                        Section("页数") {
                            Picker("页数", selection: Binding(
                                get: { pageCountMode },
                                set: { newMode in
                                    pageCountMode = newMode
                                    onPageCountModeChanged(newMode)
                                }
                            )) {
                                ForEach(ComicPageCountMode.allCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    menuRow(
                        title: "页面装配",
                        currentTitle: fitMode.panelsTitle
                    ) {
                        Section("页面装配") {
                            Picker("页面装配", selection: $fitMode) {
                                ForEach(ComicFitMode.allCases) { item in
                                    Label(item.panelsTitle, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    menuRow(
                        title: "背景颜色",
                        currentTitle: ComicBackgroundPreset.from(hex: backgroundHex).title
                    ) {
                        Section("背景颜色") {
                            Picker("背景颜色", selection: Binding(
                                get: { ComicBackgroundPreset.from(hex: backgroundHex) },
                                set: { preset in
                                    backgroundHex = preset.rawValue
                                }
                            )) {
                                ForEach(ComicBackgroundPreset.allCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }

                    menuRow(
                        title: "进度条位置",
                        currentTitle: dockPosition.title
                    ) {
                        Section("进度条位置") {
                            Picker("进度条位置", selection: Binding(
                                get: { dockPosition },
                                set: { newPos in
                                    dockPosition = newPos
                                    onDockPositionChanged(newPos)
                                }
                            )) {
                                ForEach(ComicDockPosition.panelsCases) { item in
                                    Label(item.title, systemImage: item.symbolName).tag(item)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 12, for: .scrollContent)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    @ViewBuilder
    private var closeButton: some View {
        let icon = Image(systemName: "xmark")
            .font(.system(size: 15, weight: .semibold))
            .frame(width: 24, height: 24)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Button(action: onCancel) {
                icon
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
        } else {
            Button(action: onCancel) {
                icon
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
        }
        #else
        Button(action: onCancel) {
            icon
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        #endif
    }

    @ViewBuilder
    private var confirmButton: some View {
        let icon = Image(systemName: "checkmark")
            .font(.system(size: 15, weight: .bold))
            .frame(width: 24, height: 24)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Button(action: onConfirm) {
                icon
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(.blue)
        } else {
            Button(action: onConfirm) {
                icon
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.blue, in: Circle())
            }
            .buttonStyle(.plain)
        }
        #else
        Button(action: onConfirm) {
            icon
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Color.blue, in: Circle())
        }
        .buttonStyle(.plain)
        #endif
    }

    private func menuRow<MenuContent: View>(
        title: String,
        currentTitle: String,
        @ViewBuilder menuContent: @escaping () -> MenuContent
    ) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
            Menu {
                menuContent()
            } label: {
                HStack(spacing: 4) {
                    Text(currentTitle)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(.blue)
            }
        }
        .frame(minHeight: 28)
        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
    }
}

private extension ComicFitMode {
    var panelsTitle: String {
        switch self {
        case .fitScreen: return "适应屏幕"
        case .fitWidth: return "适应宽度"
        case .fitHeight: return "适应高度"
        }
    }

    var symbolName: String {
        switch self {
        case .fitScreen: return "arrow.up.left.and.arrow.down.right"
        case .fitWidth: return "arrow.left.and.right"
        case .fitHeight: return "arrow.up.and.down"
        }
    }
}
