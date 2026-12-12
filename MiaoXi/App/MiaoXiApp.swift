import SwiftUI

@main
struct MiaoXiApp: App {
    @StateObject private var libraryStore = LibraryStore.shared
    @StateObject private var downloadManager = DownloadManager.shared
    @StateObject private var accountStore = AccountStore.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(libraryStore)
                .environmentObject(downloadManager)
                .environmentObject(accountStore)
                .tint(Theme.accent)
        }
    }
}
