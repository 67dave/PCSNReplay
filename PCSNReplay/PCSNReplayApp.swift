import SwiftUI

@main
struct PCSNReplayApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            TabView {
                GamesListView()
                    .tabItem {
                        Label("Games", systemImage: "sportscourt.fill")
                    }

                PCSNBroadcastsView()
                    .tabItem {
                        Label("PCSN Cloud", systemImage: "icloud.and.arrow.down.fill")
                    }
            }
            .environmentObject(store)
            .preferredColorScheme(.dark)
            .tint(PCSNTheme.lime)
        }
    }
}
