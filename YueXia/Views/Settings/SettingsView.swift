import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(LibraryStore.self) private var store

    @State private var cacheBytes: Int64 = 0
    @State private var showingWiFiSheet = false
    @State private var showingFileImporter = false
    @State private var showingClearedAlert = false

    private var cacheFormatted: String {
        ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("导入与传书") {
                    Button {
                        showingWiFiSheet = true
                    } label: {
                        settingsRow(title: "Wi-Fi 局域网传书", icon: "wifi", iconColor: .blue)
                    }
                    .foregroundStyle(.primary)

                    Button {
                        showingFileImporter = true
                    } label: {
                        settingsRow(title: "从「文件」导入书籍或漫画", icon: "tray.and.arrow.down.fill", iconColor: .green)
                    }
                    .foregroundStyle(.primary)
                }

                Section("外观与书架") {
                    Picker(selection: Binding(
                        get: { store.preferences.appearanceMode },
                        set: {
                            store.preferences.appearanceMode = $0
                            store.saveDatabase()
                        }
                    )) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    } label: {
                        settingsRow(title: "外观主题", icon: "circle.lefthalf.filled", iconColor: .indigo)
                    }

                    Picker(selection: Binding(
                        get: { store.preferences.bookshelfColumns },
                        set: {
                            store.preferences.bookshelfColumns = $0
                            store.saveDatabase()
                        }
                    )) {
                        Text("4 列").tag(4)
                        Text("3 列").tag(3)
                    } label: {
                        settingsRow(title: "书架网格列数", icon: "square.grid.3x3.fill", iconColor: .cyan)
                    }

                    Toggle(isOn: Binding(
                        get: { store.preferences.showRecentHeroCarousel },
                        set: {
                            store.preferences.showRecentHeroCarousel = $0
                            store.saveDatabase()
                        }
                    )) {
                        settingsRow(title: "顶部「立即阅读」大图推荐", icon: "sparkles.rectangle.stack.fill", iconColor: .orange)
                    }
                }

                Section("阅读默认设置") {
                    NavigationLink {
                        NovelDefaultsSettingsView()
                    } label: {
                        settingsRow(title: "小说默认排版与翻页", icon: "book.pages.fill", iconColor: .mint)
                    }

                    NavigationLink {
                        ComicDefaultsSettingsView()
                    } label: {
                        settingsRow(title: "漫画默认看图偏好", icon: "photo.stack.fill", iconColor: .pink)
                    }

                    NavigationLink {
                        FontManagerView()
                    } label: {
                        HStack {
                            settingsRow(title: "自定义字体管理", icon: "textformat", iconColor: .purple)
                            Spacer()
                            Text("\(store.customFonts.count) 个")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("标签、备份与存储") {
                    NavigationLink {
                        TagManagerView()
                    } label: {
                        HStack {
                            settingsRow(title: "标签管理", icon: "tag.fill", iconColor: .orange)
                            Spacer()
                            Text("\(store.tags.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    NavigationLink {
                        BackupRestoreView()
                    } label: {
                        settingsRow(title: "笔记导出与备份恢复", icon: "externaldrive.fill.badge.checkmark", iconColor: .teal)
                    }

                    Button {
                        store.clearCache()
                        cacheBytes = store.calculateCacheSizeBytes()
                        showingClearedAlert = true
                    } label: {
                        HStack {
                            settingsRow(title: "清理缓存", icon: "trash.fill", iconColor: .red)
                            Spacer()
                            Text(cacheFormatted)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }

                Section("关于") {
                    LabeledContent("版本", value: "阅匣 1.0.0")
                    LabeledContent("支持格式", value: "TXT / EPUB / CBZ / ZIP / PDF")
                    LabeledContent("存储方式", value: "纯本地沙盒")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .onAppear {
                cacheBytes = store.calculateCacheSizeBytes()
            }
            .sheet(isPresented: $showingWiFiSheet) {
                WiFiTransferView()
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [
                    .plainText,
                    .pdf,
                    .zip,
                    UTType(filenameExtension: "epub") ?? .data,
                    UTType(filenameExtension: "cbz") ?? .zip
                ],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    Task {
                        for url in urls { _ = await store.importURL(url) }
                    }
                }
            }
            .alert("缓存已清理", isPresented: $showingClearedAlert) {
                Button("好的", role: .cancel) {}
            }
        }
    }

    private func settingsRow(title: String, icon: String, iconColor: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(iconColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
        }
    }
}

private struct NovelDefaultsSettingsView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        Form {
            Section("翻页与状态") {
                Picker("默认翻页方式", selection: Binding(
                    get: { store.preferences.pageTurnStyle },
                    set: {
                        store.preferences.pageTurnStyle = $0
                        store.saveDatabase()
                    }
                )) {
                    ForEach(PageTurnStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }

                Toggle("显示顶部章节标题与电量时间", isOn: Binding(
                    get: { store.preferences.showReaderStatusBarHeader },
                    set: {
                        store.preferences.showReaderStatusBarHeader = $0
                        store.saveDatabase()
                    }
                ))

                Toggle("阅读时保持屏幕常亮", isOn: Binding(
                    get: { store.preferences.keepScreenAwakeWhileReading },
                    set: {
                        store.preferences.keepScreenAwakeWhileReading = $0
                        store.saveDatabase()
                    }
                ))
            }

            Section("排版默认值") {
                LabeledContent("字号", value: String(format: "%.1f", store.preferences.novelFontSize))
                Slider(value: Binding(
                    get: { store.preferences.novelFontSize },
                    set: {
                        store.preferences.novelFontSize = $0
                        store.saveDatabase()
                    }
                ), in: 12...30, step: 0.5)

                Toggle("段落首行缩进", isOn: Binding(
                    get: { store.preferences.novelFirstLineIndent },
                    set: {
                        store.preferences.novelFirstLineIndent = $0
                        store.saveDatabase()
                    }
                ))
            }
        }
        .navigationTitle("小说默认设置")
    }
}

private struct ComicDefaultsSettingsView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        Form {
            Section("翻页与适配") {
                Picker("默认阅读方向", selection: Binding(
                    get: { store.preferences.defaultComicDirection },
                    set: {
                        store.preferences.defaultComicDirection = $0
                        store.saveDatabase()
                    }
                )) {
                    ForEach(ComicReadingDirection.allCases) { dir in
                        Text(dir.title).tag(dir)
                    }
                }

                Picker("默认缩放适配", selection: Binding(
                    get: { store.preferences.defaultComicFitMode },
                    set: {
                        store.preferences.defaultComicFitMode = $0
                        store.saveDatabase()
                    }
                )) {
                    ForEach(ComicFitMode.allCases) { fit in
                        Text(fit.title).tag(fit)
                    }
                }
            }

            Section("看图增强") {
                Toggle("自动切白边", isOn: Binding(
                    get: { store.preferences.comicAutoCropMargins },
                    set: {
                        store.preferences.comicAutoCropMargins = $0
                        store.saveDatabase()
                    }
                ))
                Toggle("竖屏自动拆分横向双页", isOn: Binding(
                    get: { store.preferences.comicSplitDoublePageInPortrait },
                    set: {
                        store.preferences.comicSplitDoublePageInPortrait = $0
                        store.saveDatabase()
                    }
                ))
                Toggle("点击屏幕左右边缘翻页", isOn: Binding(
                    get: { store.preferences.comicTapZonesEnabled },
                    set: {
                        store.preferences.comicTapZonesEnabled = $0
                        store.saveDatabase()
                    }
                ))
            }
        }
        .navigationTitle("漫画默认设置")
    }
}
