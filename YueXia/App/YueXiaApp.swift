import LocalAuthentication
import SwiftUI
import UIKit

@main
struct YueXiaApp: App {
    @Environment(\.scenePhase) private var scenePhase

    private struct PendingOpenURLConflict: Identifiable {
        let id = UUID()
        let match: ImportDuplicateMatch
        let stagedDir: URL
        let stagedFileURL: URL
    }

    private struct FailedOpenURLImport: Identifiable {
        let id = UUID()
        let fileName: String
        let stagedDir: URL?
        let retryURL: URL
    }

    @State private var store: LibraryStore
    @State private var activeTarget: ReaderLaunchTarget?
    @State private var pendingOpenConflict: PendingOpenURLConflict?
    @State private var failedOpenImport: FailedOpenURLImport?
    @State private var isAppLocked: Bool
    @State private var isLockWindowVisible = false
    @State private var isAuthenticating = false
    @State private var hasCheckedInitialLock = false
    @State private var lockErrorMessage: String?
    @State private var pendingOpenURLs: [URL] = []
    @State private var readingSessionStart: Date?

    init() {
        let libraryStore = LibraryStore()
        _store = State(initialValue: libraryStore)
        _isAppLocked = State(initialValue: libraryStore.preferences.enableAppLock)
        PrivacyBlurWindowManager.shared.isEnabled = {
            libraryStore.preferences.hideContentInAppSwitcher
        }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if store.libraryUnavailable {
                    ContentUnavailableView {
                        Label("无法读取书库", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text("已暂停写入。请检查可用空间和文件状态后重试。")
                    } actions: {
                        Button("重试") {
                            store.openLibrary()
                            if !store.libraryUnavailable && store.preferences.enableAppLock {
                                isAppLocked = true
                                syncLockWindow()
                                authenticateIfNeeded()
                            }
                        }
                    }
                } else {
                    RootTabView(activeTarget: $activeTarget)
                        .environment(store)
                        .preferredColorScheme(store.preferences.appearanceMode.colorScheme)
                        .onOpenURL { url in
                            Task {
                                await handleIncomingOpenURL(url)
                            }
                        }
                        .sheet(item: $pendingOpenConflict) { conflict in
                            ImportDuplicateSheetView(
                                match: conflict.match,
                                remainingConflictCount: 1
                            ) { action in
                                pendingOpenConflict = nil
                                Task {
                                    await resolveIncomingOpenConflict(conflict, action: action)
                                }
                            }
                            .presentationDetents([.medium, .large])
                            .interactiveDismissDisabled(true)
                        }
                        .alert("导入失败", isPresented: Binding(
                            get: { failedOpenImport != nil },
                            set: { newValue in
                                if !newValue {
                                    if let dir = failedOpenImport?.stagedDir {
                                        try? FileManager.default.removeItem(at: dir)
                                    }
                                    failedOpenImport = nil
                                }
                            }
                        ), presenting: failedOpenImport) { failed in
                            Button("重试") {
                                let retry = failed
                                failedOpenImport = nil
                                Task {
                                    await retryFailedOpenImport(retry)
                                }
                            }
                            Button("关闭", role: .cancel) {
                                if let dir = failed.stagedDir {
                                    try? FileManager.default.removeItem(at: dir)
                                }
                                failedOpenImport = nil
                            }
                        } message: { failed in
                            Text("“\(failed.fileName)”未能导入。请检查文件格式、内容和可用空间后重试。")
                        }
                }

                if isAppLocked && !isLockWindowVisible {
                    lockOverlayView
                }
            }
            .alert("存储提示", isPresented: Binding(
                get: { store.storageError != nil },
                set: { if !$0 { store.storageError = nil } }
            )) {
                if store.hasUnsavedChanges {
                    Button("重试保存") { Task { @MainActor in _ = store.commitDatabase() } }
                }
                Button("关闭", role: .cancel) {}
            } message: { Text(store.storageError ?? "") }
            .onAppear {
                applyWindowInterfaceStyle(store.preferences.appearanceMode)
                syncLockWindow()
                guard !hasCheckedInitialLock else { return }
                hasCheckedInitialLock = true
                if store.preferences.enableAppLock {
                    isAppLocked = true
                    syncLockWindow()
                    authenticateIfNeeded()
                }
            }
            .onChange(of: store.preferences.appearanceMode) { _, newMode in
                applyWindowInterfaceStyle(newMode)
                if isAppLocked {
                    syncLockWindow()
                }
            }
            .onChange(of: isAppLocked) { _, locked in
                syncLockWindow()
                syncReadingSessionTimer()
                if !locked {
                    processPendingOpenURLsIfNeeded()
                }
            }
            .onChange(of: lockErrorMessage) { _, _ in
                if isAppLocked {
                    syncLockWindow()
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .background:
                    flushReadingSession()
                    if store.preferences.enableAppLock {
                        isAppLocked = true
                        lockErrorMessage = nil
                        syncLockWindow()
                    }
                case .inactive:
                    flushReadingSession()
                case .active:
                    applyWindowInterfaceStyle(store.preferences.appearanceMode)
                    syncReadingSessionTimer()
                    if isAppLocked && store.preferences.enableAppLock {
                        syncLockWindow()
                        authenticateIfNeeded()
                    }
                @unknown default:
                    break
                }
            }
            .onChange(of: activeTarget) { _, _ in
                syncReadingSessionTimer()
            }
            .onChange(of: store.preferences.enableAppLock) { _, enabled in
                if !enabled {
                    isAppLocked = false
                    lockErrorMessage = nil
                }
            }
        }
    }

    private var lockOverlayView: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(Color.accentColor)

                Text("阅匣已锁定")
                    .font(.title3.weight(.semibold))

                if let lockErrorMessage {
                    Text(lockErrorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                Button("点击解锁") {
                    authenticateIfNeeded()
                }
                .liquidGlassButton(prominent: true)
                .controlSize(.large)
                .padding(.top, 4)
            }
            .padding(24)
        }
    }

    private func uiInterfaceStyle(for mode: AppAppearanceMode) -> UIUserInterfaceStyle {
        switch mode {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    @MainActor
    private func syncLockWindow() {
        let style = uiInterfaceStyle(for: store.preferences.appearanceMode)
        isLockWindowVisible = AppLockWindowManager.shared.update(
            isLocked: isAppLocked,
            interfaceStyle: style
        ) {
            lockOverlayView
        }
    }

    @MainActor
    private func applyWindowInterfaceStyle(_ mode: AppAppearanceMode) {
        let style = uiInterfaceStyle(for: mode)
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    private func syncReadingSessionTimer() {
        if activeTarget != nil && scenePhase == .active && !isAppLocked {
            if readingSessionStart == nil {
                readingSessionStart = Date()
            }
        } else {
            flushReadingSession()
        }
    }

    private func flushReadingSession() {
        guard let start = readingSessionStart else { return }
        readingSessionStart = nil
        let elapsed = Date().timeIntervalSince(start)
        guard elapsed >= 1.0 else { return }
        store.preferences.totalReadingSeconds += elapsed
        store.saveDatabase()
    }

    private nonisolated static func copyIncomingURLToTemp(_ sourceURL: URL) -> (dir: URL, fileURL: URL)? {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let fm = FileManager()
        guard fm.fileExists(atPath: sourceURL.path) else { return nil }
        let dir = fm.temporaryDirectory.appendingPathComponent("yuexia_open_\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(sourceURL.lastPathComponent)
            try fm.copyItem(at: sourceURL, to: dest)
            return (dir, dest)
        } catch {
            try? fm.removeItem(at: dir)
            return nil
        }
    }

    @MainActor
    private func handleIncomingOpenURL(_ url: URL) async {
        if isAppLocked {
            pendingOpenURLs.append(url)
            return
        }

        let staged = await Task.detached(priority: .userInitiated) {
            Self.copyIncomingURLToTemp(url)
        }.value
        let targetURL = staged?.fileURL ?? url
        let stagedDir = staged?.dir

        if let duplicate = await store.findDuplicateAsync(for: targetURL) {
            if duplicate.reason == .identicalContent {
                if let stagedDir { try? FileManager.default.removeItem(at: stagedDir) }
                activeTarget = ReaderLaunchTarget(bookId: duplicate.existingBook.id)
                return
            }
            if let staged {
                pendingOpenConflict = PendingOpenURLConflict(
                    match: duplicate,
                    stagedDir: staged.dir,
                    stagedFileURL: staged.fileURL
                )
                return
            }
        }

        if let imported = await store.importURL(targetURL) {
            if let stagedDir { try? FileManager.default.removeItem(at: stagedDir) }
            activeTarget = ReaderLaunchTarget(bookId: imported.id)
        } else {
            failedOpenImport = FailedOpenURLImport(
                fileName: targetURL.lastPathComponent,
                stagedDir: stagedDir,
                retryURL: targetURL
            )
        }
    }

    @MainActor
    private func processPendingOpenURLsIfNeeded() {
        guard !isAppLocked, !pendingOpenURLs.isEmpty else { return }
        let queued = pendingOpenURLs
        pendingOpenURLs.removeAll()
        Task { @MainActor in
            for (index, url) in queued.enumerated() {
                if isAppLocked {
                    pendingOpenURLs.insert(contentsOf: queued[index...], at: 0)
                    return
                }
                await handleIncomingOpenURL(url)
            }
        }
    }

    @MainActor
    private func resolveIncomingOpenConflict(_ conflict: PendingOpenURLConflict, action: ImportConflictAction) async {
        switch action {
        case .skip, .skipAll, .cancelAll:
            try? FileManager.default.removeItem(at: conflict.stagedDir)
        case .keepBoth, .keepAll:
            if let imported = await store.importURL(conflict.stagedFileURL) {
                try? FileManager.default.removeItem(at: conflict.stagedDir)
                activeTarget = ReaderLaunchTarget(bookId: imported.id)
            } else {
                failedOpenImport = FailedOpenURLImport(
                    fileName: conflict.stagedFileURL.lastPathComponent,
                    stagedDir: conflict.stagedDir,
                    retryURL: conflict.stagedFileURL
                )
            }
        case .replace(let preserveProgress, let updateMetadata):
            if let replaced = await store.replaceBook(
                conflict.match.existingBook,
                with: conflict.stagedFileURL,
                preserveProgress: preserveProgress,
                updateMetadata: updateMetadata
            ) {
                try? FileManager.default.removeItem(at: conflict.stagedDir)
                activeTarget = ReaderLaunchTarget(bookId: replaced.id)
            } else {
                failedOpenImport = FailedOpenURLImport(
                    fileName: conflict.stagedFileURL.lastPathComponent,
                    stagedDir: conflict.stagedDir,
                    retryURL: conflict.stagedFileURL
                )
            }
        }
    }

    @MainActor
    private func retryFailedOpenImport(_ failed: FailedOpenURLImport) async {
        if let imported = await store.importURL(failed.retryURL) {
            if let dir = failed.stagedDir { try? FileManager.default.removeItem(at: dir) }
            activeTarget = ReaderLaunchTarget(bookId: imported.id)
        } else {
            failedOpenImport = failed
        }
    }

    private func authenticateIfNeeded() {
        guard isAppLocked, !isAuthenticating else { return }
        let context = LAContext()
        var authError: NSError?

        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            // If the device has neither biometrics nor passcode configured, unlock gracefully.
            isAppLocked = false
            lockErrorMessage = nil
            return
        }

        isAuthenticating = true
        lockErrorMessage = nil

        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "验证身份以解锁阅匣") { success, error in
            Task { @MainActor in
                isAuthenticating = false
                if success {
                    isAppLocked = false
                    lockErrorMessage = nil
                } else if let error {
                    lockErrorMessage = error.localizedDescription
                }
            }
        }
    }
}

