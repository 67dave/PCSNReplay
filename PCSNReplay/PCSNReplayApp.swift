import SwiftUI

@main
struct PCSNReplayApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            GamesListView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(PCSNTheme.lime)
        }
    }
}
