import Foundation
import UIKit

enum AIProvider: String, Codable, CaseIterable, Identifiable {
    case onDeviceHUD = "On-Device Scanner (Zero AI)"
    case bnsnServer = "BNSN Server (Coming Soon)"
    case gemini = "Gemini (Google)"
    case claude = "Claude (Anthropic)"
    case manualOnly = "Manual Packet Only"

    var id: String { rawValue }
}

/// Calls a Vision LLM (Gemini or Claude) using ONLY the lightweight on-device contact sheets (~1-3 MB total),
/// then validates every shot through `PoisonCroquetRules`.
struct VisionAnalyzerService {

    enum AnalyzerError: LocalizedError {
        case missingAPIKey(AIProvider)
        case noContactSheets
        case networkError(String)
        case invalidJSONResponse(String)

        var errorDescription: String? {
            switch self {
            case .missingAPIKey(let p):
                return "Enter your \(p.rawValue) API key in Settings, or switch to 'On-Device Only' to share the packet with a chat."
            case .noContactSheets:
                return "Process the video on-device first before running AI analysis."
            case .networkError(let msg):
                return "API request failed: \(msg)"
            case .invalidJSONResponse(let msg):
                return "Could not parse AI analysis JSON: \(msg)"
            }
        }
    }

    func analyze(
        game: CroquetGame,
        clip: ReplayClip,
        artifactsDir: URL,
        provider: AIProvider,
        apiKey: String
    ) async throws -> ReplayAnalysisResult {
        guard provider == .gemini || provider == .claude else {
            throw AnalyzerError.missingAPIKey(provider)
        }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw AnalyzerError.missingAPIKey(provider)
        }
        guard let artifacts = clip.artifacts else {
            throw AnalyzerError.noContactSheets
        }

        // Gather compact JPEG sheets (overview + up to 2 maps + up to 4 closeups to stay fast & cheap)
        var imageNames: [String] = []
        if let ov = artifacts.overviewImageName { imageNames.append(ov) }
        imageNames.append(contentsOf: artifacts.mapImageNames.prefix(2))
        imageNames.append(contentsOf: artifacts.closeupImageNames.prefix(4))
        guard !imageNames.isEmpty else {
            throw AnalyzerError.noContactSheets
        }

