import Foundation

enum SoundKind: String, Codable {
    case sound = "SOUND"
    case chime = "CHIME"
}

struct SoundEvent: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var time: Double
    var kind: SoundKind
}

enum ShotConfidence: String, Codable {
    case sure = "SURE"
    case check = "CHECK"
    case confirmed = "CONFIRMED"
}

struct ShotEntry: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var shotNumber: Int
    var ballColor: BallColor
    var playerName: String
    var struckTime: Double
    var actionSummary: String
    var actionTime: Double?
    var stopTime: Double?
    var clearedWickets: [Int] = []
    var hitBalls: [BallColor] = []
    var hitDeadBall: Bool = false
    var hitTurnStake: Bool = false
    var hitPoisonStake: Bool = false
    var knockedOutBalls: [BallColor] = []
    var knockedOpponentThroughWicket: Bool = false
    var outOfBounds: Bool = false
    var placedBesideBall: Bool = false // CROQUET option
    var isPoisonBall: Bool = false
    var shotsLeftBefore: Int?
    var shotsLeftAfter: Int?
    var isLastShot: Bool = false
    var confidence: ShotConfidence = .sure
    var checkReason: String?
    var userNote: String?

    var formattedStruck: String {
        Self.formatTime(struckTime)
    }

    static func formatTime(_ seconds: Double) -> String {
        let mins = Int(seconds) / 60
        let rem = seconds - Double(mins * 60)
        return String(format: "%d:%04.1f", mins, rem)
    }
}

struct HighlightEntry: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var rank: Int
    var title: String
    var timestamp: Double
    var whyItMatters: String
    var category: String // e.g., "Last-Shot Escape", "Double Chime", "Knockout", "Setup"
}

struct HeyGenLine: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var clipFilename: String // e.g., "PCSN-Ep6-01-Opener"
    var section: String      // "Opener", "Action 1", "Standings", "Sign-off"
    var spokenText: String
    var approxSeconds: Double
    var isOnCameraHost: Bool
}

struct EditBeat: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var timeRange: String      // e.g., "0:00–0:05"
    var treatment: String      // e.g., "Host opener (locked-off, no score spoiler)"
    var lowerThirdHeadline: String?
    var sourceTimestamp: String?
}

struct PCSNBroadcastPrep: Codable, Hashable {
    var storyTitle: String
    var hookIdea: String
    var alternateAngle: String?
    var targetDurationSeconds: Int = 30
    var heyGenLines: [HeyGenLine] = []
    var editBeats: [EditBeat] = []
    var course3DNotes: String = ""
    var spoilersToCrop: String = ""
}

struct ProcessedMediaArtifacts: Codable, Hashable {
    var durationSeconds: Double
    var width: Int
    var height: Int
    var overviewImageName: String?
    var closeupImageNames: [String] = []
    var mapImageNames: [String] = []
    var mapTimestamps: [Double] = []
    var mapWindowStarts: [Double] = []
    var mapWindowEnds: [Double] = []
    var zoomImageNames: [String] = [] // --at generated strips
    var sounds: [SoundEvent] = []
    var usableStart: Double?
    var usableEnd: Double?
    var processingSeconds: Double = 0

    init(
        durationSeconds: Double,
        width: Int,
        height: Int,
        overviewImageName: String? = nil,
        closeupImageNames: [String] = [],
        mapImageNames: [String] = [],
        mapTimestamps: [Double] = [],
        mapWindowStarts: [Double] = [],
        mapWindowEnds: [Double] = [],
        zoomImageNames: [String] = [],
        sounds: [SoundEvent] = [],
        usableStart: Double? = nil,
        usableEnd: Double? = nil,
        processingSeconds: Double = 0
    ) {
        self.durationSeconds = durationSeconds
        self.width = width
        self.height = height
        self.overviewImageName = overviewImageName
        self.closeupImageNames = closeupImageNames
        self.mapImageNames = mapImageNames
        self.mapTimestamps = mapTimestamps
        self.mapWindowStarts = mapWindowStarts
        self.mapWindowEnds = mapWindowEnds
        self.zoomImageNames = zoomImageNames
        self.sounds = sounds
        self.usableStart = usableStart
        self.usableEnd = usableEnd
        self.processingSeconds = processingSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        overviewImageName = try c.decodeIfPresent(String.self, forKey: .overviewImageName)
        closeupImageNames = try c.decodeIfPresent([String].self, forKey: .closeupImageNames) ?? []
        mapImageNames = try c.decodeIfPresent([String].self, forKey: .mapImageNames) ?? []
        mapTimestamps = try c.decodeIfPresent([Double].self, forKey: .mapTimestamps) ?? []
        mapWindowStarts = try c.decodeIfPresent([Double].self, forKey: .mapWindowStarts) ?? []
        mapWindowEnds = try c.decodeIfPresent([Double].self, forKey: .mapWindowEnds) ?? []
        zoomImageNames = try c.decodeIfPresent([String].self, forKey: .zoomImageNames) ?? []
        sounds = try c.decodeIfPresent([SoundEvent].self, forKey: .sounds) ?? []
        usableStart = try c.decodeIfPresent(Double.self, forKey: .usableStart)
        usableEnd = try c.decodeIfPresent(Double.self, forKey: .usableEnd)
        processingSeconds = try c.decodeIfPresent(Double.self, forKey: .processingSeconds) ?? 0
    }
}

struct DetectedPlayerInfo: Codable, Hashable {
    var playerName: String
    var ballColor: BallColor
    var teamName: String?
    var nextWicket: Int?
    var isPoison: Bool?
}

struct DetectedGameInfo: Codable, Hashable {
    var suggestedTitle: String?
    var courseName: String?
    var format: GameFormat?
    var isRated: Bool?
    var players: [DetectedPlayerInfo] = []
}

struct ReplayAnalysisResult: Codable, Hashable {
    var summary: String
    var detectedReplaySpeed: String // "1x live" or "2x replay"
    var usableWindowNote: String
    var spoilersNote: String
    var missingTurnDetected: Bool = false
    var missingTurnExplanation: String = ""
    var detectedGameInfo: DetectedGameInfo?
    var shots: [ShotEntry] = []
    var highlights: [HighlightEntry] = []
    var openQuestions: [String] = []
    var broadcastPrep: PCSNBroadcastPrep?
    var analyzedAt: Date = Date()
}

enum ReplayProcessingState: String, Codable {
    case imported = "Imported"
    case processingVideo = "Processing Video…"
    case videoReady = "Video Processed"
    case analyzingAI = "Analyzing Shots…"
    case complete = "Ready"
    case failed = "Error"
}

struct ReplayClip: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var gameID: UUID
    var label: String
    var originalFilename: String
    var localVideoRelativePath: String
    var artifactsFolderRelativePath: String
    var contentHash: String?
    var photoAssetIdentifier: String?
    var serverReplayID: Int?
    var serverGameID: Int?
    var serverAutoMatchNote: String?
    var lastSyncedAt: Date?
    var lastSyncedRawVideo: Bool?
    var needsSync: Bool?
    var lookForNote: String?
    var importedAt: Date = Date()
    var state: ReplayProcessingState = .imported
    var errorMessage: String?
    var artifacts: ProcessedMediaArtifacts?
    var analysis: ReplayAnalysisResult?

    var isSyncedToCloud: Bool {
        serverReplayID != nil && lastSyncedAt != nil && (needsSync != true) && (lastSyncedRawVideo == true)
    }
}
