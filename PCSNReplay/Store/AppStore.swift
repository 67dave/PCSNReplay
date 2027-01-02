import AVFoundation
import CryptoKit
import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Transferable wrapper so PhotosPicker can stream any iPhone screen recording directly to disk without loading it into RAM.
struct ImportedMovieFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mp4" : received.file.pathExtension
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("pcsn_import_\(UUID().uuidString).\(ext)")
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try FileManager.default.removeItem(at: tempURL)
            }
            try FileManager.default.copyItem(at: received.file, to: tempURL)
            return Self(url: tempURL)
        }
    }
}

/// One staged video or split game segment awaiting Dave's 1-tap confirmation in `ImportReviewSheet`.
struct StagedImportItem: Identifiable {
    let id = UUID()
    let videoIndex: Int
    let sourceFileURL: URL
    let sourceHash: String?
    let photoAssetIdentifier: String?
    let isSplitPart: Bool
    let splitIndex: Int
    let splitTotal: Int
    let startTime: Double
    let endTime: Double
    var detectedOpponent: String
    var meBalls: [BallColor]
    var otherBalls: [BallColor]
    var targetGameID: UUID?
    var lookForNote: String = ""
    var thumbnailImage: UIImage? = nil
    var isIncluded: Bool = true

    var allBalls: [BallColor] {
        (meBalls + otherBalls).sorted { $0.orderIndex < $1.orderIndex }
    }

    var displaySubtitle: String {
        let dur = max(0, endTime - startTime)
        if isSplitPart {
            return "Video \(videoIndex) · Game \(splitIndex) of \(splitTotal) (\(ShotEntry.formatTime(startTime))–\(ShotEntry.formatTime(endTime)))"
        }
        return "Video \(videoIndex) · \(String(format: "%.0fs", dur))"
    }
}

