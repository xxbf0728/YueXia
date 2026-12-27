import LocalAuthentication
import SwiftUI

struct SettingsView: View {
    @Environment(LibraryStore.self) private var store

    @State private var booksBytes: Int64 = 0
    @State private var cacheBytes: Int64 = 0
    @State private var showingClearedAlert = false
    @State private var showingStorageManagement = false
    @State private var lockUnavailableAlert = false
    @State private var lockUnavailableMessage = ""

    private var readingBookCount: Int {
        store.books.filter { $0.progress > 0.0001 && $0.progress < 0.999 }.count
    }

    private var finishedBookCount: Int {
        store.books.filter { $0.progress >= 0.999 }.count
    }

    private var excerptCount: Int {
        store.annotations.filter { $0.kind.isNovelExcerpt }.count
    }

    private var bookmarkCount: Int {
        store.annotations.filter { $0.kind.isBookmarkCollection }.count
    }

    private var formattedReadingTime: String {
        let totalMinutes = Int(store.preferences.totalReadingSeconds / 60)
        if totalMinutes <= 0 {
            return "0 分钟"
        }
        if totalMinutes < 60 {
            return "\(totalMinutes) 分钟"
        }
        let hours = store.preferences.totalReadingSeconds / 3600.0
        return String(format: "%.1f 小时", hours)
    }

