import LocalAuthentication
import SwiftUI
import UIKit

@main
struct YueXiaApp: App {
    @Environment(\.scenePhase) private var scenePhase

    @State private var store: LibraryStore
    @State private var activeTarget: ReaderLaunchTarget?
    @State private var isAppLocked = false
    @State private var isAuthenticating = false
    @State private var hasCheckedInitialLock = false
    @State private var lockErrorMessage: String?
    @State private var readingSessionStart: Date?

    init() {
        let libraryStore = LibraryStore()
        _store = State(initialValue: libraryStore)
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
                                if let imported = await store.importURL(url) {
                                    activeTarget = ReaderLaunchTarget(bookId: imported.id)
                                } else if store.storageError == nil {
                                    store.storageError = "导入失败。请检查文件格式、内容和可用空间后重新打开。"
                                }
                            }
                        }
                }

                if isAppLocked {
                    lockOverlayView
                        .transition(.opacity)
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
                guard !hasCheckedInitialLock else { return }
                hasCheckedInitialLock = true
                if store.preferences.enableAppLock {
                    isAppLocked = true
                    authenticateIfNeeded()
                }
            }
            .onChange(of: store.preferences.appearanceMode) { _, newMode in
                applyWindowInterfaceStyle(newMode)
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .background:
                    flushReadingSession()
                    if store.preferences.enableAppLock {
                        isAppLocked = true
                        lockErrorMessage = nil
                    }
                case .inactive:
                    flushReadingSession()
                case .active:
                    applyWindowInterfaceStyle(store.preferences.appearanceMode)
                    syncReadingSessionTimer()
                    if isAppLocked && store.preferences.enableAppLock {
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

    @MainActor
    private func applyWindowInterfaceStyle(_ mode: AppAppearanceMode) {
        let style: UIUserInterfaceStyle
        switch mode {
        case .system: style = .unspecified
        case .light: style = .light
        case .dark: style = .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    private func syncReadingSessionTimer() {
        if activeTarget != nil && scenePhase == .active {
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
                    withAnimation(.easeOut(duration: 0.2)) {
                        isAppLocked = false
                    }
                    lockErrorMessage = nil
                } else if let error {
                    lockErrorMessage = error.localizedDescription
                }
            }
        }
    }
}
