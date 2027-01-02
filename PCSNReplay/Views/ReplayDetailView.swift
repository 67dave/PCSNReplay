import AVKit
import SwiftUI

struct ReplayDetailView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let clipID: UUID

    enum DetailTab: String, CaseIterable {
        case details = "Full Details"
        case pcsnPrep = "PCSN Prep"
        case sheets = "Sheets & Zoom"
    }

    @State private var selectedTab: DetailTab = .details
    @State private var zoomTimestampText: String = ""
    @State private var isGeneratingZoom = false
    @State private var copiedBanner: String?
    @State private var lookForDraft: String = ""
    @State private var isSavingNote = false
    @State private var inlinePlayer: AVPlayer?
    @State private var isPlayerExpanded = false
    @State private var showingFullScreenPlayer = false

    private var clip: ReplayClip? {
        store.clips.first { $0.id == clipID }
    }

    private var game: CroquetGame? {
        guard let clip else { return nil }
        return store.game(for: clip.gameID)
    }

    var body: some View {
        ZStack {
            PCSNStudioBackground()

            if let clip, let game {
                VStack(spacing: 0) {
                    Picker("View", selection: $selectedTab) {
                        ForEach(DetailTab.allCases, id: \.self) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                    if let copiedBanner {
                        Text(copiedBanner)
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(PCSNTheme.lime)
                            .foregroundStyle(PCSNTheme.navy)
                            .clipShape(Capsule())
                            .padding(.bottom, 6)
                            .transition(.opacity)
                    }

                    ScrollView {
                        VStack(spacing: 14) {
                            switch selectedTab {
                            case .details:
                                detailsTab(clip: clip, game: game)
                            case .pcsnPrep:
                                pcsnPrepTab(clip: clip, game: game)
                            case .sheets:
                                sheetsTab(clip: clip, game: game)
                            }
                        }
                        .padding(16)
                    }
                }
                .navigationTitle(clip.label)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Menu {
                                let destinations = store.games.filter { $0.id != clip.gameID }
                                ForEach(destinations) { target in
                                    Button {
                                        store.moveClip(clip.id, to: target.id)
                                        withAnimation { copiedBanner = "Moved to \(target.title)" }
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                                            withAnimation { copiedBanner = nil }
                                        }
                                    } label: {
                                        Label(target.title, systemImage: "folder")
                                    }
                                }
                                if !destinations.isEmpty {
                                    Divider()
                                }
                                Button {
                                    let created = store.createGameAndMoveClip(clip.id)
                                    withAnimation { copiedBanner = "Moved to \(created.title)" }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                                        withAnimation { copiedBanner = nil }
                                    }
                                } label: {
                                    Label("New Game (Auto-Detect)", systemImage: "plus.circle")
                                }
                            } label: {
                                Label("Move to Game", systemImage: "arrow.right.arrow.left")
                            }

                            if store.hasBNSNConnection {
                                Button {
                                    Task {
                                        do {
                                            let msg = try await store.syncSingleClipToBNSN(clipID: clip.id, includeRawVideo: true)
                                            withAnimation { copiedBanner = msg }
                                        } catch {
                                            withAnimation { copiedBanner = "Sync failed: \(error.localizedDescription)" }
                                        }
                                        try? await Task.sleep(for: .seconds(3))
                                        withAnimation { copiedBanner = nil }
                                    }
                                } label: {
                                    Label(clip.isSyncedToCloud ? "Re-Sync Replay" : "Sync Replay", systemImage: "icloud.and.arrow.up")
                                }

                                if !store.availableChats.isEmpty {
                                    Menu {
                                        ForEach(store.availableChats, id: \.self) { chatName in
                                            Button(chatName) {
                                                Task {
                                                    do {
                                                        let msg = try await store.sendClipToChat(clipID: clip.id, chatName: chatName, note: "Sent from PCSN Studio iPhone app.")
                                                        withAnimation { copiedBanner = msg }
                                                    } catch {
                                                        withAnimation { copiedBanner = "Send failed: \(error.localizedDescription)" }
                                                    }
                                                    try? await Task.sleep(for: .seconds(4))
                                                    withAnimation { copiedBanner = nil }
                                                }
                                            }
                                        }
                                    } label: {
                                        Label("Send Clip to Chat", systemImage: "paperplane.fill")
                                    }
                                }
                            }

                            if store.hasBNSNConnection && !store.pcsnBroadcasts.isEmpty {
                                Menu {
                                    ForEach(store.pcsnBroadcasts) { bc in
                                        Button("#\(bc.id) \(bc.title)") {
                                            Task {
                                                do {
                                                    try await store.uploadClipScanToBroadcast(clipID: clip.id, broadcastID: bc.id)
                                                    withAnimation { copiedBanner = "Scan sent to #\(bc.id)" }
                                                } catch {
                                                    withAnimation { copiedBanner = "Upload failed: \(error.localizedDescription)" }
                                                }
                                                try? await Task.sleep(for: .seconds(3))
                                                withAnimation { copiedBanner = nil }
                                            }
                                        }
                                    }
                                } label: {
                                    Label("Send Scan to PCSN Broadcast", systemImage: "icloud.and.arrow.up")
                                }
                            }

                            Button(role: .destructive) {
                                store.deleteClip(clip)
                                dismiss()
                            } label: {
                                Label("Delete Replay", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .foregroundStyle(PCSNTheme.ice)
                        }
                    }
                }
            } else {
                Text("Replay not found").foregroundStyle(PCSNTheme.ice)
            }
        }
        .onAppear {
            lookForDraft = clip?.lookForNote ?? ""
        }
        .onDisappear {
            inlinePlayer?.pause()
        }
        .sheet(isPresented: $showingFullScreenPlayer) {
            if let clip {
                ClipVideoPreviewSheet(url: store.videoURL(for: clip), title: clip.label)
            }
        }
    }

    private func seekAndPlay(clip: ReplayClip, at seconds: Double) {
        let url = store.videoURL(for: clip)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if inlinePlayer == nil {
            inlinePlayer = AVPlayer(url: url)
        }
        withAnimation { isPlayerExpanded = true }
        let cm = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        inlinePlayer?.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        inlinePlayer?.play()
    }

    // MARK: - Tab 1: Full Details

    @ViewBuilder
    private func detailsTab(clip: ReplayClip, game: CroquetGame) -> some View {
        // Processing / Analyze action bar
        if let progress = store.progressByClip[clip.id] {
            HStack(spacing: 10) {
                ProgressView().tint(PCSNTheme.lime)
                Text(progress)
                    .font(.subheadline.bold())
                    .foregroundStyle(PCSNTheme.lime)
                Spacer()
            }
            .pcsnCard(borderColor: PCSNTheme.lime.opacity(0.4))
        }

        if let err = clip.errorMessage {
            Label(err, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(PCSNTheme.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pcsnCard(borderColor: PCSNTheme.danger.opacity(0.4))
        }

        // Built-in Replay Video Player card (watch inline or full-screen; tap any shot timestamp below to jump right to it!)
        let vidURL = store.videoURL(for: clip)
        if FileManager.default.fileExists(atPath: vidURL.path) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("REPLAY VIDEO", systemImage: "play.rectangle.fill")
                        .font(.caption.bold())
                        .tracking(1.0)
                        .foregroundStyle(PCSNTheme.lime)
                    Spacer()
                    Button {
                        if isPlayerExpanded {
                            inlinePlayer?.pause()
                            withAnimation { isPlayerExpanded = false }
                        } else {
                            if inlinePlayer == nil { inlinePlayer = AVPlayer(url: vidURL) }
                            withAnimation { isPlayerExpanded = true }
                            inlinePlayer?.play()
                        }
                    } label: {
                        Label(isPlayerExpanded ? "Hide" : "Watch", systemImage: isPlayerExpanded ? "chevron.up" : "play.fill")
                            .font(.caption2.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(PCSNTheme.lime)
                            .foregroundStyle(PCSNTheme.navy)
                            .clipShape(Capsule())
                    }
                    Button {
                        inlinePlayer?.pause()
                        showingFullScreenPlayer = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.bold())
                            .padding(6)
                            .background(PCSNTheme.panelElevated)
                            .foregroundStyle(PCSNTheme.white)
                            .clipShape(Circle())
                    }
                }

                if isPlayerExpanded, let player = inlinePlayer {
                    VideoPlayer(player: player)
                        .frame(height: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Text("Tip: Tap any shot timestamp below to jump straight to that moment.")
                        .font(.caption2)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.8))
                }
            }
            .pcsnCard(borderColor: PCSNTheme.lime.opacity(0.35))
        }

        // Optional "What to look for in this shot?" note (#518)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("WHAT TO LOOK FOR", systemImage: "eye.fill")
                    .font(.caption.bold())
                    .tracking(1.0)
                    .foregroundStyle(PCSNTheme.gold)
                Spacer()
                if lookForDraft.trimmingCharacters(in: .whitespacesAndNewlines) != (clip.lookForNote ?? "") {
                    Button {
                        isSavingNote = true
                        Task {
                            await store.updateClipLookForNote(clipID: clip.id, note: lookForDraft)
                            isSavingNote = false
                            withAnimation { copiedBanner = clip.serverReplayID != nil ? "Saved & synced note" : "Saved note (will sync with clip)" }
                            try? await Task.sleep(for: .seconds(2.5))
                            withAnimation { copiedBanner = nil }
                        }
                    } label: {
                        if isSavingNote {
                            ProgressView().scaleEffect(0.7).tint(PCSNTheme.navy)
                        } else {
                            Text("Save Note")
                                .font(.caption2.bold())
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(PCSNTheme.gold)
                    .foregroundStyle(PCSNTheme.navy)
                    .clipShape(Capsule())
                    .disabled(isSavingNote)
                }
            }

            TextField("Optional: What should we look for in this shot?", text: $lookForDraft, axis: .vertical)
                .lineLimit(2...4)
                .font(.caption)
                .padding(9)
                .background(PCSNTheme.navyDeep.opacity(0.75))
                .foregroundStyle(PCSNTheme.white)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(PCSNTheme.gold.opacity(0.35), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .pcsnCard(borderColor: PCSNTheme.gold.opacity(0.35))

        if clip.analysis == nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ready for Shot Analysis")
                    .font(.headline)
                    .foregroundStyle(PCSNTheme.white)
                Text("On-device video processing extracted your compact contact sheets and sound list. Run AI Vision to build the shot-by-shot log and PCSN broadcast prep, or copy the chat packet.")
                    .font(.caption)
                    .foregroundStyle(PCSNTheme.ice)

                HStack(spacing: 10) {
                    Button {
                        Task { await store.runAIAnalysis(clipID: clip.id) }
                    } label: {
                        Label("Analyze Shots", systemImage: "sparkles")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(PCSNTheme.lime)
                            .foregroundStyle(PCSNTheme.navy)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .disabled(clip.artifacts == nil || store.aiProvider == .manualOnly)

                    Button {
                        copyText(PCSNPrepFormatter.chatPacketPrompt(game: game, clip: clip), banner: "Copied Chat Packet Prompt")
                    } label: {
                        Label("Copy Packet", systemImage: "doc.on.doc")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(PCSNTheme.panelElevated)
                            .foregroundStyle(PCSNTheme.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .pcsnCard()
        }

        if let analysis = clip.analysis {
            // Recap card
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("RECAP")
                        .font(.caption.bold())
                        .tracking(1.1)
                        .foregroundStyle(PCSNTheme.lime)
                    Spacer()
                    Button {
                        copyText(PCSNPrepFormatter.markdownReport(game: game, clip: clip), banner: "Copied Full Markdown Report")
                    } label: {
                        Label("Copy Report", systemImage: "doc.on.doc")
                            .font(.caption.bold())
                            .foregroundStyle(PCSNTheme.gold)
                    }
                }
                Text(analysis.summary)
                    .font(.subheadline)
                    .foregroundStyle(PCSNTheme.white)

                if analysis.missingTurnDetected {
                    Label(analysis.missingTurnExplanation, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(PCSNTheme.gold)
                }

                Divider().overlay(PCSNTheme.ice.opacity(0.2))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Speed: \(analysis.detectedReplaySpeed)")
                    Text("Usable window: \(analysis.usableWindowNote)")
                    if !analysis.spoilersNote.isEmpty {
                        Text("Crop spoilers: \(analysis.spoilersNote)")
                            .foregroundStyle(PCSNTheme.gold)
                    }
                }
                .font(.caption)
                .foregroundStyle(PCSNTheme.ice)
            }
            .pcsnCard()

            // Ranked Highlights
            if !analysis.highlights.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("RANKED HIGHLIGHTS")
                        .font(.caption.bold())
                        .tracking(1.1)
                        .foregroundStyle(PCSNTheme.gold)

                    ForEach(analysis.highlights.sorted { $0.rank < $1.rank }) { h in
                        HStack(alignment: .top, spacing: 10) {
                            Text("#\(h.rank)")
                                .font(.caption.bold())
                                .frame(width: 26, height: 26)
                                .background(PCSNTheme.gold.opacity(0.2))
                                .foregroundStyle(PCSNTheme.gold)
                                .clipShape(Circle())

                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(h.title)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(PCSNTheme.white)
                                    Spacer()
                                    Text(ShotEntry.formatTime(h.timestamp))
                                        .font(.caption.monospacedDigit().bold())
                                        .foregroundStyle(PCSNTheme.lime)
                                }
                                Text(h.whyItMatters)
                                    .font(.caption)
                                    .foregroundStyle(PCSNTheme.ice)
                            }
                        }
                    }
                }
                .pcsnCard()
            }

            // Shot-by-Shot Log
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("SHOT-BY-SHOT LOG (\(analysis.shots.count))")
                        .font(.caption.bold())
                        .tracking(1.1)
                        .foregroundStyle(PCSNTheme.ice)
                    Spacer()
                    Button {
                        Task { await store.runAIAnalysis(clipID: clip.id) }
                    } label: {
                        Label("Re-run", systemImage: "arrow.clockwise")
                            .font(.caption.bold())
                            .foregroundStyle(PCSNTheme.ice)
                    }
                }

                ForEach(analysis.shots) { shot in
                    shotRowCard(shot: shot, clip: clip)
                }
            }
        }
    }

    private func shotRowCard(shot: ShotEntry, clip: ReplayClip) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                CroquetBallSphere(color: shot.ballColor, size: 14, isPoison: shot.isPoisonBall)

                Text("Shot \(shot.shotNumber)")
                    .font(.subheadline.bold())
                    .foregroundStyle(PCSNTheme.white)

                if shot.isLastShot {
                    Text("LAST")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(PCSNTheme.gold.opacity(0.25))
                        .foregroundStyle(PCSNTheme.gold)
                        .clipShape(Capsule())
                }

                Text("· \(shot.playerName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PCSNTheme.ice)

                Spacer()

                Button {
                    seekAndPlay(clip: clip, at: shot.struckTime)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8))
                        Text(shot.formattedStruck)
                            .font(.caption.monospacedDigit().bold())
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(PCSNTheme.lime.opacity(0.15))
                    .foregroundStyle(PCSNTheme.lime)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                if let left = shot.shotsLeftAfter {
                    Text("\(left) left")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(PCSNTheme.navy)
                        .foregroundStyle(left == 0 ? PCSNTheme.ice : PCSNTheme.white)
                        .clipShape(Capsule())
                }
            }

            Text(shot.actionSummary)
                .font(.caption)
                .foregroundStyle(PCSNTheme.white.opacity(0.92))

            if shot.confidence == .check {
                VStack(alignment: .leading, spacing: 6) {
                    Label(shot.checkReason ?? "Double-check this moment", systemImage: "exclamationmark.circle.fill")
                        .font(.caption2.bold())
                        .foregroundStyle(PCSNTheme.gold)

                    HStack(spacing: 8) {
                        Button {
                            store.confirmShot(clipID: clip.id, shotID: shot.id)
                        } label: {
                            Label("Confirm", systemImage: "checkmark.circle.fill")
                                .font(.caption2.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(PCSNTheme.lime)
                                .foregroundStyle(PCSNTheme.navy)
                                .clipShape(Capsule())
                        }

                        Button {
                            selectedTab = .sheets
                            zoomTimestampText = String(format: "%.1f", shot.actionTime ?? shot.struckTime)
                            Task {
                                isGeneratingZoom = true
                                _ = await store.generateZoomStrip(clipID: clip.id, at: shot.actionTime ?? shot.struckTime)
                                isGeneratingZoom = false
                            }
                        } label: {
                            Label("20 fps Zoom", systemImage: "magnifyingglass")
                                .font(.caption2.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(PCSNTheme.panelElevated)
                                .foregroundStyle(PCSNTheme.white)
                                .clipShape(Capsule())
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .pcsnCard(borderColor: shot.confidence == .check ? PCSNTheme.gold.opacity(0.65) : PCSNTheme.ice.opacity(0.15))
    }

    // MARK: - Tab 2: PCSN Video Prep

    @ViewBuilder
    private func pcsnPrepTab(clip: ReplayClip, game: CroquetGame) -> some View {
        if let prep = clip.analysis?.broadcastPrep {
            // Story Hook Card
            VStack(alignment: .leading, spacing: 8) {
                Text("PCSN STORY ANGLE · ~\(prep.targetDurationSeconds)s")
                    .font(.caption.bold())
                    .tracking(1.1)
                    .foregroundStyle(PCSNTheme.lime)
                Text(prep.storyTitle)
                    .font(.title3.bold())
                    .foregroundStyle(PCSNTheme.white)
                Text(prep.hookIdea)
                    .font(.subheadline)
                    .foregroundStyle(PCSNTheme.ice)
                if let alt = prep.alternateAngle, !alt.isEmpty {
                    Text("Alternate angle: \(alt)")
                        .font(.caption)
                        .foregroundStyle(PCSNTheme.gold)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pcsnCard()

            // HeyGen Voice Copy Boxes
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("HEYGEN SCRIPT LINES")
                            .font(.caption.bold())
                            .tracking(1.1)
                            .foregroundStyle(PCSNTheme.gold)
                        Text("Voice: \(PCSNPrepFormatter.heyGenVoiceName)")
                            .font(.caption2)
                            .foregroundStyle(PCSNTheme.ice)
                    }
                    Spacer()
                }

                ForEach(prep.heyGenLines) { line in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(line.clipFilename)
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(PCSNTheme.lime)
                            Spacer()
                            Text("\(line.section) · ~\(String(format: "%.1f", line.approxSeconds))s")
                                .font(.caption2)
                                .foregroundStyle(PCSNTheme.ice)
                        }
                        Text(line.spokenText)
                            .font(.subheadline)
                            .foregroundStyle(PCSNTheme.white)
                            .textSelection(.enabled)

                        Button {
                            copyText(line.spokenText, banner: "Copied \(line.clipFilename)")
                        } label: {
                            Label("Copy Line", systemImage: "doc.on.doc")
                                .font(.caption.bold())
                                .foregroundStyle(PCSNTheme.navy)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(PCSNTheme.lime)
                                .clipShape(Capsule())
                        }
                    }
                    .padding(12)
                    .background(PCSNTheme.navy.opacity(0.8))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                // Stillness Motion Prompt Copy Box
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("HOST STILLNESS MOTION PROMPT (9:16)")
                            .font(.caption2.bold())
                            .foregroundStyle(PCSNTheme.ice)
                        Spacer()
                        Button("Copy") {
                            copyText(PCSNPrepFormatter.hostStillnessPrompt, banner: "Copied Stillness Prompt")
                        }
                        .font(.caption.bold())
                        .foregroundStyle(PCSNTheme.lime)
                    }
                    Text(PCSNPrepFormatter.hostStillnessPrompt)
                        .font(.caption2)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.85))
                }
                .padding(10)
                .background(PCSNTheme.navy.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .pcsnCard()

            // Edit Beat Sheet
            if !prep.editBeats.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("EDIT BEAT SHEET")
                        .font(.caption.bold())
                        .tracking(1.1)
                        .foregroundStyle(PCSNTheme.ice)

                    ForEach(prep.editBeats) { beat in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(beat.timeRange)
                                    .font(.caption.monospacedDigit().bold())
                                    .foregroundStyle(PCSNTheme.lime)
                                if let hl = beat.lowerThirdHeadline, !hl.isEmpty {
                                    Text("· \(hl)")
                                        .font(.caption.bold())
                                        .foregroundStyle(PCSNTheme.gold)
                                }
                            }
                            Text(beat.treatment)
                                .font(.caption)
                                .foregroundStyle(PCSNTheme.white)
                        }
                        Divider().overlay(PCSNTheme.ice.opacity(0.15))
                    }
                }
                .pcsnCard()
            }

            // 3D Course & Trademark Note
            VStack(alignment: .leading, spacing: 6) {
                Text("3D COURSE & GRAPHICS NOTES")
                    .font(.caption.bold())
                    .tracking(1.1)
                    .foregroundStyle(PCSNTheme.ice)
                if !prep.course3DNotes.isEmpty {
                    Text(prep.course3DNotes)
                        .font(.caption)
                        .foregroundStyle(PCSNTheme.white)
                }
                if !prep.spoilersToCrop.isEmpty {
                    Text("Crop: \(prep.spoilersToCrop)")
                        .font(.caption)
                        .foregroundStyle(PCSNTheme.gold)
                }
                Text(PCSNTheme.trademarkLine)
                    .font(.caption2)
                    .foregroundStyle(PCSNTheme.ice.opacity(0.7))
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pcsnCard()
        } else {
            VStack(spacing: 12) {
                Image(systemName: "tv.and.mediabox")
                    .font(.largeTitle)
                    .foregroundStyle(PCSNTheme.lime)
                Text("Run Shot Analysis to generate your 30-second PCSN story hook, HeyGen copy boxes, and edit beat sheet.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(PCSNTheme.ice)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            .pcsnCard()
        }
    }

    // MARK: - Tab 3: On-Device Contact Sheets & --at Zoom

    @ViewBuilder
    private func sheetsTab(clip: ReplayClip, game: CroquetGame) -> some View {
        let dir = store.artifactsURL(for: clip)

        // Interactive --at 20 fps zoom tool
        VStack(alignment: .leading, spacing: 8) {
            Text("ON-DEVICE 20 FPS ZOOM (--at)")
                .font(.caption.bold())
                .tracking(1.1)
                .foregroundStyle(PCSNTheme.lime)
            HStack {
                TextField("Seconds (e.g. 14.2)", text: $zoomTimestampText)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                Button {
                    guard let t = Double(zoomTimestampText) else { return }
                    Task {
                        isGeneratingZoom = true
                        _ = await store.generateZoomStrip(clipID: clip.id, at: t)
                        isGeneratingZoom = false
                    }
                } label: {
                    if isGeneratingZoom {
                        ProgressView().tint(PCSNTheme.navy)
                    } else {
                        Text("Zoom")
                            .bold()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(PCSNTheme.lime)
                .foregroundStyle(PCSNTheme.navy)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .disabled(isGeneratingZoom)
            }
        }
        .pcsnCard()

        if let a = clip.artifacts {
            // Zoom strips
            ForEach(a.zoomImageNames, id: \.self) { name in
                artifactImageCard(title: "Zoom Strip: \(name)", url: dir.appendingPathComponent(name))
            }

            // Map peeks
            ForEach(a.mapImageNames, id: \.self) { name in
                artifactImageCard(title: "Detected Course Map: \(name)", url: dir.appendingPathComponent(name))
            }

            // Overview
            if let ov = a.overviewImageName {
                artifactImageCard(title: "Overview Sheet (\(ov))", url: dir.appendingPathComponent(ov))
            }

            // Closeups
            ForEach(a.closeupImageNames, id: \.self) { name in
                artifactImageCard(title: "Close-up Sheet: \(name)", url: dir.appendingPathComponent(name))
            }

            // Detected Sounds list
            VStack(alignment: .leading, spacing: 6) {
                Text("DETECTED SOUNDS & CHIMES (\(a.sounds.count))")
                    .font(.caption.bold())
                    .tracking(1.1)
                    .foregroundStyle(PCSNTheme.ice)

                if a.sounds.isEmpty {
                    Text("No strikes or chimes detected (clip may have no audio).")
                        .font(.caption)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.75))
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110))], spacing: 6) {
                        ForEach(a.sounds) { ev in
                            Button {
                                zoomTimestampText = String(format: "%.1f", ev.time)
                                Task {
                                    isGeneratingZoom = true
                                    _ = await store.generateZoomStrip(clipID: clip.id, at: ev.time)
                                    isGeneratingZoom = false
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(String(format: "%.2fs", ev.time))
                                        .font(.caption2.monospacedDigit().bold())
                                    Text(ev.kind.rawValue)
                                        .font(.caption2.bold())
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(ev.kind == .chime ? PCSNTheme.gold.opacity(0.22) : PCSNTheme.navy)
                                .foregroundStyle(ev.kind == .chime ? PCSNTheme.gold : PCSNTheme.ice)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
            }
            .pcsnCard()
        }
    }

    @ViewBuilder
    private func artifactImageCard(title: String, url: URL) -> some View {
        if let img = UIImage(contentsOfFile: url.path) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.caption.bold())
                    .foregroundStyle(PCSNTheme.ice)
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .pcsnCard()
        }
    }

    private func copyText(_ text: String, banner: String) {
        UIPasteboard.general.string = text
        withAnimation { copiedBanner = banner }
        Task {
            try? await Task.sleep(for: .seconds(2))
            await MainActor.run {
                withAnimation { copiedBanner = nil }
            }
        }
    }
}
