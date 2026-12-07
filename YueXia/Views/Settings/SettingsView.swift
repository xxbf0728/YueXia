import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(LibraryStore.self) private var store

    @State private var cacheBytes: Int64 = 0
    @State private var showingClearedAlert = false

    private var cacheFormatted: String {
        ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)
    }

    private var pendingFeedbackCount: Int {
        store.feedbackItems.filter { !$0.isResolved }.count
    }

    var body: some View {
        NavigationStack {
            List {
                Section("设置") {
                    NavigationLink {
                        BookshelfDefaultsSettingsView()
                    } label: {
                        settingsRow(title: "书架设置", icon: "books.vertical")
                    }

                    NavigationLink {
                        ReadingDefaultsSettingsView()
                    } label: {
                        settingsRow(title: "阅读设置", icon: "book")
                    }

                    NavigationLink {
                        DataBackupSettingsView(cacheFormatted: cacheFormatted) {
                            store.clearCache()
                            cacheBytes = store.calculateCacheSizeBytes()
                            showingClearedAlert = true
                        }
                    } label: {
                        settingsRow(title: "数据与备份", icon: "externaldrive")
                    }
                }

                Section("外观") {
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
                        settingsRow(title: "外观主题", icon: "sun.max")
                    }
                }

                Section("其他") {
                    NavigationLink {
                        FeedbackView()
                    } label: {
                        HStack {
                            settingsRow(title: "意见反馈", icon: "bubble.left")
                            Spacer()
                            if pendingFeedbackCount > 0 {
                                Text("\(pendingFeedbackCount) 条待处理")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .onAppear {
                cacheBytes = store.calculateCacheSizeBytes()
            }
            .alert("缓存已清理", isPresented: $showingClearedAlert) {
                Button("好的", role: .cancel) {}
            }
        }
    }

    private func settingsRow(title: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            Text(title)
        }
    }
}

private struct BookshelfDefaultsSettingsView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        Form {
            Section("显示与排序") {
                Picker("书架视图", selection: Binding(
                    get: { store.preferences.bookshelfViewMode },
                    set: {
                        store.preferences.bookshelfViewMode = $0
                        store.preferences.bookshelfListView = ($0 == .list)
                        store.saveDatabase()
                    }
                )) {
                    ForEach(BookshelfViewMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Picker("默认排序", selection: Binding(
                    get: { store.preferences.bookshelfSortOrder },
                    set: {
                        store.preferences.bookshelfSortOrder = $0
                        store.saveDatabase()
                    }
                )) {
                    ForEach([BookshelfSortOrder.addedAt, .lastOpened, .title, .author]) { order in
                        Text(order.title).tag(order)
                    }
                }
            }

            Section("标签库") {
                NavigationLink("标签管理 (\(store.tags.count))") {
                    TagManagerView()
                }
            }
        }
        .navigationTitle("书架设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ReadingDefaultsSettingsView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        Form {
            Section("小说默认") {
                Picker("翻页方式", selection: Binding(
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

                Toggle("显示顶部状态栏", isOn: Binding(
                    get: { store.preferences.showReaderStatusBarHeader },
                    set: {
                        store.preferences.showReaderStatusBarHeader = $0
                        store.saveDatabase()
                    }
                ))

                Toggle("段落首行缩进", isOn: Binding(
                    get: { store.preferences.novelFirstLineIndent },
                    set: {
                        store.preferences.novelFirstLineIndent = $0
                        store.saveDatabase()
                    }
                ))
            }

            Section("漫画默认") {
                Picker("阅读方向", selection: Binding(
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

                Picker("画面适配", selection: Binding(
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

                Toggle("显示阅读时间", isOn: Binding(
                    get: { store.preferences.showComicReadingTimer },
                    set: {
                        store.preferences.showComicReadingTimer = $0
                        store.saveDatabase()
                    }
                ))

                LabeledContent("放大镜默认倍率", value: String(format: "%.1f×", store.preferences.comicLoupeMagnification))
                Slider(
                    value: Binding(
                        get: { store.preferences.comicLoupeMagnification },
                        set: {
                            store.preferences.comicLoupeMagnification = $0
                            store.saveDatabase()
                        }
                    ),
                    in: 1.5...5.0,
                    step: 0.1
                )
            }

            Section("通用") {
                Toggle("阅读时保持屏幕常亮", isOn: Binding(
                    get: { store.preferences.keepScreenAwakeWhileReading },
                    set: {
                        store.preferences.keepScreenAwakeWhileReading = $0
                        store.saveDatabase()
                    }
                ))
            }
        }
        .navigationTitle("阅读设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DataBackupSettingsView: View {
    @Environment(LibraryStore.self) private var store
    let cacheFormatted: String
    let onClearCache: () -> Void

    var body: some View {
        Form {
            Section {
                NavigationLink("笔记导出与备份恢复") {
                    BackupRestoreView()
                }
                Button(role: .destructive, action: onClearCache) {
                    HStack {
                        Text("清理临时缓存")
                        Spacer()
                        Text(cacheFormatted)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("关于") {
                LabeledContent("版本", value: "阅匣 1.0.0")
                LabeledContent("支持格式", value: "TXT / EPUB / CBZ / ZIP / PDF")
                LabeledContent("存储方式", value: "纯本地沙盒")
            }
        }
        .navigationTitle("数据与备份")
        .navigationBarTitleDisplayMode(.inline)
    }
}
