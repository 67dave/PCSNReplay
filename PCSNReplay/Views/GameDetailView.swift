import PhotosUI
import SwiftUI

struct GameDetailView: View {
    @EnvironmentObject var store: AppStore
    let gameID: UUID

    @State private var selectedVideoItems: [PhotosPickerItem] = []
    @State private var isImporting = false
    @State private var isExportingZip = false
    @State private var isSyncingCloud = false
    @State private var exportedZipURLs: [URL] = []
    @State private var exportError: String?
    @State private var showingEditGame = false
    @State private var statusToast: String?
    @State private var previewingClip: ReplayClip?

    private var otherGames: [CroquetGame] {
        store.games.filter { $0.id != gameID }
    }

    private var game: CroquetGame? {
        store.game(for: gameID)
    }

    private var gameClips: [ReplayClip] {
        store.clips(for: gameID)
    }

    var body: some View {
        ZStack {
            PCSNStudioBackground()

            if let game {
                ScrollView {
                    VStack(spacing: 16) {
                        gameStateCard(game)
                        importAndExportBar(game)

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

                        if let statusToast {
                            Label(statusToast, systemImage: "checkmark.circle.fill")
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
                                .pcsnCard(borderColor: PCSNTheme.gold.opacity(0.45))
                        }

                        replaysSection
                    }
                    .padding(16)
                }
                .navigationTitle(game.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showingEditGame = true
                        } label: {
                            Label("Edit", systemImage: "pencil")
                                .font(.subheadline.bold())
                                .foregroundStyle(PCSNTheme.lime)
                        }
                    }
                }
                .sheet(isPresented: $showingEditGame) {
                    NewGameSheet(editingGame: game)
                }
            } else {
                Text("Game not found")
                    .foregroundStyle(PCSNTheme.ice)
            }
        }
        .onChange(of: selectedVideoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let itemsToImport = newItems
            selectedVideoItems = []
            isImporting = true
            Task {
                exportError = nil
                let result = await store.importVideos(from: itemsToImport, into: gameID)
                if !result.skippedDuplicateLabels.isEmpty {
                    let uniqueLabels = Array(NSOrderedSet(array: result.skippedDuplicateLabels)) as? [String] ?? result.skippedDuplicateLabels
                    let count = result.skippedDuplicateLabels.count
                    let noun = count == 1 ? "duplicate recording" : "duplicate recordings"
                    exportError = "Skipped \(count) \(noun) — already in this game as \(uniqueLabels.joined(separator: ", "))."
                }
                isImporting = false
            }
        }
        .sheet(isPresented: Binding(
            get: { !exportedZipURLs.isEmpty },
            set: { if !$0 { exportedZipURLs = [] } }
        )) {
            if !exportedZipURLs.isEmpty {
                ActivityShareSheet(items: exportedZipURLs)
            }
        }
        .sheet(item: $previewingClip) { clip in
            ClipVideoPreviewSheet(url: store.videoURL(for: clip), title: clip.label)
        }
    }

    private func gameStateCard(_ game: CroquetGame) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(game.format.rawValue.uppercased()) · \(game.courseName.uppercased())")
                        .font(.system(size: 10.5, weight: .black))
                        .tracking(1.1)
                        .foregroundStyle(PCSNTheme.lime)
                    if let turn = game.currentTurnColor, let p = game.player(for: turn) {
                        HStack(spacing: 6) {
                            Text("NEXT UP:")
                                .font(.caption2.bold())
                                .foregroundStyle(PCSNTheme.ice)
                            CroquetBallSphere(color: turn, size: 11, isPoison: p.isPoison)
                            Text(p.playerName)
                                .font(.subheadline.bold())
                                .foregroundStyle(PCSNTheme.gold)
                        }
                    }
                }
                Spacer()
                    if game.players.count == 2 {
                        Button {
                            store.swapTwoPlayersBallColors(in: gameID)
                            showToast("Swapped ball colors & updated clip logs")
                        } label: {
                            Label("Swap Balls", systemImage: "arrow.left.arrow.right")
                                .font(.caption2.bold())
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(PCSNTheme.gold.opacity(0.18))
                                .foregroundStyle(PCSNTheme.gold)
                                .overlay(Capsule().stroke(PCSNTheme.gold.opacity(0.45), lineWidth: 1))
                                .clipShape(Capsule())
                        }
                    }

                    Menu {
                        Button("Mark Ongoing") {
                            var copy = game; copy.status = .ongoing; store.updateGame(copy)
                        }
                        Button("Mark Finished") {
                            var copy = game; copy.status = .finished; store.updateGame(copy)
                        }
                    } label: {
                    Text(game.status.rawValue.uppercased())
                        .font(.system(size: 10, weight: .black))
                        .tracking(0.8)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(PCSNTheme.panelElevated)
                        .foregroundStyle(PCSNTheme.white)
                        .overlay(Capsule().stroke(PCSNTheme.ice.opacity(0.25), lineWidth: 1))
                        .clipShape(Capsule())
                }
            }

            Divider().overlay(PCSNTheme.ice.opacity(0.18))

            if game.orderedPlayers.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.subheadline)
                        .foregroundStyle(PCSNTheme.lime)
                    Text("Players, ball colors & course will auto-detect when you analyze a clip — or tap Edit to set manually.")
                        .font(.caption)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.85))
                }
                .padding(.vertical, 4)
            } else {
                ForEach(game.orderedPlayers) { p in
                    HStack(spacing: 10) {
                        CroquetBallSphere(color: p.ballColor, size: 18, isPoison: p.isPoison)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(p.playerName)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(p.isEliminated ? PCSNTheme.ice.opacity(0.45) : PCSNTheme.white)
                                    .strikethrough(p.isEliminated)
                                if let team = p.teamName {
                                    Text(team.uppercased())
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(PCSNTheme.navyDeep)
                                        .foregroundStyle(PCSNTheme.ice)
                                        .clipShape(Capsule())
                                }
                            }
                            if !p.lastKnownPosition.isEmpty {
                                Text(p.lastKnownPosition)
                                    .font(.caption2)
                                    .foregroundStyle(PCSNTheme.ice.opacity(0.8))
                            }
                        }

                        Spacer()

                        Text(p.statusBadgeText)
                            .font(.system(size: 11, weight: .black))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(p.isPoison ? PCSNTheme.gold.opacity(0.22) : PCSNTheme.lime.opacity(0.15))
                            .foregroundStyle(p.isPoison ? PCSNTheme.gold : PCSNTheme.lime)
                            .overlay(
                                Capsule().stroke(
                                    p.isPoison ? PCSNTheme.gold.opacity(0.5) : PCSNTheme.lime.opacity(0.35),
                                    lineWidth: 1
                                )
                            )
                            .clipShape(Capsule())
                    }
                }
            }

            if !game.missingTurnsNote.isEmpty {
                Label(game.missingTurnsNote, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(PCSNTheme.gold)
                    .padding(.top, 4)
            }
        }
        .pcsnCard(borderColor: PCSNTheme.lime.opacity(0.32))
    }

    private func importAndExportBar(_ game: CroquetGame) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PhotosPicker(
                    selection: $selectedVideoItems,
                    maxSelectionCount: 5,
                    matching: .videos,
                    photoLibrary: .shared()
                ) {
                    HStack(spacing: 6) {
                        if isImporting {
                            ProgressView().tint(PCSNTheme.navy)
                        } else {
                            Image(systemName: "plus.rectangle.on.folder.fill")
                        }
                        Text(isImporting ? "Processing…" : "Add Replays")
                            .font(.subheadline.bold())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(PCSNTheme.limeGlowGradient)
                    .foregroundStyle(PCSNTheme.navy)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: PCSNTheme.lime.opacity(0.25), radius: 8, y: 3)
                }
                .disabled(isImporting)

                Menu {
                    Button {
                        exportGameZip(includeArtifacts: false)
                    } label: {
                        Label("All Recordings Only (.zip)", systemImage: "film.stack")
                    }
                    Button {
                        exportGameZip(includeArtifacts: true)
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
                        Text(isExportingZip ? "Zipping…" : "Zip Clips")
                            .font(.subheadline.bold())
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .background(PCSNTheme.panelElevated)
                    .foregroundStyle(PCSNTheme.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(PCSNTheme.ice.opacity(0.28), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .disabled(gameClips.isEmpty || isExportingZip)
            }

            if store.hasBNSNConnection {
                SyncWorkflowModeBar(mode: $store.syncWorkflowMode)

                let unsyncedCount = gameClips.filter { !$0.isSyncedToCloud }.count
                HStack(spacing: 8) {
                    Button {
                        syncToCloud(forceAll: false)
                    } label: {
                        HStack(spacing: 8) {
                            if isSyncingCloud {
                                ProgressView().tint(PCSNTheme.lime)
                            } else {
                                Image(systemName: unsyncedCount == 0 && !gameClips.isEmpty ? "checkmark.icloud.fill" : "icloud.and.arrow.up.fill")
                                    .foregroundStyle(PCSNTheme.lime)
                            }
                            Text(syncBarTitle(game: game, unsyncedCount: unsyncedCount))
                                .font(.subheadline.bold())
                                .foregroundStyle(PCSNTheme.white)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(PCSNTheme.panel)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(PCSNTheme.lime.opacity(0.35), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .disabled(isSyncingCloud)
                    .contextMenu {
                        Button {
                            syncToCloud(forceAll: true)
                        } label: {
                            Label("Force Re-Sync All Clips", systemImage: "arrow.clockwise.icloud")
                        }
                    }
                }
            }

            Text("Tip: Open the overhead map for 1 sec at the start of a clip so the phone auto-captures it. Use Zip Clips anytime to package every recording into one .zip.")
                .font(.caption2)
                .foregroundStyle(PCSNTheme.ice.opacity(0.78))
        }
    }

    private func syncBarTitle(game: CroquetGame, unsyncedCount: Int) -> String {
        if isSyncingCloud { return "Syncing to bnsn.online…" }
        if !gameClips.isEmpty && unsyncedCount == 0 {
            return game.serverGameID.map { "All Synced · Game #\($0)" } ?? "All Clips Synced"
        }
        if unsyncedCount > 0 {
            return "Sync \(unsyncedCount) New Clip\(unsyncedCount == 1 ? "" : "s") to bnsn.online"
        }
        return game.serverGameID.map { "Sync to bnsn.online (Game #\($0))" } ?? "Sync Game to bnsn.online"
    }

    private func syncToCloud(forceAll: Bool) {
        exportError = nil
        isSyncingCloud = true
        Task {
            do {
                let msg = try await store.syncGameToBNSN(gameID: gameID, includeRawVideos: true, forceAll: forceAll)
                showToast(msg)
            } catch {
                exportError = error.localizedDescription
            }
            isSyncingCloud = false
        }
    }

    private func syncSingleClip(_ clip: ReplayClip) {
        exportError = nil
        Task {
            do {
                let msg = try await store.syncSingleClipToBNSN(clipID: clip.id, includeRawVideo: true)
                showToast(msg)
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    private func exportGameZip(includeArtifacts: Bool) {
        exportError = nil
        isExportingZip = true
        Task {
            do {
                let urls = try await store.exportGameZip(gameID: gameID, includeArtifacts: includeArtifacts)
                exportedZipURLs = urls
            } catch {
                exportError = error.localizedDescription
            }
            isExportingZip = false
        }
    }

    private var replaysSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            BroadcastSectionHeader(title: "Replay Clips", trailingText: "\(gameClips.count) total")

            if gameClips.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "video.badge.plus")
                        .font(.title2)
                        .foregroundStyle(PCSNTheme.lime.opacity(0.8))
                    Text("No replays imported for this match yet.")
                        .font(.subheadline)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.85))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .pcsnCard()
            } else {
                ForEach(gameClips) { clip in
                    NavigationLink {
                        ReplayDetailView(clipID: clip.id)
                    } label: {
                        ReplayClipRow(
                            clip: clip,
                            progressText: store.progressByClip[clip.id],
                            uploadProgress: store.uploadProgressByClip[clip.id],
                            isSyncing: store.syncingClipIDs.contains(clip.id),
                            canSyncToCloud: store.hasBNSNConnection,
                            otherGames: otherGames,
                            onSyncClip: {
                                syncSingleClip(clip)
                            },
                            onPlayClip: {
                                previewingClip = clip
                            },
                            onRetryProcess: {
                                Task { await store.processClipOnDevice(clipID: clip.id) }
                            },
                            onMoveToGame: { target in
                                store.moveClip(clip.id, to: target.id)
                                showToast("Moved \(clip.label) to \(target.title)")
                            },
                            onMoveToNewGame: {
                                let created = store.createGameAndMoveClip(clip.id)
                                showToast("Moved \(clip.label) to \(created.title)")
                            },
                            onDelete: {
                                store.deleteClip(clip)
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Menu {
                            ForEach(otherGames) { target in
                                Button {
                                    store.moveClip(clip.id, to: target.id)
                                    showToast("Moved \(clip.label) to \(target.title)")
                                } label: {
                                    Label(target.title, systemImage: "folder")
                                }
                            }
                            if !otherGames.isEmpty {
                                Divider()
                            }
                            Button {
                                let created = store.createGameAndMoveClip(clip.id)
                                showToast("Moved \(clip.label) to \(created.title)")
                            } label: {
                                Label("New Game (Auto-Detect)", systemImage: "plus.circle")
                            }
                        } label: {
                            Label("Move to Game", systemImage: "arrow.right.arrow.left")
                        }

                        Button(role: .destructive) {
                            store.deleteClip(clip)
                        } label: {
                            Label("Delete Replay", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private func showToast(_ text: String) {
        withAnimation { statusToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            withAnimation {
                if statusToast == text { statusToast = nil }
            }
        }
    }
}

private struct ReplayClipRow: View {
    let clip: ReplayClip
    let progressText: String?
    let uploadProgress: Double?
    let isSyncing: Bool
    let canSyncToCloud: Bool
    let otherGames: [CroquetGame]
    let onSyncClip: () -> Void
    let onPlayClip: () -> Void
    let onRetryProcess: () -> Void
    let onMoveToGame: (CroquetGame) -> Void
    let onMoveToNewGame: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(clip.label)
                    .font(.headline.bold())
                    .foregroundStyle(PCSNTheme.white)
                Button {
                    onPlayClip()
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(PCSNTheme.lime)
                }
                .buttonStyle(.plain)
                if canSyncToCloud {
                    if isSyncing {
                        ProgressView().scaleEffect(0.7).tint(PCSNTheme.lime)
                    } else if clip.isSyncedToCloud {
                        Label("SYNCED", systemImage: "checkmark.icloud.fill")
                            .font(.system(size: 9, weight: .black))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(PCSNTheme.lime.opacity(0.18))
                            .foregroundStyle(PCSNTheme.lime)
                            .overlay(Capsule().stroke(PCSNTheme.lime.opacity(0.45), lineWidth: 0.8))
                            .clipShape(Capsule())
                    } else {
                        Button {
                            onSyncClip()
                        } label: {
                            Label("NOT SYNCED", systemImage: "icloud.and.arrow.up")
                                .font(.system(size: 9, weight: .black))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(PCSNTheme.gold.opacity(0.22))
                                .foregroundStyle(PCSNTheme.gold)
                                .overlay(Capsule().stroke(PCSNTheme.gold.opacity(0.55), lineWidth: 0.8))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
                statusBadge

                Menu {
                    if canSyncToCloud {
                        Button {
                            onSyncClip()
                        } label: {
                            Label(clip.isSyncedToCloud ? "Re-Sync Replay" : "Sync Replay", systemImage: "icloud.and.arrow.up")
                        }
                        Divider()
                    }
                    Menu {
                        ForEach(otherGames) { target in
                            Button {
                                onMoveToGame(target)
                            } label: {
                                Label(target.title, systemImage: "folder")
                            }
                        }
                        if !otherGames.isEmpty {
                            Divider()
                        }
                        Button {
                            onMoveToNewGame()
                        } label: {
                            Label("New Game (Auto-Detect)", systemImage: "plus.circle")
                        }
                    } label: {
                        Label("Move to Game", systemImage: "arrow.right.arrow.left")
                    }

                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("Delete Replay", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.subheadline)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.85))
                        .padding(.leading, 2)
                }
            }

            if let progressText {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        ProgressView().tint(PCSNTheme.lime)
                        Text(progressText)
                            .font(.caption.bold())
                            .foregroundStyle(PCSNTheme.lime)
                    }
                    if let uploadProgress {
                        ProgressView(value: uploadProgress)
                            .tint(PCSNTheme.lime)
                    }
                }
            } else if let err = clip.errorMessage {
                HStack(spacing: 8) {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(PCSNTheme.danger)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        onRetryProcess()
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(PCSNTheme.danger.opacity(0.2))
                            .foregroundStyle(PCSNTheme.danger)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else if let summary = clip.analysis?.summary {
                if let note = clip.lookForNote, !note.isEmpty {
                    Label("Look for: \(note)", systemImage: "eye.fill")
                        .font(.caption2.bold())
                        .foregroundStyle(PCSNTheme.gold)
                        .lineLimit(2)
                }
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(PCSNTheme.ice)
                    .lineLimit(3)
            }

            if let a = clip.artifacts {
                HStack(spacing: 12) {
                    Label(String(format: "%.1fs", a.durationSeconds), systemImage: "clock")
                    Label("\(a.sounds.filter { $0.kind == .chime }.count) chimes", systemImage: "bell.fill")
                    if !a.mapImageNames.isEmpty {
                        Label("\(a.mapImageNames.count) map", systemImage: "map.fill")
                            .foregroundStyle(PCSNTheme.lime)
                    }
                    Spacer()
                    if let shots = clip.analysis?.shots {
                        let checks = shots.filter { $0.confidence == .check }.count
                        Text("\(shots.count) shots" + (checks > 0 ? " · \(checks) check" : ""))
                            .foregroundStyle(checks > 0 ? PCSNTheme.gold : PCSNTheme.lime)
                            .bold()
                    }
                }
                .font(.caption2)
                .foregroundStyle(PCSNTheme.ice.opacity(0.85))
            }
        }
        .padding(.leading, 6)
        .pcsnCard(accentStripe: clip.state == .complete ? PCSNTheme.lime : PCSNTheme.gold)
    }

    private var statusBadge: some View {
        let color: Color = {
            switch clip.state {
            case .complete: return PCSNTheme.lime
            case .videoReady: return PCSNTheme.gold
            case .failed: return PCSNTheme.danger
            default: return PCSNTheme.ice
            }
        }()
        return Text(clip.state.rawValue.uppercased())
            .font(.system(size: 9.5, weight: .black))
            .tracking(0.6)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
