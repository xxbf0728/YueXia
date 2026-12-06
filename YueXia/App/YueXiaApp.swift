import SwiftUI

@main
struct YueXiaApp: App {
    @State private var store = LibraryStore()
    @State private var activeTarget: ReaderLaunchTarget?

    var body: some Scene {
        WindowGroup {
            RootTabView(activeTarget: $activeTarget)
                .environment(store)
                .preferredColorScheme(store.preferences.appearanceMode.colorScheme)
                .onOpenURL { url in
                    Task {
                        if let imported = await store.importURL(url) {
                            activeTarget = ReaderLaunchTarget(bookId: imported.id)
                        }
                    }
                }
        }
    }
}