@MainActor
private final class AppLockWindowManager {
    static let shared = AppLockWindowManager()

    private var lockWindow: UIWindow?
    private var hostingController: UIHostingController<AnyView>?

    private init() {}

    @discardableResult
    func update<Content: View>(
        isLocked: Bool,
        interfaceStyle: UIUserInterfaceStyle,
        @ViewBuilder content: () -> Content
    ) -> Bool {
        if isLocked {
            return show(interfaceStyle: interfaceStyle, content: AnyView(content()))
        } else {
            hide()
            return false
        }
    }

    private func show(interfaceStyle: UIUserInterfaceStyle, content: AnyView) -> Bool {
        if let existing = lockWindow, let host = hostingController {
            host.rootView = content
            existing.overrideUserInterfaceStyle = interfaceStyle
            existing.isUserInteractionEnabled = true
            existing.alpha = 1
            existing.isHidden = false
            return true
        }

        guard let scene = activeWindowScene() else { return false }

        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear

        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 101
        window.backgroundColor = .clear
        window.overrideUserInterfaceStyle = interfaceStyle
        window.rootViewController = host
        window.alpha = 1
        window.isHidden = false
        window.makeKeyAndVisible()

        lockWindow = window
        hostingController = host
        return true
    }

    private func hide() {
        guard let window = lockWindow else { return }
        lockWindow = nil
        hostingController = nil
        window.isUserInteractionEnabled = false

        UIView.animate(withDuration: 0.2, animations: {
            window.alpha = 0
        }, completion: { _ in
            window.isHidden = true
            window.rootViewController = nil
        })
    }

    private func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
    }
}