/// 2-mode workflow toggle for Dave:
/// - `outAndAbout`: Scan and preview locally on the phone; skip auto-uploading raw videos.
/// - `atLaptop`: Automatically push new clips + raw videos to bnsn.online as soon as they finish scanning.
enum SyncWorkflowMode: String, Codable, CaseIterable, Identifiable {
    case outAndAbout = "Out & About"
    case atLaptop = "At Laptop"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .outAndAbout: return "On-Device"
        case .atLaptop: return "Auto-Sync"
        }
    }

    var iconName: String {
        switch self {
        case .outAndAbout: return "iphone"
        case .atLaptop: return "laptopcomputer.and.iphone"
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published var games: [CroquetGame] = []
    @Published var clips: [ReplayClip] = []
    @Published var progressByClip: [UUID: String] = [:]
    @Published var uploadProgressByClip: [UUID: Double] = [:]
    @Published var batchQueueStatus: String? = nil
    @Published var batchQueueProgress: Double? = nil
    @Published var isLoaded: Bool = false

    // Settings persisted in UserDefaults
    @Published var aiProvider: AIProvider {
        didSet { UserDefaults.standard.set(aiProvider.rawValue, forKey: "pcsn_ai_provider") }
    }
    @Published var geminiAPIKey: String {
        didSet { UserDefaults.standard.set(geminiAPIKey, forKey: "pcsn_gemini_key") }
    }
    @Published var claudeAPIKey: String {
        didSet { UserDefaults.standard.set(claudeAPIKey, forKey: "pcsn_claude_key") }
    }
    @Published var autoRunAIOnImport: Bool {
        didSet { UserDefaults.standard.set(autoRunAIOnImport, forKey: "pcsn_auto_ai") }
    }
    /// Maximum size per exported ZIP part in MB (0 = no splitting). Default: 400 MB.
    @Published var maxZipPartMB: Int {
        didSet { UserDefaults.standard.set(maxZipPartMB, forKey: "pcsn_max_zip_mb") }
    }

    // BNSN Cloud (bnsn.online) settings & live state
    @Published var bnsnBaseURL: String {
        didSet { UserDefaults.standard.set(bnsnBaseURL, forKey: "pcsn_bnsn_base_url") }
    }
    @Published var bnsnAPIKey: String {
        didSet { UserDefaults.standard.set(bnsnAPIKey, forKey: "pcsn_bnsn_api_key") }
    }
    @Published var autoSyncToBNSN: Bool {
        didSet { UserDefaults.standard.set(autoSyncToBNSN, forKey: "pcsn_auto_sync_bnsn") }
    }
    @Published var autoSyncIncludeVideo: Bool {
        didSet { UserDefaults.standard.set(autoSyncIncludeVideo, forKey: "pcsn_auto_sync_video") }
    }
    @Published var activeNetwork: StudioNetwork = .pcsn
    @Published var pcsnBroadcasts: [BNSNBroadcastSummary] = []
    @Published var pcsnCloudGames: [BNSNPCSNGame] = []
    @Published var bnsnBroadcasts: [BNSNBroadcastSummary] = []
    @Published var bnsnClashReplays: [BNSNClashReplay] = []
    @Published var isLoadingBNSN: Bool = false
    @Published var bnsnError: String?
    @Published var availableChats: [String] = []
    @Published var syncingClipIDs: Set<UUID> = []
    @Published var isLoadingBroadcasts: Bool = false
    @Published var cloudError: String?

    var hasBNSNConnection: Bool {
        !bnsnAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var syncWorkflowMode: SyncWorkflowMode {
        get { autoSyncToBNSN ? .atLaptop : .outAndAbout }
        set {
            switch newValue {
            case .outAndAbout:
                autoSyncToBNSN = false
            case .atLaptop:
                autoSyncToBNSN = true
                autoSyncIncludeVideo = true
            }
        }
    }

    var bnsnCloudService: BNSNCloudService {
        BNSNCloudService(baseURL: bnsnBaseURL, apiKey: bnsnAPIKey)
    }

    var maxZipPartBytes: UInt64 {
        maxZipPartMB <= 0 ? UInt64.max : UInt64(maxZipPartMB) * 1024 * 1024
    }

    private let processor = OnDeviceVideoProcessor()
    private let analyzer = VisionAnalyzerService()

    var activeAPIKey: String {
        switch aiProvider {
        case .gemini: return geminiAPIKey
        case .claude: return claudeAPIKey
        case .onDeviceHUD, .manualOnly, .bnsnServer: return ""
        }
    }

    var rootDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("PCSNReplay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var storeURL: URL {
        rootDirectory.appendingPathComponent("store.json")
    }

    private var backupStoreURL: URL {
        rootDirectory.appendingPathComponent("store.backup.json")
    }

    private var storeDecodeFailed = false

    init() {
        let savedProvider = UserDefaults.standard.string(forKey: "pcsn_ai_provider")
            .flatMap(AIProvider.init(rawValue:)) ?? .onDeviceHUD
        self.aiProvider = savedProvider
        self.geminiAPIKey = UserDefaults.standard.string(forKey: "pcsn_gemini_key") ?? ""
        self.claudeAPIKey = UserDefaults.standard.string(forKey: "pcsn_claude_key") ?? ""
        self.autoRunAIOnImport = UserDefaults.standard.object(forKey: "pcsn_auto_ai") as? Bool ?? true
        self.maxZipPartMB = UserDefaults.standard.object(forKey: "pcsn_max_zip_mb") as? Int ?? 400
        self.bnsnBaseURL = UserDefaults.standard.string(forKey: "pcsn_bnsn_base_url") ?? "https://bnsn.online"
        self.bnsnAPIKey = UserDefaults.standard.string(forKey: "pcsn_bnsn_api_key") ?? ""
        self.autoSyncToBNSN = UserDefaults.standard.object(forKey: "pcsn_auto_sync_bnsn") as? Bool ?? false
        self.autoSyncIncludeVideo = UserDefaults.standard.object(forKey: "pcsn_auto_sync_video") as? Bool ?? false
        Task { await loadAsync() }
    }

    // MARK: - Persistence

    private struct StoreSnapshot: Codable {
        var games: [CroquetGame]
        var clips: [ReplayClip]
    }

    func loadAsync() async {
        let url = storeURL
        let backupURL = backupStoreURL
        let result: (StoreSnapshot?, Bool) = await Task.detached(priority: .userInitiated) {
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                if let decoded = try? JSONDecoder().decode(StoreSnapshot.self, from: data) {
                    return (decoded, false)
                }
                if let bData = try? Data(contentsOf: backupURL),
                   let decoded = try? JSONDecoder().decode(StoreSnapshot.self, from: bData) {
                    return (decoded, false)
                }
                return (nil, true)
            }
            return (nil, false)
        }.value
        if let snap = result.0 {
            self.games = snap.games
            self.clips = snap.clips
            self.storeDecodeFailed = false
        } else {
            self.storeDecodeFailed = result.1
        }
        self.isLoaded = true
    }

    func load() {
        if let data = try? Data(contentsOf: storeURL), !data.isEmpty {
            if let snap = try? JSONDecoder().decode(StoreSnapshot.self, from: data) {
                self.games = snap.games
                self.clips = snap.clips
                self.storeDecodeFailed = false
            } else {
                self.storeDecodeFailed = true
            }
        }
        isLoaded = true
    }

    func save() {
        // Never overwrite a non-empty store.json if it failed to decode on startup
        if storeDecodeFailed && games.isEmpty && clips.isEmpty { return }
        let snap = StoreSnapshot(games: games, clips: clips)
        if let data = try? JSONEncoder().encode(snap) {
            if FileManager.default.fileExists(atPath: storeURL.path) {
                try? FileManager.default.removeItem(at: backupStoreURL)
                try? FileManager.default.copyItem(at: storeURL, to: backupStoreURL)
            }
            try? data.write(to: storeURL, options: .atomic)
            storeDecodeFailed = false
        }
    }

    // MARK: - Game Management

    func addGame(_ game: CroquetGame) {
        games.insert(game, at: 0)
        save()
    }

    @discardableResult
    func createQuickAutoDetectGame() -> CroquetGame {
        let now = Date()
        let game = CroquetGame(
            title: CroquetGame.defaultTitle(players: [], date: now),
            format: .freeForAllOneBall,
            courseName: "Auto-Detect",
            isRated: false,
            status: .ongoing,
            players: [],
            createdAt: now,
            updatedAt: now
        )
        addGame(game)
        return game
    }

    func moveClip(_ clipID: UUID, to targetGameID: UUID) {
        guard let cIdx = clips.firstIndex(where: { $0.id == clipID }),
              let targetIdx = games.firstIndex(where: { $0.id == targetGameID }) else { return }
        let oldGameID = clips[cIdx].gameID
        guard oldGameID != targetGameID else { return }

        // Remove from old game
        if let oldIdx = games.firstIndex(where: { $0.id == oldGameID }) {
            games[oldIdx].replayIDs.removeAll { $0 == clipID }
            games[oldIdx].updatedAt = Date()
        }

        // Avoid duplicate "Clip N" label in destination game
        let destClips = clips(for: targetGameID)
        let currentLabel = clips[cIdx].label
        if destClips.contains(where: { $0.label == currentLabel }) {
            clips[cIdx].label = "Clip \(destClips.count + 1)"
        }

        // Attach to destination game
        clips[cIdx].gameID = targetGameID
        clips[cIdx].needsSync = true
        if !games[targetIdx].replayIDs.contains(clipID) {
            games[targetIdx].replayIDs.append(clipID)
        }
        games[targetIdx].updatedAt = Date()
        save()
    }

    @discardableResult
    func createGameAndMoveClip(_ clipID: UUID) -> CroquetGame {
        let newGame = createQuickAutoDetectGame()
        moveClip(clipID, to: newGame.id)
        return newGame
    }

    func updateGame(_ game: CroquetGame) {
        if let idx = games.firstIndex(where: { $0.id == game.id }) {
            var copy = game
            copy.updatedAt = Date()
            games[idx] = copy
            save()
        }
    }

    /// Swaps the ball colors of the first two players in a game, updates all shots in that game's clips,
    /// locks the user's choice so future clips won't overwrite it, and marks clips for re-sync (#376).
    func swapTwoPlayersBallColors(in gameID: UUID) {
        guard let gIdx = games.firstIndex(where: { $0.id == gameID }),
              games[gIdx].players.count >= 2 else { return }

        let c0 = games[gIdx].players[0].ballColor
        let c1 = games[gIdx].players[1].ballColor
        games[gIdx].players[0].ballColor = c1
        games[gIdx].players[1].ballColor = c0
        games[gIdx].playersLockedByUser = true
        games[gIdx].playersHandSetAt = Date()
        games[gIdx].updatedAt = Date()

        // Refresh player names on every clip's shot log in this game
        let nameByColor: [BallColor: String] = Dictionary(
            uniqueKeysWithValues: games[gIdx].players.map { ($0.ballColor, $0.playerName) }
        )
        for i in clips.indices where clips[i].gameID == gameID {
            if var analysis = clips[i].analysis {
                for sIdx in analysis.shots.indices {
                    let col = analysis.shots[sIdx].ballColor
                    if let updatedName = nameByColor[col] {
                        analysis.shots[sIdx].playerName = updatedName
                    }
                }
                clips[i].analysis = analysis
            }
            clips[i].needsSync = true
        }
        save()
    }

    func deleteGame(_ game: CroquetGame) {
        let relatedClips = clips.filter { $0.gameID == game.id }
        for clip in relatedClips {
            deleteClipFiles(clip)
        }
        clips.removeAll { $0.gameID == game.id }
        games.removeAll { $0.id == game.id }
        save()
    }

    func clips(for gameID: UUID) -> [ReplayClip] {
        clips
            .filter { $0.gameID == gameID }
            .sorted { $0.importedAt > $1.importedAt }
    }

    func game(for id: UUID) -> CroquetGame? {
        games.first { $0.id == id }
    }

    func videoURL(for clip: ReplayClip) -> URL {
        rootDirectory.appendingPathComponent(clip.localVideoRelativePath)
    }

    func artifactsURL(for clip: ReplayClip) -> URL {
        rootDirectory.appendingPathComponent(clip.artifactsFolderRelativePath, isDirectory: true)
    }

    // MARK: - Import & On-Device Processing (With Duplicate Detection)

    struct ImportSummary {
        var addedCount: Int = 0
        var skippedDuplicateLabels: [String] = []
        var touchedGameIDs: [UUID] = []
        var splitRecordingCount: Int = 0
    }

    /// Stage 1 of the Review & File flow: scans selected videos for opponent names, ball colors, and multi-game splits
    /// WITHOUT creating any games yet, so Dave can review & confirm in `ImportReviewSheet`!
    func stageVideosForReview(from items: [PhotosPickerItem]) async -> (staged: [StagedImportItem], skippedDuplicates: [String]) {
        var staged: [StagedImportItem] = []
        var skipped: [String] = []
        guard !items.isEmpty else { return ([], []) }

        let total = items.count
        for (idx, item) in items.enumerated() {
            batchQueueStatus = "Inspecting video \(idx + 1) of \(total) for players & splits…"
            batchQueueProgress = Double(idx) / Double(max(1, total))

            do {
                if let assetID = item.itemIdentifier,
                   let existing = clips.first(where: { $0.photoAssetIdentifier == assetID }) {
                    let gTitle = game(for: existing.gameID)?.title ?? "another game"
                    skipped.append("\(existing.label) (\(gTitle))")
                    continue
                }

                guard let movie = try await item.loadTransferable(type: ImportedMovieFile.self) else { continue }
                let sourceURL = movie.url
                let hash = await Task.detached(priority: .userInitiated) {
                    Self.sha256Hex(of: sourceURL)
                }.value

                if let hash,
                   let existing = clips.first(where: { $0.contentHash == hash }) {
                    try? FileManager.default.removeItem(at: sourceURL)
                    let gTitle = game(for: existing.gameID)?.title ?? "another game"
                    skipped.append("\(existing.label) (\(gTitle))")
                    continue
                }

                let segments = await OnDeviceHUDAnalyzer.detectMultiGameSegments(videoURL: sourceURL)
                let isSplit = segments.count > 1
                let thumbGen = AVAssetImageGenerator(asset: AVURLAsset(url: sourceURL))
                thumbGen.appliesPreferredTrackTransform = true
                thumbGen.maximumSize = CGSize(width: 180, height: 360)

                for (segIdx, seg) in segments.enumerated() {
                    let opp = seg.opponentName ?? ""
                    let matched = findMatchingLiveGame(opponentName: opp.isEmpty ? nil : opp, ballCount: seg.allBalls.count)
                    let segDur = max(0, seg.endTime - seg.startTime)
                    let thumbTime = seg.startTime + min(2.0, segDur * 0.5)
                    let thumbImg: UIImage? = (try? await thumbGen.image(at: CMTime(seconds: thumbTime, preferredTimescale: 600)).image).map { UIImage(cgImage: $0) }
                    staged.append(StagedImportItem(
                        videoIndex: idx + 1,
                        sourceFileURL: sourceURL,
                        sourceHash: hash,
                        photoAssetIdentifier: segIdx == 0 ? item.itemIdentifier : nil,
                        isSplitPart: isSplit,
                        splitIndex: segIdx + 1,
                        splitTotal: segments.count,
                        startTime: seg.startTime,
                        endTime: seg.endTime,
                        detectedOpponent: opp,
                        meBalls: seg.meBalls.isEmpty ? [.blue] : seg.meBalls,
                        otherBalls: seg.otherBalls.isEmpty ? [.red] : seg.otherBalls,
                        targetGameID: matched?.id,
                        thumbnailImage: thumbImg
                    ))
                }
            } catch {
                print("Stage error: \(error.localizedDescription)")
            }
        }

        batchQueueStatus = nil
        batchQueueProgress = nil
        return (staged, skipped)
    }

    /// Cleans up temp files if Dave cancels `ImportReviewSheet`.
    func cleanupStagedImports(_ items: [StagedImportItem]) {
        let uniqueURLs = Set(items.map(\.sourceFileURL))
        for url in uniqueURLs {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Stage 2 of the Review & File flow: commits Dave's confirmed items, grouping any new-game items that share the same
    /// opponent name into ONE new game, losslessly trimming multi-game splits, and running processing + auto-sync!
    @discardableResult
    func commitStagedImports(_ chosen: [StagedImportItem], allStaged: [StagedImportItem]) async -> ImportSummary {
        var summary = ImportSummary()
        let videosDir = rootDirectory.appendingPathComponent("videos", isDirectory: true)
        try? FileManager.default.createDirectory(at: videosDir, withIntermediateDirectories: true)

        // Track newly created games during this batch by lowercased opponent name so 4 Bob clips create ONE "Jan 2 · vs Bob" game!
        var createdGameByOppKey: [String: UUID] = [:]
        var stagedClipIDs: [UUID] = []
        let baseDate = Date()

        let total = chosen.count
        for (idx, item) in chosen.enumerated() {
            batchQueueStatus = total > 1 ? "Filing replay \(idx + 1) of \(total)…" : "Filing replay…"
            batchQueueProgress = Double(idx) / Double(max(1, total))

            do {
                let targetGameID: UUID = {
                    if let explicit = item.targetGameID, game(for: explicit) != nil {
                        return explicit
                    }
                    let oppClean = item.detectedOpponent.trimmingCharacters(in: .whitespacesAndNewlines)
                    let key = oppClean.lowercased()
                    if !key.isEmpty, let existingNewID = createdGameByOppKey[key] {
                        return existingNewID
                    }
                    let seg = OnDeviceHUDAnalyzer.MultiGameSegment(
                        startTime: item.startTime,
                        endTime: item.endTime,
                        opponentName: oppClean.isEmpty ? nil : oppClean,
                        meBalls: item.meBalls,
                        otherBalls: item.otherBalls
                    )
                    let created = createGame(from: seg, date: baseDate.addingTimeInterval(item.startTime))
                    if !key.isEmpty { createdGameByOppKey[key] = created.id }
                    return created.id
                }()

                let clipID = UUID()
                let ext = item.sourceFileURL.pathExtension.isEmpty ? "mp4" : item.sourceFileURL.pathExtension
                let relVideo = "videos/\(clipID.uuidString).\(ext)"
                let destURL = rootDirectory.appendingPathComponent(relVideo)

                let finalHash: String?
                if item.isSplitPart {
                    summary.splitRecordingCount += 1
                    _ = try await processor.trimVideoLosslessly(
                        sourceURL: item.sourceFileURL,
                        startTime: item.startTime,
                        endTime: item.endTime,
                        outputURL: destURL
                    )
                    finalHash = await Task.detached(priority: .userInitiated) {
                        Self.sha256Hex(of: destURL)
                    }.value
                } else {
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        try FileManager.default.removeItem(at: destURL)
                    }
                    try FileManager.default.copyItem(at: item.sourceFileURL, to: destURL)
                    finalHash = item.sourceHash
                }

                let existingCount = clips(for: targetGameID).count
                let oppTag = item.detectedOpponent.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let clipLabel = item.isSplitPart
                    ? "(game \(item.splitIndex) against \(oppTag.isEmpty ? "OPPONENT" : oppTag))"
                    : "Clip \(existingCount + 1)"
                let lookFor = item.lookForNote.trimmingCharacters(in: .whitespacesAndNewlines)

                let clip = ReplayClip(
                    id: clipID,
                    gameID: targetGameID,
                    label: clipLabel,
                    originalFilename: item.isSplitPart ? "Game\(item.splitIndex)_\(oppTag).\(ext)" : "Recording_\(existingCount + 1).\(ext)",
                    localVideoRelativePath: relVideo,
                    artifactsFolderRelativePath: "artifacts/\(clipID.uuidString)",
                    contentHash: finalHash,
                    photoAssetIdentifier: item.photoAssetIdentifier,
                    lookForNote: lookFor.isEmpty ? nil : lookFor,
                    importedAt: baseDate.addingTimeInterval(item.startTime),
                    state: .imported
                )

                clips.insert(clip, at: 0)
                progressByClip[clipID] = "Waiting in queue…"
                if let gIdx = games.firstIndex(where: { $0.id == targetGameID }) {
                    games[gIdx].replayIDs.append(clipID)
                    games[gIdx].updatedAt = Date()
                }
                if !summary.touchedGameIDs.contains(targetGameID) {
                    summary.touchedGameIDs.append(targetGameID)
                }
                stagedClipIDs.append(clipID)
                summary.addedCount += 1
                save()
            } catch {
                print("Commit staged import error: \(error.localizedDescription)")
            }
        }

        // Remove temp copies now that every clip is saved in videos/
        cleanupStagedImports(allStaged)

        // Process & auto-sync all filed clips sequentially with live progress banner
        let count = stagedClipIDs.count
        for (idx, clipID) in stagedClipIDs.enumerated() {
            if count > 1 {
                batchQueueStatus = "Processing clip \(idx + 1) of \(count) — keep this open"
                batchQueueProgress = Double(idx) / Double(count)
            } else {
                batchQueueStatus = nil
                batchQueueProgress = nil
            }
            await processClipOnDevice(clipID: clipID)
            if count > 1 && idx + 1 < count && autoSyncToBNSN && hasBNSNConnection {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }

        if count > 1 {
            batchQueueProgress = 1.0
            batchQueueStatus = "All \(count) clips are in."
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if self.batchQueueStatus == "All \(count) clips are in." {
                    self.batchQueueStatus = nil
                    self.batchQueueProgress = nil
                }
            }
        } else {
            batchQueueStatus = nil
            batchQueueProgress = nil
        }

        return summary
    }

    /// Finds an ongoing, non-historical game matching the detected opponent name and ball count (so future replays auto-file into it).
    func findMatchingLiveGame(opponentName: String?, ballCount: Int) -> CroquetGame? {
        guard let opp = opponentName?.trimmingCharacters(in: .whitespacesAndNewlines), !opp.isEmpty else {
            return nil
        }
        let selfNames: Set<String> = ["dave", "david", "you"]
        return games.first { g in
            guard g.status == .ongoing && g.isHistorical != true else { return false }
            let gameOpponents = g.players
                .map(\.playerName)
                .filter { !selfNames.contains($0.lowercased()) }
            let matchesName = gameOpponents.contains { OnDeviceHUDAnalyzer.namesRoughlyMatch($0, opp) }
                || g.title.localizedCaseInsensitiveContains(opp)
            guard matchesName else { return false }
            if ballCount > 0 && !g.players.isEmpty {
                return g.players.count == ballCount
            }
            return true
        }
    }

    /// Creates a new game pre-populated from a detected video segment, with automatic date + opponent naming and `#2` same-day numbering.
    @discardableResult
    func createGame(from segment: OnDeviceHUDAnalyzer.MultiGameSegment, date: Date = Date()) -> CroquetGame {
        let players: [PlayerBall] = segment.detectedPlayers.map { dp in
            PlayerBall(playerName: dp.playerName, ballColor: dp.ballColor, teamName: dp.teamName)
        }
        let existingTitles = games.map(\.title)
        let title = CroquetGame.uniqueDefaultTitle(players: players, date: date, existingTitles: existingTitles)
        let uniqueNames = Set(players.map { $0.playerName.lowercased() })
        let fmt: GameFormat = (players.count == 4 && uniqueNames.count == 2)
            ? .freeForAllTwoBall
            : (players.count == 2 ? .headToHead : .freeForAllOneBall)
        let game = CroquetGame(
            title: title,
            format: fmt,
            courseName: "Auto-Detect",
            isRated: false,
            status: .ongoing,
            players: players,
            currentTurnColor: players.sorted { $0.ballColor.orderIndex < $1.ballColor.orderIndex }.first?.ballColor,
            createdAt: date,
            updatedAt: date
        )
        addGame(game)
        return game
    }

    /// Imports video(s) from the Home screen:
    /// - Splits multi-game recordings losslessly into one clip per game (`#505`)
    /// - Auto-files each clip into its matching active game, or creates a new date + opponent (`#2`) game!
    @discardableResult
    func importVideosAutoRouting(from items: [PhotosPickerItem]) async -> ImportSummary {
        await importVideos(from: items, into: nil)
    }

    @discardableResult
    func importVideos(from items: [PhotosPickerItem], into preferredGameID: UUID?) async -> ImportSummary {
        var summary = ImportSummary()
        guard !items.isEmpty else { return summary }

        if let gid = preferredGameID {
            await backfillHashesIfNeeded(for: gid)
        }

        let totalSelected = items.count
        var stagedClipIDs: [UUID] = []

        batchQueueStatus = totalSelected > 1
            ? "Preparing \(totalSelected) videos — checking for multiple games…"
            : "Checking recording & matching game…"
        batchQueueProgress = 0.05

        let videosDir = rootDirectory.appendingPathComponent("videos", isDirectory: true)
        try? FileManager.default.createDirectory(at: videosDir, withIntermediateDirectories: true)

        for (offset, item) in items.enumerated() {
            do {
                if let assetID = item.itemIdentifier,
                   let existing = clips.first(where: { $0.photoAssetIdentifier == assetID }) {
                    let gameSuffix = (preferredGameID != nil && existing.gameID == preferredGameID)
                        ? ""
                        : " (in \(game(for: existing.gameID)?.title ?? "another game"))"
                    summary.skippedDuplicateLabels.append("\(existing.label)\(gameSuffix)")
                    continue
                }

                guard let movie = try await item.loadTransferable(type: ImportedMovieFile.self) else { continue }
                let sourceURL = movie.url
                let ext = sourceURL.pathExtension.isEmpty ? "mp4" : sourceURL.pathExtension

                let sourceHash = await Task.detached(priority: .userInitiated) {
                    Self.sha256Hex(of: sourceURL)
                }.value

                if let sourceHash,
                   let existing = clips.first(where: { $0.contentHash == sourceHash }) {
                    try? FileManager.default.removeItem(at: sourceURL)
                    let gameSuffix = (preferredGameID != nil && existing.gameID == preferredGameID)
                        ? ""
                        : " (in \(game(for: existing.gameID)?.title ?? "another game"))"
                    summary.skippedDuplicateLabels.append("\(existing.label)\(gameSuffix)")
                    continue
                }

                // Detect whether this recording contains 1 game or multiple games (#505)
                let segments = await OnDeviceHUDAnalyzer.detectMultiGameSegments(videoURL: sourceURL) { status in
                    Task { @MainActor [weak self] in
                        self?.batchQueueStatus = status
                    }
                }

                let baseDate = Date()
                if segments.count > 1 {
                    // Multi-game recording: losslessly split into one clip per game (#505)
                    summary.splitRecordingCount += 1
                    for (segIdx, seg) in segments.enumerated() {
                        let clipID = UUID()
                        let relVideo = "videos/\(clipID.uuidString).\(ext)"
                        let destURL = rootDirectory.appendingPathComponent(relVideo)
                        batchQueueStatus = "Splitting game \(segIdx + 1) of \(segments.count)…"
                        _ = try await processor.trimVideoLosslessly(
                            sourceURL: sourceURL,
                            startTime: seg.startTime,
                            endTime: seg.endTime,
                            outputURL: destURL
                        )
                        let segHash = await Task.detached(priority: .userInitiated) {
                            Self.sha256Hex(of: destURL)
                        }.value

                        let targetGame: CroquetGame = {
                            if let matched = findMatchingLiveGame(opponentName: seg.opponentName, ballCount: seg.allBalls.count) {
                                return matched
                            }
                            return createGame(from: seg, date: baseDate.addingTimeInterval(seg.startTime))
                        }()

                        let oppTag = (seg.opponentName?.uppercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "OPPONENT"
                        let clipLabel = "(game \(segIdx + 1) against \(oppTag))"
                        let clip = ReplayClip(
                            id: clipID,
                            gameID: targetGame.id,
                            label: clipLabel,
                            originalFilename: "Game\(segIdx + 1)_\(oppTag).\(ext)",
                            localVideoRelativePath: relVideo,
                            artifactsFolderRelativePath: "artifacts/\(clipID.uuidString)",
                            contentHash: segHash,
                            photoAssetIdentifier: segIdx == 0 ? item.itemIdentifier : nil,
                            importedAt: baseDate.addingTimeInterval(seg.startTime),
                            state: .imported
                        )
                        clips.insert(clip, at: 0)
                        progressByClip[clipID] = "Waiting in queue…"
                        if let gIdx = games.firstIndex(where: { $0.id == targetGame.id }) {
                            games[gIdx].replayIDs.append(clipID)
                            games[gIdx].updatedAt = Date()
                        }
                        if !summary.touchedGameIDs.contains(targetGame.id) {
                            summary.touchedGameIDs.append(targetGame.id)
                        }
                        stagedClipIDs.append(clipID)
                        summary.addedCount += 1
                        save()
                    }
                    try? FileManager.default.removeItem(at: sourceURL)
                } else {
                    // Single-game recording: route to preferredGameID, matching live game, or new named game
                    let seg = segments.first ?? OnDeviceHUDAnalyzer.MultiGameSegment(startTime: 0, endTime: 0, opponentName: nil, meBalls: [], otherBalls: [])
                    let targetGame: CroquetGame = {
                        if let gid = preferredGameID, let existing = game(for: gid) {
                            return existing
                        }
                        if let matched = findMatchingLiveGame(opponentName: seg.opponentName, ballCount: seg.allBalls.count) {
                            return matched
                        }
                        return createGame(from: seg, date: baseDate)
                    }()

                    let clipID = UUID()
                    let relVideo = "videos/\(clipID.uuidString).\(ext)"
                    let destURL = rootDirectory.appendingPathComponent(relVideo)
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        try FileManager.default.removeItem(at: destURL)
                    }
                    try FileManager.default.moveItem(at: sourceURL, to: destURL)

                    let existingCount = clips(for: targetGame.id).count
                    let clip = ReplayClip(
                        id: clipID,
                        gameID: targetGame.id,
                        label: "Clip \(existingCount + 1)",
                        originalFilename: "Recording_\(existingCount + 1 + offset).\(ext)",
                        localVideoRelativePath: relVideo,
                        artifactsFolderRelativePath: "artifacts/\(clipID.uuidString)",
                        contentHash: sourceHash,
                        photoAssetIdentifier: item.itemIdentifier,
                        state: .imported
                    )

                    clips.insert(clip, at: 0)
                    progressByClip[clipID] = "Waiting in queue…"
                    if let gIdx = games.firstIndex(where: { $0.id == targetGame.id }) {
                        games[gIdx].replayIDs.append(clipID)
                        games[gIdx].updatedAt = Date()
                    }
                    if !summary.touchedGameIDs.contains(targetGame.id) {
                        summary.touchedGameIDs.append(targetGame.id)
                    }
                    stagedClipIDs.append(clipID)
                    summary.addedCount += 1
                    save()
                }
            } catch {
                print("Import error: \(error.localizedDescription)")
            }
        }

        // Phase 2: Process (and auto-sync if At Laptop mode) each staged clip one by one with live banner (#451)
        let count = stagedClipIDs.count
        for (idx, clipID) in stagedClipIDs.enumerated() {
            if count > 1 {
                batchQueueStatus = "Clip \(idx + 1) of \(count) — keep this open"
                batchQueueProgress = Double(idx) / Double(count)
            } else {
                batchQueueStatus = nil
                batchQueueProgress = nil
            }
            await processClipOnDevice(clipID: clipID)
            if count > 1 && idx + 1 < count && autoSyncToBNSN && hasBNSNConnection {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }

        if count > 1 {
            batchQueueProgress = 1.0
            batchQueueStatus = "All \(count) clips are in."
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if self.batchQueueStatus == "All \(count) clips are in." {
                    self.batchQueueStatus = nil
                    self.batchQueueProgress = nil
                }
            }
        } else {
            batchQueueStatus = nil
            batchQueueProgress = nil
        }

        return summary
    }

    private func backfillHashesIfNeeded(for gameID: UUID) async {
        let missing = clips.filter { $0.gameID == gameID && $0.contentHash == nil }
        guard !missing.isEmpty else { return }
        var updatedAny = false
        for clip in missing {
            let url = videoURL(for: clip)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let hash = await Task.detached(priority: .utility) {
                Self.sha256Hex(of: url)
            }.value
            if let hash, let idx = clips.firstIndex(where: { $0.id == clip.id }) {
                clips[idx].contentHash = hash
                updatedAny = true
            }
        }
        if updatedAny { save() }
    }

    /// Streams a file in 1 MB chunks to compute a SHA-256 hex digest with minimal memory overhead.
    nonisolated static func sha256Hex(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1_048_576
        while true {
            guard let data = try? handle.read(upToCount: chunkSize), !data.isEmpty else { break }
            hasher.update(data: data)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func processClipOnDevice(clipID: UUID) async {
        guard let idx = clips.firstIndex(where: { $0.id == clipID }) else { return }
        clips[idx].state = .processingVideo
        clips[idx].errorMessage = nil
        progressByClip[clipID] = "Starting on-device video pass…"
        save()

        let vidURL = videoURL(for: clips[idx])
        let outURL = artifactsURL(for: clips[idx])

        do {
            var artifacts = try await processor.processReplay(videoURL: vidURL, outputDir: outURL) { status in
                Task { @MainActor [weak self] in
                    self?.progressByClip[clipID] = status
                }
            }

            // Run native Swift port of croquet_scan.py (Apple Vision OCR + HUD reader — zero AI!)
            if let freshIdx = clips.firstIndex(where: { $0.id == clipID }),
               let parentGame = game(for: clips[freshIdx].gameID) {
                let mapURLs = artifacts.mapImageNames.map { outURL.appendingPathComponent($0) }
                let mapWindows = Array(zip(artifacts.mapWindowStarts, artifacts.mapWindowEnds))
                let hudScan = await OnDeviceHUDAnalyzer.analyze(
                    videoURL: vidURL,
                    duration: artifacts.durationSeconds,
                    sounds: artifacts.sounds,
                    mapImageURLs: mapURLs,
                    mapWindows: mapWindows,
                    game: parentGame
                ) { status in
                    Task { @MainActor [weak self] in
                        self?.progressByClip[clipID] = status
                    }
                }

                // For muted recordings (0 audio sounds), generate closeups from visual HUD moments
                if artifacts.closeupImageNames.isEmpty && !hudScan.visualMomentTimes.isEmpty {
                    progressByClip[clipID] = "Building visual close-ups (muted clip)…"
                    if let visualSheets = try? await processor.buildVisualCloseupSheets(
                        videoURL: vidURL,
                        moments: hudScan.visualMomentTimes,
                        duration: artifacts.durationSeconds,
                        outputDir: outURL
                    ) {
                        artifacts.closeupImageNames = visualSheets
                    }
                }

                clips[freshIdx].artifacts = artifacts

                if aiProvider == .onDeviceHUD || aiProvider == .bnsnServer {
                    let result = OnDeviceHUDAnalyzer.buildAnalysisResult(
                        from: hudScan,
                        game: parentGame,
                        artifacts: artifacts
                    )
                    clips[freshIdx].analysis = result
                    clips[freshIdx].state = .complete
                    clips[freshIdx].needsSync = true
                    progressByClip[clipID] = nil

                    if let gIdx = games.firstIndex(where: { $0.id == parentGame.id }) {
                        var updatedGame = applyDetectedGameInfo(from: result, to: games[gIdx])
                        updatedGame = PoisonCroquetRules.apply(shots: result.shots, to: updatedGame)
                        games[gIdx] = updatedGame
                    }
                    save()

                    // Optional automatic per-clip sync right after on-device processing finishes (always includes raw video)
                    if autoSyncToBNSN && hasBNSNConnection {
                        _ = try? await syncSingleClipToBNSN(clipID: clipID)
                    }
                } else {
                    clips[freshIdx].state = .videoReady
                    progressByClip[clipID] = nil
                    save()

                    if autoRunAIOnImport && (aiProvider == .gemini || aiProvider == .claude) && !activeAPIKey.isEmpty {
                        await runAIAnalysis(clipID: clipID)
                    }
                }
            }
        } catch {
            if let freshIdx = clips.firstIndex(where: { $0.id == clipID }) {
                clips[freshIdx].state = .failed
                clips[freshIdx].errorMessage = error.localizedDescription
                progressByClip[clipID] = nil
                save()
            }
        }
    }

    func runAIAnalysis(clipID: UUID) async {
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              let game = game(for: clips[idx].gameID) else { return }

        // If set to On-Device Scanner (Zero AI), re-run the native croquet_scan HUD analyzer instead of calling Gemini/Claude
        if aiProvider == .onDeviceHUD || aiProvider == .bnsnServer {
            await processClipOnDevice(clipID: clipID)
            return
        }

        clips[idx].state = .analyzingAI
        clips[idx].errorMessage = nil
        progressByClip[clipID] = "Analyzing shots with \(aiProvider.rawValue)…"
        save()

        let clipSnapshot = clips[idx]
        let outURL = artifactsURL(for: clipSnapshot)

        do {
            let result = try await analyzer.analyze(
                game: game,
                clip: clipSnapshot,
                artifactsDir: outURL,
                provider: aiProvider,
                apiKey: activeAPIKey
            )
            if let freshIdx = clips.firstIndex(where: { $0.id == clipID }) {
                clips[freshIdx].analysis = result
                clips[freshIdx].state = .complete
                progressByClip[clipID] = nil

                // Automatically populate detected game info (players, ball colors, course, format, title)
                // and then update the parent game's running state
                if let gIdx = games.firstIndex(where: { $0.id == game.id }) {
                    games[gIdx] = applyDetectedGameInfo(from: result, to: games[gIdx])
                    games[gIdx] = PoisonCroquetRules.apply(shots: result.shots, to: games[gIdx])
                }
                save()
            }
        } catch {
            if let freshIdx = clips.firstIndex(where: { $0.id == clipID }) {
                clips[freshIdx].state = .videoReady
                clips[freshIdx].errorMessage = error.localizedDescription
                progressByClip[clipID] = nil
                save()
            }
        }
    }

    func generateZoomStrip(clipID: UUID, at timestamp: Double) async -> String? {
        guard let idx = clips.firstIndex(where: { $0.id == clipID }) else { return nil }
        let vidURL = videoURL(for: clips[idx])
        let outURL = artifactsURL(for: clips[idx])
        do {
            let name = try await processor.generateZoomStrip(videoURL: vidURL, outputDir: outURL, at: timestamp)
            if let freshIdx = clips.firstIndex(where: { $0.id == clipID }) {
                var zooms = clips[freshIdx].artifacts?.zoomImageNames ?? []
                if !zooms.contains(name) {
                    zooms.insert(name, at: 0)
                    clips[freshIdx].artifacts?.zoomImageNames = zooms
                    save()
                }
            }
            return name
        } catch {
            return nil
        }
    }

    func confirmShot(clipID: UUID, shotID: UUID, updatedAction: String? = nil) {
        guard let cIdx = clips.firstIndex(where: { $0.id == clipID }),
              var analysis = clips[cIdx].analysis,
              let sIdx = analysis.shots.firstIndex(where: { $0.id == shotID }) else { return }

        analysis.shots[sIdx].confidence = .confirmed
        analysis.shots[sIdx].checkReason = nil
        if let text = updatedAction, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            analysis.shots[sIdx].actionSummary = text
        }
        analysis.shots = PoisonCroquetRules.validateAndAnnotate(analysis.shots, initialGame: game(for: clips[cIdx].gameID))
        clips[cIdx].analysis = analysis
        clips[cIdx].needsSync = true
        save()
    }

    /// Saves Dave's optional "What to look for" note on a clip locally (survives retries) and patches `bnsn.online` if already synced (#518).
    func updateClipLookForNote(clipID: UUID, note: String) async {
        guard let cIdx = clips.firstIndex(where: { $0.id == clipID }) else { return }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        clips[cIdx].lookForNote = trimmed.isEmpty ? nil : trimmed
        let serverID = clips[cIdx].serverReplayID
        let fallbackSummary = clips[cIdx].analysis?.summary
        if serverID == nil {
            clips[cIdx].needsSync = true
        }
        save()

        if let rid = serverID, hasBNSNConnection {
            do {
                try await bnsnCloudService.patchReplayLookForNote(
                    serverReplayID: rid,
                    lookForNote: trimmed,
                    fallbackSummary: fallbackSummary
                )
            } catch {
                // Keep marked for sync if patch failed so it retries cleanly
                if let idx = clips.firstIndex(where: { $0.id == clipID }) {
                    clips[idx].needsSync = true
                    save()
                }
            }
        }
    }

    private func applyDetectedGameInfo(from result: ReplayAnalysisResult, to game: CroquetGame) -> CroquetGame {
        var updated = game
        let wasEmptyRoster = updated.players.isEmpty
        let detected = result.detectedGameInfo

        // Respect manual edits / Swap Balls (#376): never overwrite player names or ball colors once Dave locked them
        if updated.playersLockedByUser != true {
            var detectedPlayers = detected?.players ?? []
            if detectedPlayers.isEmpty {
                var seenColors: Set<BallColor> = []
                for shot in result.shots where !seenColors.contains(shot.ballColor) {
                    seenColors.insert(shot.ballColor)
                    let cleanName = shot.playerName.caseInsensitiveCompare("YOU") == .orderedSame ? "Dave" : shot.playerName
                    if !cleanName.isEmpty && cleanName.caseInsensitiveCompare(shot.ballColor.displayName) != .orderedSame {
                        detectedPlayers.append(DetectedPlayerInfo(
                            playerName: cleanName,
                            ballColor: shot.ballColor,
                            teamName: nil,
                            nextWicket: shot.clearedWickets.first,
                            isPoison: shot.isPoisonBall
                        ))
                    }
                }
            }

            for dp in detectedPlayers {
                if let existingIdx = updated.players.firstIndex(where: { $0.ballColor == dp.ballColor }) {
                    let currentName = updated.players[existingIdx].playerName
                    if currentName.isEmpty || currentName.caseInsensitiveCompare(dp.ballColor.displayName) == .orderedSame {
                        updated.players[existingIdx].playerName = dp.playerName
                    }
                    if updated.players[existingIdx].teamName == nil, let team = dp.teamName {
                        updated.players[existingIdx].teamName = team
                    }
                } else {
                    var newPlayer = PlayerBall(
                        playerName: dp.playerName,
                        ballColor: dp.ballColor,
                        teamName: dp.teamName
                    )
                    if let w = dp.nextWicket, w >= 1 {
                        newPlayer.nextWicket = w
                    }
                    if let poison = dp.isPoison {
                        newPlayer.isPoison = poison
                    }
                    updated.players.append(newPlayer)
                }
            }
        }

        if let course = detected?.courseName, !course.isEmpty,
           (updated.courseName.isEmpty || updated.courseName == "Auto-Detect") {
            updated.courseName = course
        }

        if wasEmptyRoster {
            let uniqueNames = Set(updated.players.map { $0.playerName.lowercased() })
            if let format = detected?.format {
                updated.format = format
            } else if updated.players.count == 4 && uniqueNames.count == 2 {
                updated.format = .freeForAllTwoBall
            } else if updated.players.count == 2 {
                updated.format = .headToHead
            }
        }

        if wasEmptyRoster, let rated = detected?.isRated {
            updated.isRated = rated
        }

        if CroquetGame.isPlaceholderTitle(updated.title) {
            if !updated.players.isEmpty {
                let otherTitles = games.filter { $0.id != updated.id }.map(\.title)
                updated.title = CroquetGame.uniqueDefaultTitle(
                    players: updated.orderedPlayers,
                    date: updated.createdAt,
                    existingTitles: otherTitles
                )
            } else if let suggested = detected?.suggestedTitle, !suggested.isEmpty {
                updated.title = suggested
            }
        }

        if updated.currentTurnColor == nil {
            updated.currentTurnColor = updated.orderedPlayers.first?.ballColor
        }

        return updated
    }

    func deleteClip(_ clip: ReplayClip) {
        deleteClipFiles(clip)
        clips.removeAll { $0.id == clip.id }
        if let gIdx = games.firstIndex(where: { $0.id == clip.gameID }) {
            games[gIdx].replayIDs.removeAll { $0 == clip.id }
        }
        save()
    }

    private func deleteClipFiles(_ clip: ReplayClip) {
        try? FileManager.default.removeItem(at: videoURL(for: clip))
        try? FileManager.default.removeItem(at: artifactsURL(for: clip))
    }

    // MARK: - On-Device ZIP Export (Auto-Splits > 400 MB)

    /// Packages all screen recordings (and optionally contact sheets + reports) for a single game.
    /// Automatically splits into multiple standalone `.zip` files if total size exceeds 400 MB.
    func exportGameZip(gameID: UUID, includeArtifacts: Bool = true) async throws -> [URL] {
        guard let game = game(for: gameID) else {
            throw ZipPackager.ZipError.emptyArchive
        }
        let gameClips = clips(for: gameID).reversed() // oldest -> newest order
        let folderName = ZipPackager.sanitizeFilename(game.title)
        let entries = buildZipEntries(for: game, clips: Array(gameClips), folderPrefix: folderName, includeArtifacts: includeArtifacts)

        let timestamp = Self.exportDateStamp()
        let suffix = includeArtifacts ? "Bundle" : "Recordings"
        let baseName = "PCSN_\(folderName)_\(suffix)_\(timestamp)"
        let tempDir = FileManager.default.temporaryDirectory

        let limitBytes = maxZipPartBytes
        return try await Task.detached(priority: .userInitiated) {
            try ZipPackager.createSplitZips(
                entries: entries,
                directory: tempDir,
                baseName: baseName,
                maxPartBytes: limitBytes
            )
        }.value
    }

    /// Packages ALL screen recordings across ALL games into one or more `.zip` archives (split at `maxZipPartMB`).
    func exportAllRecordingsZip(includeArtifacts: Bool = false) async throws -> [URL] {
        var entries: [ZipPackager.Entry] = []
        for game in games {
            let gameClips = Array(clips(for: game.id).reversed())
            guard !gameClips.isEmpty else { continue }
            let folder = ZipPackager.sanitizeFilename(game.title)
            entries.append(contentsOf: buildZipEntries(for: game, clips: gameClips, folderPrefix: folder, includeArtifacts: includeArtifacts))
        }

        let timestamp = Self.exportDateStamp()
        let suffix = includeArtifacts ? "All_Games_Full" : "All_Recordings"
        let baseName = "PCSN_\(suffix)_\(timestamp)"
        let tempDir = FileManager.default.temporaryDirectory
        let limitBytes = maxZipPartBytes

        return try await Task.detached(priority: .userInitiated) {
            try ZipPackager.createSplitZips(
                entries: entries,
                directory: tempDir,
                baseName: baseName,
                maxPartBytes: limitBytes
            )
        }.value
    }

    private func buildZipEntries(
        for game: CroquetGame,
        clips: [ReplayClip],
        folderPrefix: String,
        includeArtifacts: Bool
    ) -> [ZipPackager.Entry] {
        var entries: [ZipPackager.Entry] = []
        let fm = FileManager.default

        if includeArtifacts, let gameJSON = try? JSONEncoder().encode(game) {
            entries.append(ZipPackager.Entry(archivePath: "\(folderPrefix)/game_state.json", data: gameJSON))
        }

        for (index, clip) in clips.enumerated() {
            let vidURL = videoURL(for: clip)
            let ext = vidURL.pathExtension.isEmpty ? "mp4" : vidURL.pathExtension
            let safeClip = ZipPackager.sanitizeFilename(clip.label)
            let numPrefix = String(format: "%02d", index + 1)

            if fm.fileExists(atPath: vidURL.path) {
                entries.append(ZipPackager.Entry(
                    archivePath: "\(folderPrefix)/\(numPrefix)_\(safeClip).\(ext)",
                    fileURL: vidURL
                ))
            }

            if includeArtifacts {
                let artDir = artifactsURL(for: clip)
                if let items = try? fm.contentsOfDirectory(at: artDir, includingPropertiesForKeys: nil) {
                    for file in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                        entries.append(ZipPackager.Entry(
                            archivePath: "\(folderPrefix)/\(numPrefix)_\(safeClip)_analysis/\(file.lastPathComponent)",
                            fileURL: file
                        ))
                    }
                }
                if let reportData = PCSNPrepFormatter.markdownReport(game: game, clip: clip).data(using: .utf8) {
                    entries.append(ZipPackager.Entry(
                        archivePath: "\(folderPrefix)/\(numPrefix)_\(safeClip)_analysis/report.md",
                        data: reportData
                    ))
                }
            }
        }
        return entries
    }

    private static func exportDateStamp() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmm"
        return df.string(from: Date())
    }

    // MARK: - BNSN Cloud (bnsn.online Website v0.216)

    func refreshPCSNBroadcasts() async {
        guard hasBNSNConnection else {
            pcsnBroadcasts = []
            pcsnCloudGames = []
            cloudError = nil
            return
        }
        isLoadingBroadcasts = true
        cloudError = nil
        do {
            pcsnBroadcasts = try await bnsnCloudService.fetchBroadcasts(network: "PCSN")
            // Also fetch v0.217 PCSN Cloud Games if v0.217 is installed (ignore 404 while still on v0.216)
            if let gamesList = try? await bnsnCloudService.fetchPCSNGames() {
                pcsnCloudGames = gamesList
            }
            if let chats = try? await bnsnCloudService.fetchChatNames() {
                availableChats = chats
            }
        } catch {
            cloudError = error.localizedDescription
        }
        isLoadingBroadcasts = false
    }

    /// Syncs a single replay clip (scan data + raw replay video) to `bnsn.online` without re-uploading other clips.
    @discardableResult
    func syncSingleClipToBNSN(
        clipID: UUID,
        includeRawVideo: Bool = true,
        onUploadFraction: (@MainActor (Double) -> Void)? = nil
    ) async throws -> String {
        guard let cIdx = clips.firstIndex(where: { $0.id == clipID }),
              let gIdx = games.firstIndex(where: { $0.id == clips[cIdx].gameID }) else {
            throw BNSNCloudService.CloudError.invalidPayload("Clip or game not found")
        }

        syncingClipIDs.insert(clipID)
        uploadProgressByClip[clipID] = 0.02
        progressByClip[clipID] = "Preparing upload…"
        defer {
            syncingClipIDs.remove(clipID)
            uploadProgressByClip[clipID] = nil
            progressByClip[clipID] = nil
        }

        // Ensure parent game exists on bnsn.online (idempotent via local_id)
        let serverGameID: Int
        if let existingGID = games[gIdx].serverGameID {
            serverGameID = existingGID
        } else {
            let cloudGame = try await bnsnCloudService.upsertPCSNGame(games[gIdx])
            games[gIdx].serverGameID = cloudGame.id
            serverGameID = cloudGame.id
        }

        let handPlayers = (games[gIdx].playersLockedByUser == true && games[gIdx].playersHandSetAt != nil) ? games[gIdx].orderedPlayers : nil
        try? await bnsnCloudService.mergeAndSavePCSNGameJSON(
            serverGameID: serverGameID,
            turnColor: games[gIdx].currentTurnColor,
            handPlayers: handPlayers,
            handSetAt: games[gIdx].playersHandSetAt
        )

        let orderedClips = Array(clips(for: games[gIdx].id).reversed())
        let clipOrder = (orderedClips.firstIndex(where: { $0.id == clipID }) ?? 0) + 1
        let clip = clips[cIdx]

        // Per Website #195: only pass explicit game on initial creation or if clip was moved locally
        let shouldSendGame = (clip.serverReplayID == nil) || (clip.serverGameID != serverGameID)
        let cloudReplay = try await bnsnCloudService.upsertPCSNReplay(
            clip: clip,
            game: games[gIdx],
            explicitServerGameID: shouldSendGame ? serverGameID : nil
        )
        if shouldSendGame, clip.serverReplayID != nil, cloudReplay.gameID != serverGameID {
            try? await bnsnCloudService.patchReplayGame(serverReplayID: cloudReplay.id, serverGameID: serverGameID)
        }

        // Save versioned /save JSON (Website v0.225 fields)
        if let shotsDict = BNSNCloudService.buildShotsJSONObject(game: games[gIdx], clip: clip, clipOrder: clipOrder) {
            try? await bnsnCloudService.savePCSNReplayJSON(serverReplayID: cloudReplay.id, content: shotsDict)
        }

        // Upload scan files + optional raw video (skip raw video if already uploaded!)
        var files: [(name: String, data: Data, mimeType: String)] = []
        if let md = PCSNPrepFormatter.markdownReport(game: games[gIdx], clip: clip).data(using: .utf8) {
            files.append(("report.md", md, "text/markdown"))
        }
        if let shotsData = BNSNCloudService.buildShotsJSONData(game: games[gIdx], clip: clip, clipOrder: clipOrder) {
            files.append(("shots.json", shotsData, "application/json"))
        }
        let artDir = artifactsURL(for: clip)
        if let items = try? FileManager.default.contentsOfDirectory(at: artDir, includingPropertiesForKeys: nil) {
            for file in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = file.pathExtension.lowercased()
                guard ["jpg", "jpeg", "png", "csv", "json"].contains(ext),
                      let data = try? Data(contentsOf: file) else { continue }
                let mime = (ext == "jpg" || ext == "jpeg") ? "image/jpeg" : (ext == "png" ? "image/png" : "text/plain")
                files.append((file.lastPathComponent, data, mime))
            }
        }

        let uploadingVideoNow = includeRawVideo && (clip.lastSyncedRawVideo != true)
        if uploadingVideoNow {
            let vidURL = videoURL(for: clip)
            if let vidData = try? Data(contentsOf: vidURL) {
                let ext = vidURL.pathExtension.isEmpty ? "mp4" : vidURL.pathExtension
                let safeName = ZipPackager.sanitizeFilename(clip.label) + ".\(ext)"
                files.append((safeName, vidData, ext.lowercased() == "mov" ? "video/quicktime" : "video/mp4"))
            }
        }

        if !files.isEmpty {
            progressByClip[clipID] = "Uploading replay (0%)…"
            uploadProgressByClip[clipID] = 0.05
            try await bnsnCloudService.uploadPCSNReplayFiles(
                serverReplayID: cloudReplay.id,
                note: "iPhone PCSN Studio: \(clip.label)",
                files: files,
                onProgress: { pct, sent, total in
                    Task { @MainActor [weak self] in
                        self?.uploadProgressByClip[clipID] = pct
                        let sentMB = Double(sent) / (1024.0 * 1024.0)
                        let totalMB = Double(total) / (1024.0 * 1024.0)
                        let pctInt = Int((pct * 100.0).rounded())
                        self?.progressByClip[clipID] = String(format: "Uploading %d%% (%.1f / %.1f MB)…", pctInt, sentMB, totalMB)
                        onUploadFraction?(pct)
                    }
                },
                onRetryStatus: { status in
                    Task { @MainActor [weak self] in
                        self?.progressByClip[clipID] = status
                    }
                }
            )
            uploadProgressByClip[clipID] = 1.0
            progressByClip[clipID] = nil
        }

        if let freshIdx = clips.firstIndex(where: { $0.id == clipID }) {
            clips[freshIdx].serverReplayID = cloudReplay.id
            clips[freshIdx].serverGameID = cloudReplay.gameID ?? serverGameID
            clips[freshIdx].serverAutoMatchNote = cloudReplay.autoMatch?.why
            clips[freshIdx].lastSyncedAt = Date()
            clips[freshIdx].needsSync = false
            if uploadingVideoNow {
                clips[freshIdx].lastSyncedRawVideo = true
            }
        }
        save()
        return "Synced \(clip.label) → R\(cloudReplay.id) (Game #\(serverGameID))."
    }

    /// Smart incremental game sync: uploads unsynced or changed clips + their raw replay videos unless `forceAll` is true.
    func syncGameToBNSN(gameID: UUID, includeRawVideos: Bool = true, forceAll: Bool = false) async throws -> String {
        guard let gIdx = games.firstIndex(where: { $0.id == gameID }) else {
            throw BNSNCloudService.CloudError.invalidPayload("Game not found")
        }
        let cloudGame = try await bnsnCloudService.upsertPCSNGame(games[gIdx])
        games[gIdx].serverGameID = cloudGame.id
        save()

        let handPlayers = (games[gIdx].playersLockedByUser == true && games[gIdx].playersHandSetAt != nil) ? games[gIdx].orderedPlayers : nil
        try? await bnsnCloudService.mergeAndSavePCSNGameJSON(
            serverGameID: cloudGame.id,
            turnColor: games[gIdx].currentTurnColor,
            handPlayers: handPlayers,
            handSetAt: games[gIdx].playersHandSetAt
        )

        let allClips = Array(clips(for: gameID).reversed())
        let toSync = allClips.filter { clip in
            if forceAll { return true }
            if !clip.isSyncedToCloud { return true }
            if includeRawVideos && clip.lastSyncedRawVideo != true { return true }
            return false
        }

        if toSync.isEmpty {
            await refreshPCSNBroadcasts()
            return "All \(allClips.count) clip\(allClips.count == 1 ? "" : "s") already synced to Game #\(cloudGame.id)."
        }

        var failedLabels: [String] = []
        let total = toSync.count
        for (idx, clip) in toSync.enumerated() {
            batchQueueStatus = total > 1
                ? "Uploading clip \(idx + 1) of \(total) (\(clip.label)) — keep this open"
                : "Uploading \(clip.label) — keep this open"
            batchQueueProgress = Double(idx) / Double(max(1, total))
            do {
                _ = try await syncSingleClipToBNSN(
                    clipID: clip.id,
                    includeRawVideo: includeRawVideos,
                    onUploadFraction: { [weak self] frac in
                        self?.batchQueueProgress = (Double(idx) + frac) / Double(max(1, total))
                    }
                )
            } catch {
                progressByClip[clip.id] = nil
                uploadProgressByClip[clip.id] = nil
                failedLabels.append("\(clip.label): \(error.localizedDescription)")
            }
            if idx + 1 < total {
                // Polite breather between clips to stay comfortably under nginx rate limits (#471)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        batchQueueStatus = nil
        batchQueueProgress = nil
        await refreshPCSNBroadcasts()

        if !failedLabels.isEmpty {
            throw BNSNCloudService.CloudError.invalidPayload("Some clips could not sync (tap NOT SYNCED to retry): \(failedLabels.joined(separator: "; "))")
        }
        let skipped = allClips.count - total
        let skipNote = skipped > 0 ? " (\(skipped) already up to date)" : ""
        return "Synced \(total) clip\(total == 1 ? "" : "s") to Game #\(cloudGame.id)\(skipNote)."
    }

    /// Syncs a clip + its raw video first (per Website #197), then sends a handoff message to the chosen chat on `bnsn.online`.
    func sendClipToChat(clipID: UUID, chatName: String, note: String) async throws -> String {
        _ = try await syncSingleClipToBNSN(clipID: clipID, includeRawVideo: true)
        guard let clip = clips.first(where: { $0.id == clipID }),
              let rid = clip.serverReplayID else {
            throw BNSNCloudService.CloudError.invalidPayload("Could not sync clip before sending to chat.")
        }
        let gameTitle = game(for: clip.gameID)?.title ?? "PCSN Match"
        let num = try await bnsnCloudService.sendToChat(
            to: chatName,
            message: note,
            subject: "\(gameTitle) — \(clip.label)",
            pcsnReplayID: rid,
            pcsnGameID: clip.serverGameID
        )
        return "Sent #\(num) to \(chatName). Open \(chatName) and say \"check your inbox\"."
    }

    func fetchBroadcastDetail(id: Int) async throws -> BNSNBroadcastDetail {
        try await bnsnCloudService.fetchBroadcastDetail(id: id)
    }

    func downloadCloudFile(_ file: BNSNCloudFile) async throws -> URL {
        let cacheDir = rootDirectory.appendingPathComponent("bnsn_cache", isDirectory: true)
        return try await bnsnCloudService.downloadFile(file, toCacheDir: cacheDir)
    }

    func refreshBNSNData() async {
        guard hasBNSNConnection else {
            bnsnBroadcasts = []
            bnsnClashReplays = []
            bnsnError = nil
            return
        }
        isLoadingBNSN = true
        bnsnError = nil
        do {
            async let replaysTask = bnsnCloudService.fetchClashReplays()
            async let broadcastsTask = bnsnCloudService.fetchBroadcasts(network: "BNSN")
            bnsnClashReplays = try await replaysTask
            bnsnBroadcasts = (try? await broadcastsTask) ?? []
        } catch {
            bnsnError = error.localizedDescription
        }
        isLoadingBNSN = false
    }

    func downloadClashReplayVideo(_ replay: BNSNClashReplay) async throws -> URL {
        let cacheDir = rootDirectory.appendingPathComponent("bnsn_replays_cache", isDirectory: true)
        return try await bnsnCloudService.downloadClashReplayVideo(replay, toCacheDir: cacheDir)
    }

    /// Uploads a clip's on-device scan bundle (`draft-log.md`, `sounds.csv`, contact sheets) to a PCSN Broadcast on `bnsn.online`.
    func uploadClipScanToBroadcast(clipID: UUID, broadcastID: Int) async throws {
        guard let clip = clips.first(where: { $0.id == clipID }),
              let game = game(for: clip.gameID) else {
            throw BNSNCloudService.CloudError.invalidPayload("Clip or game not found")
        }

        let artDir = artifactsURL(for: clip)
        var uploadFiles: [(name: String, data: Data, mimeType: String)] = []

        // Required by Website scan endpoint: draft-log.md
        let reportMD = PCSNPrepFormatter.markdownReport(game: game, clip: clip)
        if let mdData = reportMD.data(using: .utf8) {
            uploadFiles.append(("draft-log.md", mdData, "text/markdown"))
        }

        if let items = try? FileManager.default.contentsOfDirectory(at: artDir, includingPropertiesForKeys: nil) {
            for file in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = file.pathExtension.lowercased()
                guard ["jpg", "jpeg", "png", "csv", "json"].contains(ext) else { continue }
                guard let data = try? Data(contentsOf: file) else { continue }
                let mime = (ext == "jpg" || ext == "jpeg") ? "image/jpeg" : (ext == "png" ? "image/png" : "text/plain")
                uploadFiles.append((file.lastPathComponent, data, mime))
                if uploadFiles.count >= 28 { break } // Stay safely under Website's 30-file scan cap
            }
        }

        let note = "iPhone PCSN Studio scan: \(game.title) — \(clip.label)"
        try await bnsnCloudService.uploadScan(broadcastID: broadcastID, note: note, files: uploadFiles)
    }

    // MARK: - Sample Game Helper

    func loadSample2v2Game() {
        let sample = CroquetGame(
            title: "2v2 Lawn Match — Dave & Pete vs Mike VR & Bob",
            format: .teamsTwoVsTwo,
            courseName: "Dino Valley",
            isRated: false,
            status: .ongoing,
            players: [
                PlayerBall(playerName: "Mike VR", ballColor: .blue, teamName: "Team 1", nextWicket: 4, lastKnownPosition: "2 ft in front of wicket 4"),
                PlayerBall(playerName: "Dave", ballColor: .red, teamName: "Team 2", nextWicket: 5, lastKnownPosition: "4 ft from wicket 5"),
                PlayerBall(playerName: "Bob", ballColor: .black, teamName: "Team 1", nextWicket: 4, lastKnownPosition: "24 ft away"),
                PlayerBall(playerName: "Pete", ballColor: .yellow, teamName: "Team 2", nextWicket: 6, lastKnownPosition: "9 ft from Dave")
            ],
            currentTurnColor: .black,
            notes: "Sample ongoing 2v2 game — import a screen recording from Photos to run on-device analysis."
        )
        addGame(sample)
    }
}
