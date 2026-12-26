import PhotosUI
import SwiftUI

struct GameDetailView: View {
    @EnvironmentObject var store: AppStore
    let gameID: UUID

    @State private var selectedVideoItems: [PhotosPickerItem] = []
    @State private var isImporting = false
    @State private var isExportingZip = false
    @State private var exportedZipURL: URL?
    @State private var exportError: String?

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
                await store.importVideos(from: itemsToImport, into: gameID)
                isImporting = false
            }
        }
        .sheet(isPresented: Binding(
            get: { exportedZipURL != nil },
            set: { if !$0 { exportedZipURL = nil } }
        )) {
            if let url = exportedZipURL {
                ActivityShareSheet(items: [url])
            }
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

            Text("Tip: Open the overhead map for 1 sec at the start of a clip so the phone auto-captures it. Use Zip Clips anytime to package every recording into one .zip.")
                .font(.caption2)
                .foregroundStyle(PCSNTheme.ice.opacity(0.78))
        }
    }

    private func exportGameZip(includeArtifacts: Bool) {
        exportError = nil
        isExportingZip = true
        Task {
            do {
                let url = try await store.exportGameZip(gameID: gameID, includeArtifacts: includeArtifacts)
                exportedZipURL = url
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
                            progressText: store.progressByClip[clip.id]
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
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
}

private struct ReplayClipRow: View {
    let clip: ReplayClip
    let progressText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(clip.label)
                    .font(.headline.bold())
                    .foregroundStyle(PCSNTheme.white)
                Spacer()
                statusBadge
            }

            if let progressText {
                HStack(spacing: 8) {
                    ProgressView().tint(PCSNTheme.lime)
                    Text(progressText)
                        .font(.caption.bold())
                        .foregroundStyle(PCSNTheme.lime)
                }
            } else if let err = clip.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(PCSNTheme.danger)
                    .lineLimit(2)
            } else if let summary = clip.analysis?.summary {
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
