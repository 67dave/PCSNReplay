import AVFoundation
import PhotosUI
import SwiftUI

/// Native 2-step direct BNSN (Clash of Clans) Replay Uploader (Website v0.237 `#388` + Core `#387`).
/// - Step 1: Announces metadata to `POST /bnadmin/api/replays` (Bearer key)
/// - Step 2: Streams the original unmodified video file directly to `replays.bnsn.online` with live % progress
struct BNSNUploadSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedItem: PhotosPickerItem?
    @State private var pickedFileURL: URL?
    @State private var pickedFileName: String = ""
    @State private var pickedBytes: Int64 = 0
    @State private var pickedDurationSeconds: Double = 0
    @State private var pickedSHA256: String?
    @State private var localID: String = UUID().uuidString
    @State private var isPreparingFile = false

    // Form fields (broadcastPermission starts nil so Dave explicitly chooses Yes/No every time per #388)
    @State private var playerName: String = "Dave"
    @State private var broadcastPermission: Bool? = nil
    @State private var title: String = ""
    @State private var clanName: String = ""
    @State private var clanTag: String = ""
    @State private var playerTag: String = ""
    @State private var notes: String = ""
    @State private var analyzeWithCore: Bool = true

    // Upload state
    @State private var isUploading = false
    @State private var uploadStatus: String = ""
    @State private var uploadProgress: Double = 0
    @State private var uploadError: String?
    @State private var uploadResult: BNSNReplayUploadResult?

    private let maxUploadBytes: Int64 = 1_073_741_824 // 1 GB cap
    private let coreMaxSeconds: Double = 420.0        // 7-minute Core scan limit (#387)

    private var exceedsSizeCap: Bool { pickedBytes > maxUploadBytes }
    private var exceedsCoreDuration: Bool { pickedDurationSeconds > coreMaxSeconds }

    private var canSubmit: Bool {
        pickedFileURL != nil
            && !isPreparingFile
            && !isUploading
            && !exceedsSizeCap
            && !playerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && broadcastPermission != nil
            && store.hasBNSNConnection
    }

    var body: some View {
        NavigationStack {
            Form {
                if !store.hasBNSNConnection {
                    Section {
                        Label("Add your bnsn.online App API Key in Settings before uploading directly.", systemImage: "key.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Section("1. Select Original Recording") {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Recording tips for Core scan:", systemImage: "lightbulb.fill")
                            .font(.caption.bold())
                            .foregroundStyle(PCSNTheme.gold)
                        Text("• Tap each hero after the attack so hero & equipment levels show\n• Show Clan Castle troops\n• Keep the video under 7 minutes (longer clips can't be scanned)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)

                    PhotosPicker(
                        selection: $selectedItem,
                        matching: .videos,
                        photoLibrary: .shared()
                    ) {
                        HStack {
                            Image(systemName: pickedFileURL == nil ? "video.badge.plus" : "checkmark.circle.fill")
                                .foregroundStyle(pickedFileURL == nil ? PCSNTheme.gold : PCSNTheme.lime)
                            Text(pickedFileURL == nil ? "Choose Replay Video from Photos" : "Change Selected Video")
                                .font(.subheadline.bold())
                        }
                    }
                    .disabled(isUploading || isPreparingFile)

                    if isPreparingFile {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Preparing original video & computing SHA-256…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if pickedFileURL != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pickedFileName)
                                .font(.caption.bold())
                            HStack(spacing: 12) {
                                Text(formatBytes(pickedBytes))
                                Text(formatDuration(pickedDurationSeconds))
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }

                        if exceedsSizeCap {
                            Label("This video exceeds the 1 GB upload limit. Please pick a smaller clip.", systemImage: "xmark.octagon.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.red)
                        } else if exceedsCoreDuration {
                            Label("This clip is longer than 7 minutes (\(formatDuration(pickedDurationSeconds))). Core can only scan clips up to 7 min — you can still upload it, or turn off Core Scan below.", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section("2. Required Details") {
                    TextField("Player Name (required)", text: $playerName)
                        .disabled(isUploading)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Broadcast Permission (required each upload)")
                            .font(.caption.bold())
                        Text("May BNSN feature this replay in a broadcast?")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            permissionButton(label: "Yes — OK to Broadcast", value: true, accent: PCSNTheme.lime)
                            permissionButton(label: "No — Private", value: false, accent: PCSNTheme.gold)
                        }
                    }
                    .padding(.vertical, 4)
                    .disabled(isUploading)
                }

                Section("3. Optional Details") {
                    TextField("Title (optional)", text: $title)
                    TextField("Clan Name", text: $clanName)
                    TextField("Clan Tag (e.g. #2Y8...)", text: $clanTag)
                        .textInputAutocapitalization(.characters)
                    TextField("Player Tag", text: $playerTag)
                        .textInputAutocapitalization(.characters)
                    TextField("What to look for / Notes", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                    Toggle("Queue Core Draft Scan Automatically", isOn: $analyzeWithCore)
                }
                .disabled(isUploading)

                if isUploading {
                    Section("Uploading to BNSN") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(uploadStatus)
                                .font(.caption.bold())
                            ProgressView(value: uploadProgress)
                                .tint(PCSNTheme.gold)
                            Text("\(Int((uploadProgress * 100).rounded()))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                if let uploadError {
                    Section {
                        Label(uploadError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if let result = uploadResult {
                    Section("Upload Complete") {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(
                                result.alreadyReceived
                                    ? "Already on BNSN (ID: \(result.id))"
                                    : "Uploaded to BNSN! (ID: \(result.id))",
                                systemImage: "checkmark.seal.fill"
                            )
                            .font(.subheadline.bold())
                            .foregroundStyle(.green)

                            if let scan = result.scan {
                                Text("Core scan: \(scan == "auto" ? "Queued automatically (results will appear as Draft)" : "Manual")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section {
                    Button {
                        Task { await startUpload() }
                    } label: {
                        HStack {
                            Spacer()
                            if isUploading {
                                ProgressView()
                                Text("Uploading…")
                            } else {
                                Image(systemName: "arrow.up.circle.fill")
                                Text(uploadResult == nil ? "Upload Replay to BNSN" : "Upload Again")
                            }
                            Spacer()
                        }
                        .font(.subheadline.bold())
                    }
                    .disabled(!canSubmit)
                }
            }
            .navigationTitle("Upload BNSN Replay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(uploadResult == nil ? "Cancel" : "Done") {
                        cleanupTempFile()
                        dismiss()
                    }
                    .disabled(isUploading)
                }
            }
            .onChange(of: selectedItem) { _, newItem in
                guard let newItem else { return }
                Task { await prepareSelectedVideo(newItem) }
            }
            .onDisappear {
                if !isUploading {
                    cleanupTempFile()
                }
            }
        }
    }

    private func permissionButton(label: String, value: Bool, accent: Color) -> some View {
        let isSelected = (broadcastPermission == value)
        return Button {
            broadcastPermission = value
        } label: {
            Text(label)
                .font(.caption.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(isSelected ? accent.opacity(0.25) : Color.secondary.opacity(0.12))
                .foregroundStyle(isSelected ? accent : .primary)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(isSelected ? accent : Color.clear, lineWidth: 1.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func prepareSelectedVideo(_ item: PhotosPickerItem) async {
        isPreparingFile = true
        uploadError = nil
        uploadResult = nil
        cleanupTempFile()

        do {
            guard let movie = try await item.loadTransferable(type: ImportedMovieFile.self) else {
                uploadError = "Could not read the selected video from Photos."
                isPreparingFile = false
                return
            }
            let url = movie.url
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0

            let asset = AVURLAsset(url: url)
            let dur = (try? await asset.load(.duration)) ?? .zero
            let seconds = CMTimeGetSeconds(dur).isFinite ? max(0, CMTimeGetSeconds(dur)) : 0

            let hash = await Task.detached(priority: .userInitiated) {
                AppStore.sha256Hex(of: url)
            }.value

            let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension.lowercased()
            let stamp = Int(Date().timeIntervalSince1970)
            pickedFileURL = url
            pickedFileName = "BNSN_Replay_\(stamp).\(ext)"
            pickedBytes = size
            pickedDurationSeconds = seconds
            pickedSHA256 = hash
            localID = UUID().uuidString
        } catch {
            uploadError = error.localizedDescription
        }
        isPreparingFile = false
    }

    private func startUpload() async {
        guard let fileURL = pickedFileURL, let perm = broadcastPermission else { return }
        isUploading = true
        uploadError = nil
        uploadResult = nil
        uploadProgress = 0
        uploadStatus = "Preparing upload…"

        let meta = BNSNClashUploadMetadata(
            fileName: pickedFileName,
            bytes: pickedBytes,
            playerName: playerName.trimmingCharacters(in: .whitespacesAndNewlines),
            broadcastPermission: perm,
            localID: localID,
            title: title,
            playerTag: playerTag,
            clanTag: clanTag,
            clanName: clanName,
            notes: notes,
            analyze: analyzeWithCore,
            sha256: pickedSHA256
        )

        do {
            let result = try await store.bnsnCloudService.uploadClashReplayTwoStep(
                fileURL: fileURL,
                metadata: meta,
                onStatus: { status in
                    Task { @MainActor in self.uploadStatus = status }
                },
                onProgress: { pct in
                    Task { @MainActor in self.uploadProgress = pct }
                }
            )
            uploadResult = result
            uploadProgress = 1.0
            await store.refreshBNSNData()
        } catch {
            uploadError = error.localizedDescription
        }
        isUploading = false
    }

    private func cleanupTempFile() {
        if let url = pickedFileURL {
            try? FileManager.default.removeItem(at: url)
            pickedFileURL = nil
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb >= 1.0 { return String(format: "%.1f MB", mb) }
        return "\(max(1, bytes / 1024)) KB"
    }

    private func formatDuration(_ sec: Double) -> String {
        let total = Int(sec.rounded())
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}
