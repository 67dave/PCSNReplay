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
