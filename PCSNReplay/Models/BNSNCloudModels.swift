import Foundation

/// Models matching `bnsn.online` Website v0.216 (`MAC-APP-FORMAT.md`).
struct BNSNBroadcastSummary: Identifiable, Hashable {
    let id: Int
    let title: String
    let network: String        // "PCSN", "BNSN", "VCSN"
    let kind: String           // "short", "episode"
    let status: String         // planning, script, audio, animation, edit, final, aired
    let plannedFor: String?
    let airedAt: String?
    let videoLink: String?
    let updatedAt: String?
}

struct BNSNCloudFile: Identifiable, Hashable {
    var id: String { url + "::" + name }
    let name: String
    let url: String
    let sizeBytes: Int?
    let note: String?
    let sha256: String?
    let contentType: String?

    var isVideo: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".mp4") || lower.hasSuffix(".mov") || lower.hasSuffix(".m4v")
    }

    var isAudio: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".wav") || lower.hasSuffix(".mp3") || lower.hasSuffix(".m4a")
    }

    var isImage: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".png") || lower.hasSuffix(".webp")
    }

    var formattedSize: String {
        guard let sizeBytes else { return "" }
        let mb = Double(sizeBytes) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        return "\(max(1, sizeBytes / 1024)) KB"
    }
}

struct BNSNRundownItem: Identifiable, Hashable {
    let id: String
    let section: String
    let host: String
    let text: String
}

struct BNSNScanEntry: Identifiable, Hashable {
    let id: String
    let note: String
    let savedAt: String?
    let files: [BNSNCloudFile]
}

struct BNSNBroadcastDetail: Identifiable, Hashable {
    let summary: BNSNBroadcastSummary
    var id: Int { summary.id }
    let script: String?
    let graphics: String?
    let notes: String?
    let rundown: [BNSNRundownItem]
    let files: [BNSNCloudFile]
    let scans: [BNSNScanEntry]

    var videoFiles: [BNSNCloudFile] {
        files.filter(\.isVideo)
    }
}

// MARK: - Website v0.217 PCSN Games & Replays (`PCSN-APP-FORMAT.md`)

struct BNSNPCSNAutoMatch: Hashable {
    let gameID: Int?
    let why: String
    let sure: Bool
    let maybeGameIDs: [Int]
}

struct BNSNPCSNReplay: Identifiable, Hashable {
    let id: Int
    let localID: String?
    let title: String
    let gameID: Int?
    let gameFrom: String // "auto" or "hand"
    let autoMatch: BNSNPCSNAutoMatch?
    let seconds: Double?
    let recordedAt: String?
    let files: [BNSNCloudFile]
}

struct BNSNPCSNGame: Identifiable, Hashable {
    let id: Int
    let localID: String?
    let title: String
    let status: String // "ongoing" or "finished"
    let course: String?
    let format: String?
    let balls: Int?
    let replayCount: Int
    let replays: [BNSNPCSNReplay]
    let files: [BNSNCloudFile]
}

// MARK: - BNSN (Clash of Clans) Replay Center Models (`GET/POST /bnadmin/api/replays`)

struct BNSNClashReplay: Identifiable, Hashable {
    let id: String // 16-char hex public_id (Website v0.237+)
    let title: String
    let playerName: String?
    let playerTag: String?
    let clanName: String?
    let clanTag: String?
    let notes: String?
    let status: String
    let broadcastPermission: Bool?
    let submittedAt: String?
    let fileName: String?
    let bytes: Int?
    let analysisState: String? // waiting, running, draft, failed, removed, or nil

    var formattedSize: String {
        guard let bytes, bytes > 0 else { return "" }
        let mb = Double(bytes) / (1024.0 * 1024.0)
        return mb >= 1.0 ? String(format: "%.1f MB", mb) : "\(max(1, bytes / 1024)) KB"
    }
}

struct BNSNClashUploadMetadata {
    let fileName: String
    let bytes: Int64
    let playerName: String
    let broadcastPermission: Bool
    let localID: String
    let title: String?
    let playerTag: String?
    let clanTag: String?
    let clanName: String?
    let notes: String?
    let analyze: Bool
    let sha256: String?
}

struct BNSNReplayUploadSpec {
    let method: String
    let url: String
    let headers: [String: String]
    let expiresAt: String?
    let maxBytes: Int64?
}

struct BNSNReplayAnnounceResult {
    let id: String
    let state: String // "send" or "received"
    let upload: BNSNReplayUploadSpec?
}

struct BNSNReplayUploadResult {
    let id: String
    let code: String // "received" or "already"
    let scan: String? // "auto" or "manual"
    let alreadyReceived: Bool
}
