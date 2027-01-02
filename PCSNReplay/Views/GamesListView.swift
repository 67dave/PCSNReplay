import PhotosUI
import SwiftUI

struct GamesListView: View {
    @EnvironmentObject var store: AppStore
    @State private var navPath = NavigationPath()
    @State private var quickVideoItems: [PhotosPickerItem] = []
    @State private var isCreatingFromVideo = false
    @State private var stagedImportItems: [StagedImportItem] = []
    @State private var stagedSkippedDuplicates: [String] = []
    @State private var showingImportReview = false
    @State private var showingNewGame = false
    @State private var showingSettings = false
    @State private var exportedZipURLs: [URL] = []
    @State private var isExportingZip = false
    @State private var exportError: String?
    @State private var importBanner: String?

    private var analyzedCount: Int {
        store.clips.filter { $0.analysis != nil }.count
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            ZStack {
                PCSNStudioBackground()

                ScrollView {
                    VStack(spacing: 16) {
                        NetworkSwitcherBar(selected: $store.activeNetwork)

                        PCSNHeroMasthead(
                            gameCount: store.games.count,
                            clipCount: store.clips.count,
                            readyCount: analyzedCount
                        )

                        if store.hasBNSNConnection {
                            SyncWorkflowModeBar(mode: $store.syncWorkflowMode)
                        }

                        // Quick Action Strip (1-Tap New Game from Video + Export All Recordings ZIP)
                        HStack(spacing: 10) {
                            PhotosPicker(
                                selection: $quickVideoItems,
                                maxSelectionCount: 20,
                                matching: .videos,
                                photoLibrary: .shared()
                            ) {
                                HStack(spacing: 6) {
                                    if isCreatingFromVideo {
                                        ProgressView().tint(PCSNTheme.navy)
                                    } else {
                                        Image(systemName: "video.badge.plus")
                                    }
                                    Text(isCreatingFromVideo ? "Scanning…" : "Import Replays")
                                        .font(.subheadline.bold())
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(PCSNTheme.limeGlowGradient)
                                .foregroundStyle(PCSNTheme.navy)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .shadow(color: PCSNTheme.lime.opacity(0.28), radius: 8, y: 3)
                            }
                            .disabled(isCreatingFromVideo)
                            .contextMenu {
                                Button {
                                    showingNewGame = true
                                } label: {
                                    Label("Manual Game Setup…", systemImage: "slider.horizontal.3")
                                }
                            }

                            Menu {
                                Button {
                                    exportAll(includeArtifacts: false)
                                } label: {
                                    Label("Recordings Only (.zip)", systemImage: "film.stack")
                                }
                                Button {
                                    exportAll(includeArtifacts: true)
                                } label: {
                                    Label("Recordings + Sheets & Reports (.zip)", systemImage: "doc.zipper")
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    if isExportingZip {
                                        ProgressView().tint(PCSNTheme.white)
                                    } else {
                                        Image(systemName: "archivebox.fill")
                                    }
                                    Text(isExportingZip ? "Zipping…" : "Export ZIP")
                                        .font(.subheadline.bold())
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(PCSNTheme.panelElevated)
                                .foregroundStyle(PCSNTheme.white)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(PCSNTheme.ice.opacity(0.25), lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .disabled(store.clips.isEmpty || isExportingZip)
                        }

                        if let queueMsg = store.batchQueueStatus {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    ProgressView().tint(PCSNTheme.lime)
                                    Text(queueMsg)
                                        .font(.caption.bold())
                                        .foregroundStyle(PCSNTheme.lime)
                                    Spacer()
                                    if let pct = store.batchQueueProgress {
                                        Text("\(Int((pct * 100).rounded()))%")
                                            .font(.caption.bold().monospacedDigit())
                                            .foregroundStyle(PCSNTheme.white)
                                    }
                                }
                                if let pct = store.batchQueueProgress {
                                    ProgressView(value: pct)
                                        .tint(PCSNTheme.lime)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .pcsnCard(borderColor: PCSNTheme.lime.opacity(0.55))
                        }

                        if let importBanner {
                            Label(importBanner, systemImage: "checkmark.circle.fill")
                                .font(.caption.bold())
                                .foregroundStyle(PCSNTheme.lime)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .pcsnCard(borderColor: PCSNTheme.lime.opacity(0.45))
                        }

                        if let exportError {
                            Label(exportError, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(PCSNTheme.gold)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .pcsnCard(borderColor: PCSNTheme.gold.opacity(0.4))
                        }

                        if store.games.isEmpty {
                            emptyStateCard
                        } else {
                            let activeGames = store.games.filter { $0.isHistorical != true }
                            let historicalGames = store.games.filter { $0.isHistorical == true }

                            if !activeGames.isEmpty {
                                BroadcastSectionHeader(
                                    title: "Broadcast Matches",
                                    trailingText: "\(activeGames.count) live"
                                )
                                .padding(.top, 4)

                                LazyVStack(spacing: 12) {
                                    ForEach(activeGames) { game in
                                        NavigationLink(value: game.id) {
                                            GameCardRow(
                                                game: game,
                                                clipCount: store.clips(for: game.id).count
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            Button(role: .destructive) {
                                                store.deleteGame(game)
                                            } label: {
                                                Label("Delete Game", systemImage: "trash")
                                            }
                                        }
                                    }
                                }
                            }

                            if !historicalGames.isEmpty {
                                BroadcastSectionHeader(
                                    title: "Historical / Old Games",
                                    trailingText: "\(historicalGames.count) archived"
                                )
                                .padding(.top, 8)

                                LazyVStack(spacing: 12) {
                                    ForEach(historicalGames) { game in
                                        NavigationLink(value: game.id) {
                                            GameCardRow(
                                                game: game,
                                                clipCount: store.clips(for: game.id).count
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            Button(role: .destructive) {
                                                store.deleteGame(game)
                                            } label: {
                                                Label("Delete Game", systemImage: "trash")
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Text(PCSNTheme.trademarkLine)
                            .font(.system(size: 10))
                            .foregroundStyle(PCSNTheme.ice.opacity(0.5))
                            .multilineTextAlignment(.center)
                            .padding(.top, 8)
                            .padding(.bottom, 16)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    PCSNLogoMark(compact: true)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 8) {
                        Button {
                            showingNewGame = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.subheadline.bold())
                                .foregroundStyle(PCSNTheme.lime)
                                .padding(7)
                                .background(PCSNTheme.panel)
                                .clipShape(Circle())
                        }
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
            }
            .onChange(of: quickVideoItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                let items = newItems
                quickVideoItems = []
                isCreatingFromVideo = true
                importBanner = nil
                exportError = nil
                Task {
                    let result = await store.stageVideosForReview(from: items)
                    isCreatingFromVideo = false
                    if result.staged.isEmpty {
                        if !result.skippedDuplicates.isEmpty {
                            exportError = "Skipped \(result.skippedDuplicates.count) duplicate recording(s): \(result.skippedDuplicates.joined(separator: ", "))."
                        }
                    } else {
                        stagedImportItems = result.staged
                        stagedSkippedDuplicates = result.skippedDuplicates
                        showingImportReview = true
                    }
                }
            }
            .sheet(isPresented: $showingImportReview) {
                ImportReviewSheet(
                    items: $stagedImportItems,
                    skippedDuplicates: stagedSkippedDuplicates,
                    onConfirm: { chosen in
                        let allStaged = stagedImportItems
                        stagedImportItems = []
                        isCreatingFromVideo = true
                        Task {
                            let res = await store.commitStagedImports(chosen, allStaged: allStaged)
                            isCreatingFromVideo = false
                            if res.touchedGameIDs.count == 1, let onlyID = res.touchedGameIDs.first {
                                navPath.append(onlyID)
                            } else if res.touchedGameIDs.count > 1 {
                                let names = res.touchedGameIDs.compactMap { store.game(for: $0)?.title }.joined(separator: ", ")
                                importBanner = "Filed \(res.addedCount) clips into \(res.touchedGameIDs.count) games: \(names)"
                            }
                        }
                    },
                    onCancel: {
                        store.cleanupStagedImports(stagedImportItems)
                        stagedImportItems = []
                    }
                )
            }
            .navigationDestination(for: UUID.self) { gameID in
                GameDetailView(gameID: gameID)
            }
            .sheet(isPresented: $showingNewGame) {
                NewGameSheet()
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .sheet(isPresented: Binding(
                get: { !exportedZipURLs.isEmpty },
                set: { if !$0 { exportedZipURLs = [] } }
            )) {
                if !exportedZipURLs.isEmpty {
                    ActivityShareSheet(items: exportedZipURLs)
                }
            }
        }
    }

    private func exportAll(includeArtifacts: Bool) {
        exportError = nil
        isExportingZip = true
        Task {
            do {
                let urls = try await store.exportAllRecordingsZip(includeArtifacts: includeArtifacts)
                exportedZipURLs = urls
            } catch {
                exportError = error.localizedDescription
            }
            isExportingZip = false
        }
    }

    private var emptyStateCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "video.badge.waveform.fill")
                .font(.system(size: 40))
                .foregroundStyle(PCSNTheme.lime)

            Text("Ready for Kickoff")
                .font(.headline.bold())
                .foregroundStyle(PCSNTheme.white)

            Text("Tap New Game, drop in your screen recordings, and let PCSN Replay auto-detect players, ball colors, strikes, chimes, map peeks, and highlights.")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(PCSNTheme.ice.opacity(0.85))

            Button {
                store.loadSample2v2Game()
            } label: {
                Label("Load Sample 2v2 Match", systemImage: "sparkles")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(PCSNTheme.gold.opacity(0.18))
                    .foregroundStyle(PCSNTheme.gold)
                    .overlay(Capsule().stroke(PCSNTheme.gold.opacity(0.45), lineWidth: 1))
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .pcsnCard()
    }
}

private struct GameCardRow: View {
    let game: CroquetGame
    let clipCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(game.title)
                        .font(.headline.bold())
                        .foregroundStyle(PCSNTheme.white)
                        .lineLimit(2)
                    Text("\(game.format.rawValue.uppercased()) · \(game.courseName.uppercased())")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.8))
                }
                Spacer()
                Text(game.status.rawValue.uppercased())
                    .font(.system(size: 9.5, weight: .black))
                    .tracking(0.8)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(game.status == .ongoing ? PCSNTheme.lime.opacity(0.18) : PCSNTheme.ice.opacity(0.15))
                    .foregroundStyle(game.status == .ongoing ? PCSNTheme.lime : PCSNTheme.ice)
                    .clipShape(Capsule())
            }

            // Glossy 3D ball chips in official turn order (or auto-detect placeholder)
            if game.orderedPlayers.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.caption2)
                        .foregroundStyle(PCSNTheme.lime)
                    Text("Players & ball colors auto-detect from clip")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PCSNTheme.ice.opacity(0.85))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(PCSNTheme.navyDeep.opacity(0.75))
                .overlay(Capsule().stroke(PCSNTheme.lime.opacity(0.28), lineWidth: 1))
                .clipShape(Capsule())
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(game.orderedPlayers) { p in
                            HStack(spacing: 6) {
                                CroquetBallSphere(color: p.ballColor, size: 12, isPoison: p.isPoison)
                                Text(p.playerName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(p.isEliminated ? PCSNTheme.ice.opacity(0.45) : PCSNTheme.white)
                                    .strikethrough(p.isEliminated)
                                Text(p.statusBadgeText)
                                    .font(.system(size: 10, weight: .black))
                                    .foregroundStyle(p.isPoison ? PCSNTheme.gold : PCSNTheme.lime)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(PCSNTheme.navyDeep.opacity(0.75))
                            .overlay(
                                Capsule().stroke(
                                    p.isPoison ? PCSNTheme.gold.opacity(0.45) : PCSNTheme.ice.opacity(0.15),
                                    lineWidth: 1
                                )
                            )
                            .clipShape(Capsule())
                        }
                    }
                }
            }

            HStack {
                Label("\(clipCount) replay\(clipCount == 1 ? "" : "s")", systemImage: "film.stack")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PCSNTheme.ice)
                Spacer()
                if let turn = game.currentTurnColor, let p = game.player(for: turn) {
                    HStack(spacing: 5) {
                        Text("UP NEXT:")
                            .font(.system(size: 9.5, weight: .black))
                            .foregroundStyle(PCSNTheme.ice.opacity(0.75))
                        Text(p.playerName)
                            .font(.caption.bold())
                            .foregroundStyle(PCSNTheme.gold)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(PCSNTheme.lime.opacity(0.8))
            }
        }
        .padding(.leading, 6)
        .pcsnCard(accentStripe: game.status == .ongoing ? PCSNTheme.lime : PCSNTheme.ice.opacity(0.35))
    }
}