    private var cacheSizeFormatted: String {
        ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)
    }

    private var appVersionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "v\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                // 1. 顶部阅读统计卡片
                Section {
                    readingStatsCard
                        .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                }

                // 2. 隐私与安全
                Section("隐私与安全") {
                    Toggle(isOn: Binding(
                        get: { store.preferences.enableAppLock },
                        set: { newValue in
                            handleAppLockToggle(newValue)
                        }
                    )) {
                        settingsRow(title: "Face ID 应用锁", icon: "faceid")
                    }

                    Toggle(isOn: Binding(
                        get: { store.preferences.hideContentInAppSwitcher },
                        set: {
                            store.preferences.hideContentInAppSwitcher = $0
                            store.saveDatabase()
                        }
                    )) {
                        settingsRow(title: "切后台模糊遮罩", icon: "eye.slash")
                    }
                }

                // 3. 存储与缓存
                Section("存储与缓存") {
                    Picker(selection: Binding(
                        get: { store.preferences.comicCompressionMode },
                        set: {
                            store.preferences.comicCompressionMode = $0
                            store.saveDatabase()
                        }
                    )) {
                        ForEach(ComicCompressionMode.allCases) { mode in
                            Text(comicCompressionShortTitle(for: mode))
                                .lineLimit(1)
                                .tag(mode)
                        }
                    } label: {
                        settingsRow(title: "漫画压缩", icon: "rectangle.compress.vertical")
                    }

                    if store.preferences.comicCompressionMode != .off {
                        Text("新导入的漫画会自动有损压缩。校验通过且体积变小后会替换库内文件，原画质无法恢复。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        showingStorageManagement = true
                    } label: {
                        HStack {
                            settingsRow(title: "存储空间管理", icon: "externaldrive.badge.checkmark")
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: booksBytes + cacheBytes, countStyle: .file))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .tint(.primary)

                    Button(role: .destructive) {
                        store.clearCache()
                        Task {
                            await refreshStorageStats()
                        }
                        showingClearedAlert = true
                    } label: {
                        let destructiveColor: Color = store.isCompressingComics ? .red.opacity(0.4) : .red
                        HStack {
                            HStack(spacing: 12) {
                                Image(systemName: "trash")
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundStyle(destructiveColor)
                                    .frame(width: 24)
                                Text("清理缓存")
                                    .foregroundStyle(destructiveColor)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(cacheSizeFormatted)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(store.isCompressingComics)
                }

                // 4. 通用与数据
                Section("通用与数据") {
                    Picker(selection: Binding(
                        get: { store.preferences.bookshelfViewMode },
                        set: {
                            store.preferences.bookshelfViewMode = $0
                            store.saveDatabase()
                        }
                    )) {
                        ForEach(BookshelfViewMode.allCases) { mode in
                            Text(bookshelfViewModeShortTitle(for: mode))
                                .lineLimit(1)
                                .tag(mode)
                        }
                    } label: {
                        settingsRow(title: "书架视图", icon: "square.grid.2x2")
                    }

                    Picker(selection: Binding(
                        get: { store.preferences.appearanceMode },
                        set: {
                            store.preferences.appearanceMode = $0
                            store.saveDatabase()
                        }
                    )) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.title)
                                .lineLimit(1)
                                .tag(mode)
                        }
                    } label: {
                        settingsRow(title: "外观模式", icon: "circle.lefthalf.filled")
                    }

                    Toggle(isOn: Binding(
                        get: { store.preferences.keepScreenAwakeWhileReading },
                        set: {
                            store.preferences.keepScreenAwakeWhileReading = $0
                            store.saveDatabase()
                        }
                    )) {
                        settingsRow(title: "阅读时屏幕常亮", icon: "sun.max")
                    }

                    Toggle(isOn: Binding(
                        get: { store.preferences.enableHapticFeedback },
                        set: {
                            store.preferences.enableHapticFeedback = $0
                            store.saveDatabase()
                        }
                    )) {
                        settingsRow(title: "触感反馈", icon: "hand.tap")
                    }

                    LabeledContent {
                        Text(appVersionText)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } label: {
                        settingsRow(title: "关于", icon: "info.circle")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                Task {
                    await refreshStorageStats()
                }
            }
            .onChange(of: store.isCompressingComics) { oldVal, newVal in
                if oldVal && !newVal {
                    Task {
                        await refreshStorageStats()
                    }
                }
            }
            .sheet(isPresented: $showingStorageManagement, onDismiss: {
                Task {
                    await refreshStorageStats()
                }
            }) {
                StorageManagementView()
            }
            .alert("缓存已清理", isPresented: $showingClearedAlert) {
                Button("好的", role: .cancel) {}
            } message: {
                Text("仅清理了临时缓存，书籍和阅读进度不受影响。")
            }
            .alert("无法启用应用锁", isPresented: $lockUnavailableAlert) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(lockUnavailableMessage)
            }
        }
    }

    private var readingStatsCard: some View {
        HStack(spacing: 0) {
            statColumn(value: formattedReadingTime, label: "总阅读时长")
            Divider().frame(height: 32)
            statColumn(value: "\(readingBookCount) / \(finishedBookCount)", label: "在读 / 读完")
            Divider().frame(height: 32)
            statColumn(value: "\(excerptCount) / \(bookmarkCount)", label: "摘录 / 书签")
        }
        .padding(.vertical, 6)
    }

    private func statColumn(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func bookshelfViewModeShortTitle(for mode: BookshelfViewMode) -> String {
        switch mode {
        case .grid:
            return "网格"
        case .list:
            return "列表"
        }
    }

    private func comicCompressionShortTitle(for mode: ComicCompressionMode) -> String {
        switch mode {
        case .heic:
            return "HEIC"
        case .jpeg:
            return "JPG"
        case .off:
            return "关闭"
        }
    }

    private func settingsRow(title: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            Text(title)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    private func handleAppLockToggle(_ enabled: Bool) {
        if !enabled {
            store.preferences.enableAppLock = false
            store.saveDatabase()
            return
        }

        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            lockUnavailableMessage = error?.localizedDescription ?? "请先在系统设置中开启面容 ID 或设备密码。"
            lockUnavailableAlert = true
            store.preferences.enableAppLock = false
            store.saveDatabase()
            return
        }

        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "开启应用锁以保护阅匣隐私") { success, evalError in
            Task { @MainActor in
                if success {
                    store.preferences.enableAppLock = true
                    store.saveDatabase()
                } else {
                    store.preferences.enableAppLock = false
                    store.saveDatabase()
                    if let evalError {
                        lockUnavailableMessage = evalError.localizedDescription
                        lockUnavailableAlert = true
                    }
                }
            }
        }
    }

    private func refreshStorageStats() async {
        let breakdown = await store.calculateStorageBreakdown()
        let fallbackSize = store.books.reduce(Int64(0)) { $0 + $1.fileSize }
        booksBytes = max(breakdown.totalBooksBytes, fallbackSize)
        cacheBytes = breakdown.cacheBytes
    }
}
