import AVKit
import SwiftUI

/// Browse and play saved PCSN videos & broadcasts directly from `bnsn.online` (Website v0.216).
struct PCSNBroadcastsView: View {
    @EnvironmentObject var store: AppStore
    @State private var showingSettings = false

    var body: some View {
        NavigationStack {
            ZStack {
                PCSNStudioBackground()

                ScrollView {
                    VStack(spacing: 16) {
                        headerBanner

                        if !store.hasBNSNConnection {
                            connectCard
                        } else if store.isLoadingBroadcasts && store.pcsnBroadcasts.isEmpty {
                            VStack(spacing: 10) {
                                ProgressView().tint(PCSNTheme.lime)
                                Text("Loading PCSN broadcasts from bnsn.online…")
                                    .font(.caption)
                                    .foregroundStyle(PCSNTheme.ice)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                            .pcsnCard()
                        } else {
                            if let err = store.cloudError {
                                Label(err, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(PCSNTheme.gold)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .pcsnCard(borderColor: PCSNTheme.gold.opacity(0.45))
                            }

                            if store.pcsnBroadcasts.isEmpty {
                                VStack(spacing: 10) {
                                    Image(systemName: "tv.and.mediabox")
                                        .font(.largeTitle)
                                        .foregroundStyle(PCSNTheme.ice.opacity(0.7))
                                    Text("No PCSN broadcasts found on bnsn.online yet.")
                                        .font(.subheadline)
                                        .foregroundStyle(PCSNTheme.ice)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 28)
                                .pcsnCard()
                            } else {
                                BroadcastSectionHeader(
                                    title: "PCSN Broadcasts",
                                    trailingText: "\(store.pcsnBroadcasts.count) on bnsn.online"
                                )

                                LazyVStack(spacing: 12) {
                                    ForEach(store.pcsnBroadcasts) { bc in
                                        NavigationLink {
                                            BNSNBroadcastDetailView(summary: bc)
                                        } label: {
                                            BNSNBroadcastRow(broadcast: bc)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            if !store.pcsnCloudGames.isEmpty {
                                BroadcastSectionHeader(
                                    title: "PCSN Cloud Games",
                                    trailingText: "\(store.pcsnCloudGames.count) synced"
                                )
                                .padding(.top, 8)

                                LazyVStack(spacing: 12) {
                                    ForEach(store.pcsnCloudGames) { cg in
                                        VStack(alignment: .leading, spacing: 6) {
                                            HStack {
                                                Text(cg.title)
                                                    .font(.headline.bold())
                                                    .foregroundStyle(PCSNTheme.white)
                                                Spacer()
                                                Text("GAME #\(cg.id)")
                                                    .font(.system(size: 10, weight: .black))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .background(PCSNTheme.lime.opacity(0.18))
                                                    .foregroundStyle(PCSNTheme.lime)
                                                    .clipShape(Capsule())
                                            }
                                            HStack(spacing: 10) {
                                                if let course = cg.course {
                                                    Text(course)
                                                }
                                                if let fmt = cg.format {
                                                    Text("· \(fmt)")
                                                }
                                                Text("· \(cg.replayCount) replay\(cg.replayCount == 1 ? "" : "s")")
                                            }
                                            .font(.caption)
                                            .foregroundStyle(PCSNTheme.ice)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .pcsnCard(accentStripe: PCSNTheme.gold)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .refreshable {
                    await store.refreshPCSNBroadcasts()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    PCSNLogoMark(compact: true)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 10) {
                        if store.hasBNSNConnection {
                            Button {
                                Task { await store.refreshPCSNBroadcasts() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(PCSNTheme.lime)
                            }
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
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .task {
                if store.hasBNSNConnection && store.pcsnBroadcasts.isEmpty {
                    await store.refreshPCSNBroadcasts()
                }
            }
        }
    }

    private var headerBanner: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("BNSN CLOUD · PCSN")
                    .font(.system(size: 11, weight: .black))
                    .tracking(1.3)
                    .foregroundStyle(PCSNTheme.lime)
                Text("Saved PCSN Videos & Broadcasts")
                    .font(.headline.bold())
                    .foregroundStyle(PCSNTheme.white)
                Text("Shared live with BNSN Studio on Mac via bnsn.online")
                    .font(.caption2)
                    .foregroundStyle(PCSNTheme.ice.opacity(0.8))
            }
            Spacer()
            Image(systemName: "icloud.fill")
                .font(.title2)
                .foregroundStyle(store.hasBNSNConnection ? PCSNTheme.lime : PCSNTheme.ice.opacity(0.45))
        }
        .pcsnCard(borderColor: PCSNTheme.lime.opacity(0.3))
    }

    private var connectCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "key.icloud.fill")
                .font(.system(size: 40))
                .foregroundStyle(PCSNTheme.gold)

            Text("Connect to bnsn.online")
                .font(.headline.bold())
                .foregroundStyle(PCSNTheme.white)

            Text("Enter your BNSN Studio App API Key in Settings to browse and play saved PCSN videos, read scripts, and send on-device scans to bnsn.online.")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(PCSNTheme.ice.opacity(0.85))

            Button {
                showingSettings = true
            } label: {
                Label("Open Settings", systemImage: "slider.horizontal.3")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(PCSNTheme.limeGlowGradient)
                    .foregroundStyle(PCSNTheme.navy)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .pcsnCard()
    }
}

private struct BNSNBroadcastRow: View {
    let broadcast: BNSNBroadcastSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(broadcast.title)
                        .font(.headline.bold())
                        .foregroundStyle(PCSNTheme.white)
                        .lineLimit(2)
                    Text("#\(broadcast.id) · \(broadcast.network) · \(broadcast.kind.uppercased())")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.8))
                }
                Spacer()
                Text(broadcast.status.uppercased())
                    .font(.system(size: 9.5, weight: .black))
                    .tracking(0.7)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(statusColor.opacity(0.2))
                    .foregroundStyle(statusColor)
                    .clipShape(Capsule())
            }

            HStack {
                if let planned = broadcast.plannedFor {
                    Label(planned, systemImage: "calendar")
                        .font(.caption2)
                        .foregroundStyle(PCSNTheme.ice)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(PCSNTheme.lime.opacity(0.8))
            }
        }
        .padding(.leading, 6)
        .pcsnCard(accentStripe: statusColor)
    }

    private var statusColor: Color {
        switch broadcast.status.lowercased() {
        case "aired", "final": return PCSNTheme.lime
        case "edit", "animation", "audio": return PCSNTheme.gold
        default: return PCSNTheme.ice
        }
    }
}

struct BNSNBroadcastDetailView: View {
    @EnvironmentObject var store: AppStore
    let summary: BNSNBroadcastSummary

    @State private var detail: BNSNBroadcastDetail?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var downloadingFileID: String?
    @State private var playingVideoURL: URL?
    @State private var shareFileURL: URL?
    @State private var copiedBanner: String?

    var body: some View {
        ZStack {
            PCSNStudioBackground()

            ScrollView {
                VStack(spacing: 16) {
                    if let copiedBanner {
                        Text(copiedBanner)
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(PCSNTheme.lime)
                            .foregroundStyle(PCSNTheme.navy)
                            .clipShape(Capsule())
                    }

                    if isLoading && detail == nil {
                        ProgressView("Loading broadcast…")
                            .tint(PCSNTheme.lime)
                            .foregroundStyle(PCSNTheme.ice)
                            .padding(.vertical, 40)
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(PCSNTheme.gold)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .pcsnCard(borderColor: PCSNTheme.gold.opacity(0.45))
                    }

                    if let playingVideoURL {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("NOW PLAYING")
                                    .font(.caption.bold())
                                    .tracking(1.1)
                                    .foregroundStyle(PCSNTheme.lime)
                                Spacer()
                                Button {
                                    shareFileURL = playingVideoURL
                                } label: {
                                    Label("Save / Share", systemImage: "square.and.arrow.up")
                                        .font(.caption.bold())
                                        .foregroundStyle(PCSNTheme.gold)
                                }
                            }
                            VideoPlayer(player: AVPlayer(url: playingVideoURL))
                                .frame(height: 360)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .pcsnCard(borderColor: PCSNTheme.lime.opacity(0.45))
                    }

                    if let detail {
                        // Saved Videos & Cloud Files
                        VStack(alignment: .leading, spacing: 10) {
                            BroadcastSectionHeader(title: "Saved Videos & Files", trailingText: "\(detail.files.count)")

                            if detail.files.isEmpty {
                                Text("No files attached to this broadcast yet.")
                                    .font(.caption)
                                    .foregroundStyle(PCSNTheme.ice.opacity(0.8))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .pcsnCard()
                            } else {
                                ForEach(detail.files) { file in
                                    fileRow(file)
                                }
                            }
                        }

                        // Script
                        if let script = detail.script, !script.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("SCRIPT")
                                        .font(.caption.bold())
                                        .tracking(1.1)
                                        .foregroundStyle(PCSNTheme.lime)
                                    Spacer()
                                    Button("Copy") {
                                        UIPasteboard.general.string = script
                                        copiedBanner = "Copied script"
                                    }
                                    .font(.caption.bold())
                                    .foregroundStyle(PCSNTheme.gold)
                                }
                                Text(script)
                                    .font(.subheadline)
                                    .foregroundStyle(PCSNTheme.white)
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .pcsnCard()
                        }

                        // Rundown
                        if !detail.rundown.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("RUNDOWN (\(detail.rundown.count))")
                                    .font(.caption.bold())
                                    .tracking(1.1)
                                    .foregroundStyle(PCSNTheme.gold)

                                ForEach(detail.rundown) { row in
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(row.section)
                                                .font(.caption.bold())
                                                .foregroundStyle(PCSNTheme.lime)
                                            if !row.host.isEmpty {
                                                Text("· \(row.host)")
                                                    .font(.caption2.bold())
                                                    .foregroundStyle(PCSNTheme.ice)
                                            }
                                        }
                                        Text(row.text)
                                            .font(.caption)
                                            .foregroundStyle(PCSNTheme.white)
                                    }
                                    Divider().overlay(PCSNTheme.ice.opacity(0.14))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .pcsnCard()
                        }

                        // Scans
                        if !detail.scans.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("ATTACHED SCANS (\(detail.scans.count))")
                                    .font(.caption.bold())
                                    .tracking(1.1)
                                    .foregroundStyle(PCSNTheme.ice)
                                ForEach(detail.scans) { scan in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(scan.note)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(PCSNTheme.white)
                                        Text("\(scan.files.count) files" + (scan.savedAt.map { " · \($0)" } ?? ""))
                                            .font(.caption2)
                                            .foregroundStyle(PCSNTheme.ice)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(PCSNTheme.navyDeep.opacity(0.65))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                            }
                            .pcsnCard()
                        }
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadDetail()
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL {
                ActivityShareSheet(items: [url])
            }
        }
    }

    private func fileRow(_ file: BNSNCloudFile) -> some View {
        HStack(spacing: 12) {
            Image(systemName: file.isVideo ? "play.rectangle.fill" : (file.isAudio ? "waveform" : "doc.fill"))
                .font(.title3)
                .foregroundStyle(file.isVideo ? PCSNTheme.lime : PCSNTheme.gold)

            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .font(.subheadline.bold())
                    .foregroundStyle(PCSNTheme.white)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if !file.formattedSize.isEmpty {
                        Text(file.formattedSize)
                    }
                    if let note = file.note {
                        Text("· \(note)")
                    }
                }
                .font(.caption2)
                .foregroundStyle(PCSNTheme.ice)
            }

            Spacer()

            if downloadingFileID == file.id {
                ProgressView().tint(PCSNTheme.lime)
            } else {
                Button(file.isVideo ? "Play" : "Share") {
                    Task { await openFile(file) }
                }
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(file.isVideo ? PCSNTheme.lime : PCSNTheme.panelElevated)
                .foregroundStyle(file.isVideo ? PCSNTheme.navy : PCSNTheme.white)
                .clipShape(Capsule())
            }
        }
        .pcsnCard()
    }

    private func loadDetail() async {
        isLoading = true
        errorMessage = nil
        do {
            detail = try await store.fetchBroadcastDetail(id: summary.id)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func openFile(_ file: BNSNCloudFile) async {
        downloadingFileID = file.id
        errorMessage = nil
        do {
            let localURL = try await store.downloadCloudFile(file)
            if file.isVideo {
                playingVideoURL = localURL
            } else {
                shareFileURL = localURL
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        downloadingFileID = nil
    }
}
