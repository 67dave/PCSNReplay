import SwiftUI

@main
struct PCSNReplayApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            ZStack {
                if store.isLoaded {
                    if store.activeNetwork == .pcsn {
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
                        .tint(PCSNTheme.lime)
                        .transition(.opacity)
                    } else {
                        BNSNHubView()
                            .tint(PCSNTheme.gold)
                            .transition(.opacity)
                    }
                } else {
                    PCSNLoadingSplashView()
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.25), value: store.isLoaded)
            .animation(.easeInOut(duration: 0.2), value: store.activeNetwork)
            .environmentObject(store)
            .preferredColorScheme(.dark)
        }
    }
}

/// Instant branded PCSN Studio splash screen shown while local game data loads off the main thread.
private struct PCSNLoadingSplashView: View {
    @State private var glowPulse = false

    var body: some View {
        ZStack {
            PCSNStudioBackground()

            VStack(spacing: 20) {
                PCSNLogoMark(compact: false)
                    .scaleEffect(glowPulse ? 1.04 : 0.98)
                    .shadow(color: PCSNTheme.lime.opacity(glowPulse ? 0.45 : 0.18), radius: 18)

                AppVersionPill(accent: PCSNTheme.lime)

                VStack(spacing: 8) {
                    ProgressView()
                        .tint(PCSNTheme.lime)
                        .scaleEffect(1.1)
                    Text("INITIALIZING STUDIO…")
                        .font(.system(size: 11, weight: .black))
                        .tracking(1.6)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.85))
                }
                .padding(.top, 8)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                glowPulse = true
            }
        }
    }
}