        var jpegAttachments: [(name: String, base64: String)] = []
        for name in imageNames {
            let url = artifactsDir.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url) {
                jpegAttachments.append((name, data.base64EncodedString()))
            }
        }

        let prompt = buildStructuredPrompt(game: game, clip: clip, artifacts: artifacts, attachedNames: jpegAttachments.map(\.name))

        let rawText: String
        switch provider {
        case .gemini:
            rawText = try await callGemini(apiKey: trimmedKey, prompt: prompt, images: jpegAttachments)
        case .claude:
            rawText = try await callClaude(apiKey: trimmedKey, prompt: prompt, images: jpegAttachments)
        case .manualOnly, .bnsnServer, .onDeviceHUD:
            throw AnalyzerError.missingAPIKey(provider)
        }

        var parsed = try parseJSONResponse(rawText, game: game)
        // Run deterministic Poison Croquet rules validation over the AI output
        parsed.shots = PoisonCroquetRules.validateAndAnnotate(parsed.shots, initialGame: game)
        // Normalize HeyGen pronunciation rules
        if var prep = parsed.broadcastPrep {
            prep.heyGenLines = prep.heyGenLines.map { line in
                var copy = line
                copy.spokenText = PCSNPrepFormatter.applyHeyGenPronunciation(line.spokenText)
                return copy
            }
            parsed.broadcastPrep = prep
        }
        return parsed
    }

    // MARK: - Prompt Builder

    private func buildStructuredPrompt(
        game: CroquetGame,
        clip: ReplayClip,
        artifacts: ProcessedMediaArtifacts,
        attachedNames: [String]
    ) -> String {
        let soundsText = artifacts.sounds.prefix(90)
            .map { String(format: "%.2f,%@", $0.time, $0.kind.rawValue) }
            .joined(separator: "\n")

        return """
        You are the PCSN (Poison Croquet® Sports Network) Replay Analyst and Broadcast Producer.
        Analyze the attached contact sheets (\(attachedNames.joined(separator: ", "))) extracted on-device from a Poison Croquet phone recording.

        GAME CONTEXT:
        \(game.contextSummary())

        CLIP INFO:
        Duration: \(String(format: "%.1f", artifacts.durationSeconds))s (\(artifacts.width)x\(artifacts.height))
        Estimated usable gameplay window: \(artifacts.usableStart.map { String(format: "%.1fs", $0) } ?? "unknown") to \(artifacts.usableEnd.map { String(format: "%.1fs", $0) } ?? "unknown")
        Detected sounds (audio runs 0.1-0.2s behind picture; report PICTURE times to 0.1s):
        \(soundsText)

        OFFICIAL POISON CROQUET RULES:
        - Order: blue, red, black, yellow, green, orange.
        - "YOU" on screen is Dave. Trust ball color, NOT player banners (replay banners can be wrong).
        - AUTO-DETECT GAME & PLAYERS: Always inspect the scoreboard, turn HUD, ball colors, and course visuals to fill in `detectedGameInfo` (players + ball colors + teams + nextWicket + courseName + format + suggestedTitle). Include every player visible on the scoreboard or lawn, mapping "YOU" to "Dave".
        - Clear wicket = +1 shot (wipes saved shots). Two wickets in 1 stroke = +2.
        - Hit live ball = +2 shots (stacks, including with wicket on same stroke). Repeat hit before next wicket = dead ball (0).
        - Turn/poison stake = +1 shot (wipes saved). Poison stake makes ball poison.
        - Poison knocks out any ball it hits (+1 shot, max 1 saved).
        - Mark any uncertain shot confidence as "CHECK" with a short checkReason. Never guess.

        PCSN BROADCAST RULES (for broadcastPrep):
        - Target ~30 seconds (~80 words total at 3.3 words/sec), including a 3.8s registered outro.
        - Opener must NOT spoil the ending score.
        - HeyGen pronunciation: write "Mike V.R." for Mike VR, "Dyno Valley" for Dino Valley, "Victor" for V1ctor. Frances is she/her. Spell out small numbers.
        - Split HeyGen script into separate short clips (Opener, Action, Standings, Sign-off).

        Return ONLY valid JSON (no markdown fences) matching this exact schema:
        {
          "summary": "2-3 sentences on what happened and which game it is.",
          "detectedReplaySpeed": "1x live or 2x replay",
          "usableWindowNote": "e.g., 0:04.0 to 0:31.5 (trim Control Center at end)",
          "spoilersNote": "e.g., Crop top scoreboard banner that shows final result",
          "missingTurnDetected": false,
          "missingTurnExplanation": "",
          "detectedGameInfo": {
            "suggestedTitle": "Short match title e.g. Dave & Pete vs Mike VR & Bob",
            "courseName": "Detected course name e.g. Dino Valley (or null if unclear)",
            "format": "FFA (1-Ball) | FFA (2-Ball) | 2v2 Teams | 1v1 (or null if unclear)",
            "isRated": false,
            "players": [
              {
                "playerName": "Dave",
                "ballColor": "red",
                "teamName": "Team 1 or null",
                "nextWicket": 4,
                "isPoison": false
              }
            ]
          },
          "shots": [
            {
              "shotNumber": 1,
              "ballColor": "red",
              "playerName": "Dave",
              "struckTime": 6.8,
              "actionSummary": "Clears wicket 4 at 0:07.2, stops 2 ft past",
              "actionTime": 7.2,
              "stopTime": 8.0,
              "clearedWickets": [4],
              "hitBalls": [],
              "hitDeadBall": false,
              "hitTurnStake": false,
              "hitPoisonStake": false,
              "knockedOutBalls": [],
              "knockedOpponentThroughWicket": false,
              "outOfBounds": false,
              "placedBesideBall": false,
              "isPoisonBall": false,
              "shotsLeftAfter": 1,
              "confidence": "SURE",
              "checkReason": null
            }
          ],
          "highlights": [
            {
              "rank": 1,
              "title": "Last-shot escape at wicket 4",
              "timestamp": 14.2,
              "whyItMatters": "Saved the turn with zero margin for error.",
              "category": "Last-Shot Escape"
            }
          ],
          "openQuestions": [],
          "broadcastPrep": {
            "storyTitle": "Short punchy title",
            "hookIdea": "One-sentence viewer hook",
            "alternateAngle": "Optional second angle",
            "targetDurationSeconds": 30,
            "heyGenLines": [
              {
                "clipFilename": "PCSN-01-Opener",
                "section": "Opener",
                "spokenText": "Short spoiler-free opener line.",
                "approxSeconds": 4.5,
                "isOnCameraHost": true
              }
            ],
            "editBeats": [
              {
                "timeRange": "0:00–0:05",
                "treatment": "Animated host opener, no score spoiler",
                "lowerThirdHeadline": "DAVE AT WICKET FOUR",
                "sourceTimestamp": null
              }
            ],
            "course3DNotes": "Ball positions from map_01.jpg for course.py",
            "spoilersToCrop": "Top replay scoreboard banner"
          }
        }
        """
    }

    // MARK: - Gemini API

    private func callGemini(
        apiKey: String,
        prompt: String,
        images: [(name: String, base64: String)]
    ) async throws -> String {
        let model = "gemini-3.5-flash-lite"
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)") else {
            throw AnalyzerError.networkError("Invalid Gemini URL")
        }

        var parts: [[String: Any]] = [["text": prompt]]
        for img in images {
            parts.append(["text": "Image: \(img.name)"])
            parts.append([
                "inline_data": [
                    "mime_type": "image/jpeg",
                    "data": img.base64
                ]
            ])
        }

        let body: [String: Any] = [
            "contents": [["parts": parts]],
            "generationConfig": [
                "responseMimeType": "application/json",
                "temperature": 0.2,
                "maxOutputTokens": 8192
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP error"
            throw AnalyzerError.networkError(String(errText.prefix(240)))
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let outParts = content["parts"] as? [[String: Any]],
              let text = outParts.first?["text"] as? String else {
            throw AnalyzerError.invalidJSONResponse("Unexpected Gemini response envelope")
        }
        return text
    }

    // MARK: - Claude API

    private func callClaude(
        apiKey: String,
        prompt: String,
        images: [(name: String, base64: String)]
    ) async throws -> String {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else {
            throw AnalyzerError.networkError("Invalid Anthropic URL")
        }

        var contentBlocks: [[String: Any]] = []
        for img in images {
            contentBlocks.append(["type": "text", "text": "Image: \(img.name)"])
            contentBlocks.append([
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": "image/jpeg",
                    "data": img.base64
                ]
            ])
        }
        contentBlocks.append(["type": "text", "text": prompt])

        let body: [String: Any] = [
            "model": "claude-sonnet-4-20250514",
            "max_tokens": 4096,
            "temperature": 0.2,
            "messages": [
                ["role": "user", "content": contentBlocks]
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.timeoutInterval = 120
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP error"
            throw AnalyzerError.networkError(String(errText.prefix(240)))
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = root["content"] as? [[String: Any]],
              let text = blocks.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String else {
            throw AnalyzerError.invalidJSONResponse("Unexpected Claude response envelope")
        }
        return text
    }

    // MARK: - Resilient JSON Parsing

    /// Parses Vision AI JSON tolerating common LLM quirks:
    /// - Markdown fences or prose before/after the `{ ... }` object
    /// - Timestamps formatted as `"0:14.2"`, `"14.2s"`, `"14.2"`, or `14.2`
    /// - Numbers returned as strings (e.g. `"4"`, `"W4"`) or strings returned as numbers (e.g. `sourceTimestamp: 14.2`)
    /// - Missing or `null` optional/nested fields
    func parseJSONResponse(_ text: String, game: CroquetGame) throws -> ReplayAnalysisResult {
        let jsonString = extractJSONObject(from: text)
        guard let data = jsonString.data(using: .utf8) else {
            throw AnalyzerError.invalidJSONResponse("Non-UTF8 output")
        }

        let rootObj: Any
        do {
            rootObj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            let snippet = String(jsonString.prefix(120)).replacingOccurrences(of: "\n", with: " ")
            throw AnalyzerError.invalidJSONResponse("\(error.localizedDescription) (preview: \(snippet)…)")
        }

        // Handle case where model wraps object in a 1-element array `[ { ... } ]`
        let dict: [String: Any]
        if let d = rootObj as? [String: Any] {
            dict = d
        } else if let arr = rootObj as? [[String: Any]], let first = arr.first {
            dict = first
        } else {
            throw AnalyzerError.invalidJSONResponse("Top-level JSON was not an object.")
        }

        let summary = cleanString(dict["summary"]) ?? "Replay analyzed."
        let detectedReplaySpeed = cleanString(dict["detectedReplaySpeed"]) ?? "Unknown"
        let usableWindowNote = cleanString(dict["usableWindowNote"]) ?? "Check overview.jpg"
        let spoilersNote = cleanString(dict["spoilersNote"]) ?? ""
        let missingTurnDetected = parseBool(dict["missingTurnDetected"]) ?? false
        let missingTurnExplanation = cleanString(dict["missingTurnExplanation"]) ?? ""

        // Shots
        let rawShots = dict["shots"] as? [[String: Any]] ?? []
        let shots: [ShotEntry] = rawShots.enumerated().map { idx, s in
            let rawColor = (cleanString(s["ballColor"]) ?? "red").lowercased()
            let color = BallColor(rawValue: rawColor) ?? .red
            let fallbackName = game.player(for: color)?.playerName ?? color.displayName
            let confRaw = (cleanString(s["confidence"]) ?? "SURE").uppercased()
            let conf = ShotConfidence(rawValue: confRaw) ?? .sure

            let clearedWickets: [Int] = (s["clearedWickets"] as? [Any] ?? []).compactMap(parseInt)
            let hitBalls: [BallColor] = (s["hitBalls"] as? [Any] ?? [])
                .compactMap(cleanString)
                .compactMap { BallColor(rawValue: $0.lowercased()) }
            let knockedOut: [BallColor] = (s["knockedOutBalls"] as? [Any] ?? [])
                .compactMap(cleanString)
                .compactMap { BallColor(rawValue: $0.lowercased()) }

            return ShotEntry(
                shotNumber: parseInt(s["shotNumber"]) ?? (idx + 1),
                ballColor: color,
                playerName: cleanString(s["playerName"]) ?? fallbackName,
                struckTime: parseTimeSeconds(s["struckTime"]) ?? 0.0,
                actionSummary: cleanString(s["actionSummary"]) ?? "Shot recorded",
                actionTime: parseTimeSeconds(s["actionTime"]),
                stopTime: parseTimeSeconds(s["stopTime"]),
                clearedWickets: clearedWickets,
                hitBalls: hitBalls,
                hitDeadBall: parseBool(s["hitDeadBall"]) ?? false,
                hitTurnStake: parseBool(s["hitTurnStake"]) ?? false,
                hitPoisonStake: parseBool(s["hitPoisonStake"]) ?? false,
                knockedOutBalls: knockedOut,
                knockedOpponentThroughWicket: parseBool(s["knockedOpponentThroughWicket"]) ?? false,
                outOfBounds: parseBool(s["outOfBounds"]) ?? false,
                placedBesideBall: parseBool(s["placedBesideBall"]) ?? false,
                isPoisonBall: parseBool(s["isPoisonBall"]) ?? false,
                shotsLeftBefore: nil,
                shotsLeftAfter: parseInt(s["shotsLeftAfter"]),
                isLastShot: false,
                confidence: conf,
                checkReason: cleanString(s["checkReason"])
            )
        }

        // Highlights
        let rawHighlights = dict["highlights"] as? [[String: Any]] ?? []
        let highlights: [HighlightEntry] = rawHighlights.enumerated().map { idx, h in
            HighlightEntry(
                rank: parseInt(h["rank"]) ?? (idx + 1),
                title: cleanString(h["title"]) ?? "Highlight \(idx + 1)",
                timestamp: parseTimeSeconds(h["timestamp"]) ?? 0.0,
                whyItMatters: cleanString(h["whyItMatters"]) ?? "",
                category: cleanString(h["category"]) ?? "Highlight"
            )
        }

        // Open questions
        let openQuestions: [String] = (dict["openQuestions"] as? [Any] ?? []).compactMap(cleanString)

        // Broadcast prep
        var prep: PCSNBroadcastPrep? = nil
        if let p = dict["broadcastPrep"] as? [String: Any] {
            let rawLines = p["heyGenLines"] as? [[String: Any]] ?? []
            let lines: [HeyGenLine] = rawLines.enumerated().map { idx, l in
                HeyGenLine(
                    clipFilename: cleanString(l["clipFilename"]) ?? String(format: "PCSN-%02d", idx + 1),
                    section: cleanString(l["section"]) ?? "Line \(idx + 1)",
                    spokenText: cleanString(l["spokenText"]) ?? "",
                    approxSeconds: parseTimeSeconds(l["approxSeconds"]) ?? 4.0,
                    isOnCameraHost: parseBool(l["isOnCameraHost"]) ?? true
                )
            }
            let rawBeats = p["editBeats"] as? [[String: Any]] ?? []
            let beats: [EditBeat] = rawBeats.map { b in
                EditBeat(
                    timeRange: cleanString(b["timeRange"]) ?? "",
                    treatment: cleanString(b["treatment"]) ?? "",
                    lowerThirdHeadline: cleanString(b["lowerThirdHeadline"]),
                    sourceTimestamp: cleanString(b["sourceTimestamp"])
                )
            }
            prep = PCSNBroadcastPrep(
                storyTitle: cleanString(p["storyTitle"]) ?? game.title,
                hookIdea: cleanString(p["hookIdea"]) ?? summary,
                alternateAngle: cleanString(p["alternateAngle"]),
                targetDurationSeconds: parseInt(p["targetDurationSeconds"]) ?? 30,
                heyGenLines: lines,
                editBeats: beats,
                course3DNotes: cleanString(p["course3DNotes"]) ?? "",
                spoilersToCrop: cleanString(p["spoilersToCrop"]) ?? ""
            )
        }

        // Detected game info
        var detectedGameInfo: DetectedGameInfo? = nil
        if let info = dict["detectedGameInfo"] as? [String: Any] {
            let rawPlayers = info["players"] as? [[String: Any]] ?? []
            let parsedPlayers: [DetectedPlayerInfo] = rawPlayers.compactMap { p in
                guard let rawColor = cleanString(p["ballColor"])?.lowercased(),
                      let color = BallColor(rawValue: rawColor) else {
                    return nil
                }
                var name = cleanString(p["playerName"]) ?? color.displayName
                if name.caseInsensitiveCompare("YOU") == .orderedSame {
                    name = "Dave"
                }
                return DetectedPlayerInfo(
                    playerName: name,
                    ballColor: color,
                    teamName: cleanString(p["teamName"]),
                    nextWicket: parseInt(p["nextWicket"]),
                    isPoison: parseBool(p["isPoison"])
                )
            }

            let parsedFormat: GameFormat? = {
                guard let raw = cleanString(info["format"])?.lowercased() else { return nil }
                if let exact = GameFormat.allCases.first(where: { $0.rawValue.lowercased() == raw }) {
                    return exact
                }
                if raw.contains("2v2") || raw.contains("team") { return .teamsTwoVsTwo }
                if raw.contains("1v1") || raw.contains("head") { return .headToHead }
                if raw.contains("2-ball") || raw.contains("two") { return .freeForAllTwoBall }
                if raw.contains("ffa") || raw.contains("1-ball") { return .freeForAllOneBall }
                return nil
            }()

            detectedGameInfo = DetectedGameInfo(
                suggestedTitle: cleanString(info["suggestedTitle"]),
                courseName: cleanString(info["courseName"]),
                format: parsedFormat,
                isRated: parseBool(info["isRated"]),
                players: parsedPlayers
            )
        }

        return ReplayAnalysisResult(
            summary: summary,
            detectedReplaySpeed: detectedReplaySpeed,
            usableWindowNote: usableWindowNote,
            spoilersNote: spoilersNote,
            missingTurnDetected: missingTurnDetected,
            missingTurnExplanation: missingTurnExplanation,
            detectedGameInfo: detectedGameInfo,
            shots: shots,
            highlights: highlights,
            openQuestions: openQuestions,
            broadcastPrep: prep
        )
    }

    private func extractJSONObject(from text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip markdown fences if present
        if s.hasPrefix("```") {
            if let nl = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: nl)...])
            }
            if let endFence = s.range(of: "```", options: .backwards) {
                s = String(s[..<endFence.lowerBound])
            }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Extract outermost { ... } if surrounded by prose
        if let firstBrace = s.firstIndex(of: "{"), let lastBrace = s.lastIndex(of: "}") , firstBrace < lastBrace {
            return String(s[firstBrace...lastBrace])
        }
        return s
    }

    private func cleanString(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        let raw: String
        if let s = value as? String {
            raw = s
        } else if let n = value as? NSNumber {
            raw = n.stringValue
        } else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "null" || trimmed.lowercased() == "none" {
            return nil
        }
        return trimmed
    }

    private func parseBool(_ value: Any?) -> Bool? {
        guard let value, !(value is NSNull) else { return nil }
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }

    private func parseInt(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d.rounded()) }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String {
            let digits = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let direct = Int(digits) { return direct }
            // Handle strings like "W7" or "wicket 7"
            let numOnly = digits.filter { $0.isNumber || $0 == "-" }
            return Int(numOnly)
        }
        return nil
    }

    /// Parses seconds from Double, Int, `"14.2"`, `"14.2s"`, or `"1:33.7"`.
    private func parseTimeSeconds(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "s", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespaces)
            if let direct = Double(trimmed) { return direct }
            // Handle MM:SS.d format like "0:14.2" or "1:33.7"
            let parts = trimmed.split(separator: ":")
            if parts.count == 2, let m = Double(parts[0]), let sec = Double(parts[1]) {
                return m * 60.0 + sec
            }
        }
        return nil
    }
}
