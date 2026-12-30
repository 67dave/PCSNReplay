import Foundation
import SwiftUI

/// Official Poison Croquet ball turn order: blue, red, black, yellow, green, orange.
enum BallColor: String, Codable, CaseIterable, Identifiable, Hashable {
    case blue
    case red
    case black
    case yellow
    case green
    case orange

    var id: String { rawValue }

    var displayName: String {
        rawValue.capitalized
    }

    var orderIndex: Int {
        switch self {
        case .blue: return 0
        case .red: return 1
        case .black: return 2
        case .yellow: return 3
        case .green: return 4
        case .orange: return 5
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .blue: return Color(red: 0.22, green: 0.56, blue: 1.0)
        case .red: return Color(red: 0.94, green: 0.26, blue: 0.26)
        case .black: return Color(red: 0.16, green: 0.18, blue: 0.22)
        case .yellow: return Color(red: 0.98, green: 0.84, blue: 0.20)
        case .green: return Color(red: 0.20, green: 0.78, blue: 0.40)
        case .orange: return Color(red: 1.0, green: 0.54, blue: 0.14)
        }
    }
}

enum GameFormat: String, Codable, CaseIterable, Identifiable {
    case freeForAllOneBall = "FFA (1-Ball)"
    case freeForAllTwoBall = "FFA (2-Ball)"
    case teamsTwoVsTwo = "2v2 Teams"
    case headToHead = "1v1"

    var id: String { rawValue }
}

enum GameStatus: String, Codable, CaseIterable {
    case ongoing = "Ongoing"
    case finished = "Finished"
}

/// Progress of a single ball in a specific game.
struct PlayerBall: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var playerName: String
    var ballColor: BallColor
    var teamName: String? // e.g., "Team 1", "Team 2"
    var nextWicket: Int = 1 // 1..14, 15 = turn/poison stake, 16 = poison
    var isPoison: Bool = false
    var isEliminated: Bool = false
    var finishPlace: Int? // 1st, 2nd, etc.
    var deadToColors: [BallColor] = []
    var lastKnownPosition: String = ""

    var statusBadgeText: String {
        if isEliminated {
            if let place = finishPlace { return "OUT (\(place))" }
            return "OUT"
        }
        if isPoison { return "POISON" }
        if nextWicket == 8 { return "Turn Stake / W8" }
        if nextWicket > 14 { return "Poison Stake" }
        return "W\(nextWicket)"
    }
}

struct CroquetGame: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var format: GameFormat = .freeForAllOneBall
    var courseName: String = "Dino Valley"
    var isRated: Bool = false
    var status: GameStatus = .ongoing
    var players: [PlayerBall] = []
    var currentTurnColor: BallColor?
    var missingTurnsNote: String = ""
    var notes: String = ""
    var serverGameID: Int?
    var playersLockedByUser: Bool?
    var playersHandSetAt: Date?
    var isHistorical: Bool?
    var playedDate: Date?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var replayIDs: [UUID] = []

    /// Players sorted in official Poison Croquet turn order.
    var orderedPlayers: [PlayerBall] {
        players.sorted { $0.ballColor.orderIndex < $1.ballColor.orderIndex }
    }

    var activePlayers: [PlayerBall] {
        orderedPlayers.filter { !$0.isEliminated }
    }

    func player(for color: BallColor) -> PlayerBall? {
        players.first { $0.ballColor == color }
    }

    /// Formats a default game title using the date and opponent name(s), e.g. `"Dec 29 · vs Mary"`.
    static func defaultTitle(players: [PlayerBall], date: Date = Date()) -> String {
        let df = DateFormatter()
        df.dateFormat = "MMM d"
        let dateStr = df.string(from: date)

        let cleanNames = players
            .sorted { $0.ballColor.orderIndex < $1.ballColor.orderIndex }
            .map { $0.playerName.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !cleanNames.isEmpty else {
            return "\(dateStr) · New Match"
        }

        let selfNames: Set<String> = ["dave", "david", "you"]
        let opponents = cleanNames.filter { !selfNames.contains($0.lowercased()) }

        if opponents.isEmpty {
            return "\(dateStr) · \(cleanNames[0]) Solo"
        } else if opponents.count == 1 {
            return "\(dateStr) · vs \(opponents[0])"
        } else if opponents.count == 2 {
            return "\(dateStr) · vs \(opponents[0]) & \(opponents[1])"
        } else {
            return "\(dateStr) · vs \(opponents[0]), \(opponents[1]) +\(opponents.count - 2)"
        }
    }

    /// Returns a unique default title for the day: if `"Dec 30 · vs Bob"` already exists, returns `"Dec 30 · vs Bob #2"`, `#3`, etc.
    static func uniqueDefaultTitle(players: [PlayerBall], date: Date = Date(), existingTitles: [String]) -> String {
        let base = defaultTitle(players: players, date: date)
        let normalizedExisting = Set(existingTitles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        if !normalizedExisting.contains(base.lowercased()) {
            return base
        }
        var n = 2
        while normalizedExisting.contains("\(base) #\(n)".lowercased()) {
            n += 1
        }
        return "\(base) #\(n)"
    }

    static func isPlaceholderTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty
            || t == "New Match (Auto-Detect)"
            || t == "Poison Croquet Match"
            || t.hasSuffix("· New Match")
    }

    /// Compact context block for AI analysis & chat export packets.
    func contextSummary() -> String {
        var lines: [String] = []
        let courseLabel = courseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || courseName == "Auto-Detect"
            ? "AUTO-DETECT FROM VIDEO"
            : courseName
        lines.append("Game: \(title) | Format: \(players.isEmpty ? "AUTO-DETECT" : format.rawValue) | Course: \(courseLabel) | Status: \(status.rawValue)")
        if players.isEmpty {
            lines.append("Players: AUTO-DETECT — Read every player's name, ball color, team (if 2v2), and current wicket/poison status from the video scoreboard, HUD, and overhead map. Remember \"YOU\" on screen is Dave.")
        } else {
            lines.append("Players (official ball order):")
            for p in orderedPlayers {
                let team = p.teamName.map { " [\($0)]" } ?? ""
                let dead = p.deadToColors.isEmpty ? "" : " | dead to: \(p.deadToColors.map(\.displayName).joined(separator: ", "))"
                let pos = p.lastKnownPosition.isEmpty ? "" : " | pos: \(p.lastKnownPosition)"
                lines.append("  - \(p.ballColor.displayName): \(p.playerName)\(team) -> \(p.statusBadgeText)\(dead)\(pos)")
            }
        }
        if let turn = currentTurnColor, let p = player(for: turn) {
            lines.append("Expected turn next: \(p.playerName) (\(turn.displayName))")
        }
        if !missingTurnsNote.isEmpty {
            lines.append("Missing turns note: \(missingTurnsNote)")
        }
        return lines.joined(separator: "\n")
    }
}
