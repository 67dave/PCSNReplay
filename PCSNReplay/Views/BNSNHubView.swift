import AVKit
import SafariServices
import SwiftUI

/// BNSN (Clash of Clans) Studio hub inside the iPhone app:
/// - Switch back to PCSN anytime from the top network bar
/// - One-tap in-app Replay Center upload (`https://replays.bnsn.online`)
/// - Browse & stream BNSN Replay Center videos (`GET /bnadmin/api/replays`)
/// - Browse & play saved BNSN Broadcasts (`GET /bnadmin/api/broadcasts?network=BNSN`)
struct BNSNHubView: View {
    @EnvironmentObject var store: AppStore
    @State private var showingSettings = false
    @State private var showingUploadSheet = false
    @State private var showingWebFallback = false
    @State private var downloadingReplayID: String?
    @State private var playingVideoURL: URL?
    @State private var playingTitle: String = ""
    @State private var shareVideoURL: URL?
    @State private var localError: String?

    private var analyzedCount: Int {
        store.bnsnClashReplays.filter { ($0.analysisState ?? "").lowercased() == "draft" }.count
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PCSNStudioBackground()

                ScrollView {
                    VStack(spacing: 16) {
                        NetworkSwitcherBar(selected: $store.activeNetwork)

                        bnsnHeroMasthead

                        // Quick Action Strip: Upload Replay + Refresh
                        HStack(spacing: 10) {
                            Button {
                                showingUploadSheet = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.up.circle.fill")
                                    Text("Upload BNSN Replay")
                                        .font(.subheadline.bold())
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(
                                    LinearGradient(
                                        colors: [PCSNTheme.gold, Color(red: 0.94, green: 0.56, blue: 0.14)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .foregroundStyle(PCSNTheme.navy)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .shadow(color: PCSNTheme.gold.opacity(0.28), radius: 8, y: 3)
                            }

                            Button {
                                Task { await store.refreshBNSNData() }
                            } label: {
                                HStack(spacing: 6) {
                                    if store.isLoadingBNSN {
                                        ProgressView().tint(PCSNTheme.white)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                    }
                                    Text("Refresh")
                                        .font(.subheadline.bold())
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(PCSNTheme.panelElevated)
                                .foregroundStyle(PCSNTheme.white)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(PCSNTheme.ice.opacity(0.25), lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .disabled(store.isLoadingBNSN || !store.hasBNSNConnection)
                        }

                        if let err = localError ?? store.bnsnError {
                            Label(err, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(PCSNTheme.gold)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .pcsnCard(borderColor: PCSNTheme.gold.opacity(0.45))
                        }

                        if let playingVideoURL {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("PLAYING · \(playingTitle)")
                                        .font(.caption.bold())
                                        .foregroundStyle(PCSNTheme.gold)
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        shareVideoURL = playingVideoURL
                                    } label: {
                                        Label("Share", systemImage: "square.and.arrow.up")
                                            .font(.caption.bold())
                                            .foregroundStyle(PCSNTheme.lime)
                                    }
                                }
                                VideoPlayer(player: AVPlayer(url: playingVideoURL))
                                    .frame(height: 300)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .pcsnCard(borderColor: PCSNTheme.gold.opacity(0.45))
                        }

                        if !store.hasBNSNConnection {
                            connectCard
                        } else {
                            // BNSN Replay Center list
                            BroadcastSectionHeader(
                                title: "BNSN Replay Center",
                                trailingText: "\(store.bnsnClashReplays.count) replays"
                            )

                            if store.bnsnClashReplays.isEmpty && !store.isLoadingBNSN {
                                Text("No BNSN replays found yet. Tap Upload BNSN Replay above to submit one.")
                                    .font(.caption)
                                    .foregroundStyle(PCSNTheme.ice.opacity(0.85))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .pcsnCard()
                            } else {
                                LazyVStack(spacing: 10) {
                                    ForEach(store.bnsnClashReplays.prefix(30)) { replay in
                                        clashReplayRow(replay)
                                    }
                                }
                            }

                            // BNSN Broadcasts list
                            if !store.bnsnBroadcasts.isEmpty {
                                BroadcastSectionHeader(
                                    title: "BNSN Broadcasts",
                                    trailingText: "\(store.bnsnBroadcasts.count) on bnsn.online"
                                )
                                .padding(.top, 8)

                                LazyVStack(spacing: 10) {
                                    ForEach(store.bnsnBroadcasts) { bc in
                                        NavigationLink {
                                            BNSNBroadcastDetailView(summary: bc)
                                        } label: {
                                            bnsnBroadcastCard(bc)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 20)
                }
                .refreshable {
                    await store.refreshBNSNData()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        Text("BNSN")
                            .font(.system(size: 20, weight: .black))
                            .italic()
                            .foregroundStyle(PCSNTheme.chromeGradient)
                        Text("STUDIO")
                            .font(.system(size: 9, weight: .heavy))
                            .tracking(1.4)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(PCSNTheme.gold)
                            .foregroundStyle(PCSNTheme.navy)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.subheadline.bold())
                            .foregroundStyle(PCSNTheme.ice)
                            .padding(7)
                            .background(PCSNTheme.panel)
                            .clipShape(Circle())
                    }
                }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showingUploadSheet) {
                BNSNUploadSheet()
            }
            .sheet(isPresented: $showingWebFallback) {
                InAppSafariSheet(url: URL(string: "https://replays.bnsn.online")!)
                    .ignoresSafeArea()
            }
            .sheet(isPresented: Binding(
                get: { shareVideoURL != nil },
                set: { if !$0 { shareVideoURL = nil } }
            )) {
                if let url = shareVideoURL {
                    ActivityShareSheet(items: [url])
                }
            }
            .task {
                if store.hasBNSNConnection && store.bnsnClashReplays.isEmpty && store.bnsnBroadcasts.isEmpty {
                    await store.refreshBNSNData()
                }
            }
        }
    }

    private var bnsnHeroMasthead: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("BNSN")
                            .font(.system(size: 30, weight: .black))
                            .italic()
                            .tracking(1.0)
                            .foregroundStyle(PCSNTheme.chromeGradient)
                        Text("STUDIO")
                            .font(.system(size: 11, weight: .heavy))
                            .tracking(1.6)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(PCSNTheme.gold)
                            .foregroundStyle(PCSNTheme.navy)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    Text("BASH NATION SPORTS NETWORK")
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(1.4)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.85))
                }
                Spacer()
                AppVersionPill(accent: PCSNTheme.gold)
            }

            ZStack(alignment: .leading) {
                Rectangle().fill(PCSNTheme.ice.opacity(0.14)).frame(height: 2)
                Rectangle().fill(PCSNTheme.gold).frame(width: 110, height: 2.5)
                    .shadow(color: PCSNTheme.gold.opacity(0.7), radius: 4)
            }

            HStack(spacing: 10) {
                statTile(value: "\(store.bnsnClashReplays.count)", label: "REPLAYS", accent: PCSNTheme.gold)
                statTile(value: "\(store.bnsnBroadcasts.count)", label: "BROADCASTS", accent: PCSNTheme.white)
                statTile(value: "\(analyzedCount)", label: "SCANNED", accent: PCSNTheme.lime)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [PCSNTheme.panelElevated, PCSNTheme.panel, PCSNTheme.navy],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(PCSNTheme.gold.opacity(0.45), lineWidth: 1.2)
        )
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }

    private func statTile(value: String, label: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 22, weight: .black, design: .rounded))
                .foregroundStyle(accent)
            Text(label)
                .font(.system(size: 9.5, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(PCSNTheme.ice.opacity(0.8))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(PCSNTheme.navyDeep.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func clashReplayRow(_ replay: BNSNClashReplay) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(replay.title)
                        .font(.subheadline.bold())
                        .foregroundStyle(PCSNTheme.white)
                        .lineLimit(2)
                    let meta = [replay.playerName, replay.clanName].compactMap { $0 }.joined(separator: " · ")
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.caption)
                            .foregroundStyle(PCSNTheme.ice)
                    }
                }
                Spacer()
                Text(replay.status.uppercased())
                    .font(.system(size: 9, weight: .black))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(PCSNTheme.gold.opacity(0.18))
                    .foregroundStyle(PCSNTheme.gold)
                    .clipShape(Capsule())
            }

            HStack(spacing: 10) {
                if !replay.formattedSize.isEmpty {
                    Text(replay.formattedSize)
                        .font(.caption2)
                        .foregroundStyle(PCSNTheme.ice)
                }
                if let analysis = replay.analysisState {
                    let isDraft = analysis.lowercased() == "draft"
                    Text(isDraft ? "SCAN: DRAFT" : "SCAN: \(analysis.uppercased())")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(isDraft ? PCSNTheme.lime : PCSNTheme.ice)
                }
                if replay.broadcastPermission != true {
                    Text("CHECK PERMISSION")
                        .font(.system(size: 9, weight: .black))
                        .foregroundStyle(PCSNTheme.danger)
                }
                Spacer()

                if downloadingReplayID == replay.id {
                    ProgressView().scaleEffect(0.8).tint(PCSNTheme.gold)
                } else {
                    Button {
                        Task { await playReplay(replay) }
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.caption2.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(PCSNTheme.gold)
                            .foregroundStyle(PCSNTheme.navy)
                            .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(.leading, 6)
        .pcsnCard(accentStripe: PCSNTheme.gold)
    }

    private func bnsnBroadcastCard(_ bc: BNSNBroadcastSummary) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(bc.title)
                    .font(.subheadline.bold())
                    .foregroundStyle(PCSNTheme.white)
                Text("#\(bc.id) · \(bc.kind.uppercased()) · \(bc.status.uppercased())")
                    .font(.caption2.bold())
                    .foregroundStyle(PCSNTheme.ice)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption2.bold())
                .foregroundStyle(PCSNTheme.gold)
        }
        .pcsnCard()
    }

    private var connectCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "key.icloud.fill")
                .font(.largeTitle)
                .foregroundStyle(PCSNTheme.gold)
            Text("Connect to bnsn.online in Settings to browse BNSN Replay Center videos and BNSN broadcasts.")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(PCSNTheme.ice)
            Button("Open Settings") { showingSettings = true }
                .font(.subheadline.bold())
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(PCSNTheme.gold)
                .foregroundStyle(PCSNTheme.navy)
                .clipShape(Capsule())
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .pcsnCard()
    }

    private func playReplay(_ replay: BNSNClashReplay) async {
        downloadingReplayID = replay.id
        localError = nil
        do {
            let url = try await store.downloadClashReplayVideo(replay)
            playingTitle = replay.title
            playingVideoURL = url
        } catch {
            localError = error.localizedDescription
        }
        downloadingReplayID = nil
    }
}

/// Native in-app Safari view for direct Replay Center uploads (`replays.bnsn.online`).
struct InAppSafariSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        vc.preferredBarTintColor = UIColor(PCSNTheme.navy)
        vc.preferredControlTintColor = UIColor(PCSNTheme.gold)
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
