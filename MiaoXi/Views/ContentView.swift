import SwiftUI

struct ContentView: View {
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            ParseView(onOpenLoginTab: { selectedTab = 2 })
                .tabItem {
                    Label("解析", systemImage: "sparkles")
                }
                .tag(0)

            LibraryView()
                .tabItem {
                    Label("媒体库", systemImage: "film.stack")
                }
                .tag(1)

            SettingsView()
                .tabItem {
                    Label("账号与关于", systemImage: "person.crop.circle")
                }
                .tag(2)
        }
        .tint(Theme.accent)
    }
}
