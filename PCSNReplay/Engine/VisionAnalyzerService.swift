import Foundation
import UIKit

enum AIProvider: String, Codable, CaseIterable, Identifiable {
    case gemini = "Gemini (Google)"
    case claude = "Claude (Anthropic)"
    case manualOnly = "On-Device Only (Export to Chat)"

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
        guard provider != .manualOnly else {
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
        case .manualOnly:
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
                "temperature": 0.2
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

    // MARK: - JSON Parsing

    private struct RawDetectedPlayerDTO: Decodable {
        var playerName: String
        var ballColor: String
        var teamName: String?
        var nextWicket: Int?
        var isPoison: Bool?
    }

    private struct RawDetectedGameInfoDTO: Decodable {
        var suggestedTitle: String?
        var courseName: String?
        var format: String?
        var isRated: Bool?
        var players: [RawDetectedPlayerDTO]?
    }

    private struct RawAnalysisDTO: Decodable {
        var summary: String
        var detectedReplaySpeed: String?
        var usableWindowNote: String?
        var spoilersNote: String?
        var missingTurnDetected: Bool?
        var missingTurnExplanation: String?
        var detectedGameInfo: RawDetectedGameInfoDTO?
        var shots: [RawShotDTO]?
        var highlights: [RawHighlightDTO]?
        var openQuestions: [String]?
        var broadcastPrep: RawBroadcastPrepDTO?
    }

    private struct RawShotDTO: Decodable {
        var shotNumber: Int
        var ballColor: String
        var playerName: String?
        var struckTime: Double
        var actionSummary: String
        var actionTime: Double?
        var stopTime: Double?
        var clearedWickets: [Int]?
        var hitBalls: [String]?
        var hitDeadBall: Bool?
        var hitTurnStake: Bool?
        var hitPoisonStake: Bool?
        var knockedOutBalls: [String]?
        var knockedOpponentThroughWicket: Bool?
        var outOfBounds: Bool?
        var placedBesideBall: Bool?
        var isPoisonBall: Bool?
        var shotsLeftAfter: Int?
        var confidence: String?
        var checkReason: String?
    }

    private struct RawHighlightDTO: Decodable {
        var rank: Int
        var title: String
        var timestamp: Double
        var whyItMatters: String
        var category: String?
    }

    private struct RawHeyGenDTO: Decodable {
        var clipFilename: String
        var section: String
        var spokenText: String
        var approxSeconds: Double?
        var isOnCameraHost: Bool?
    }

    private struct RawBeatDTO: Decodable {
        var timeRange: String
        var treatment: String
        var lowerThirdHeadline: String?
        var sourceTimestamp: String?
    }

    private struct RawBroadcastPrepDTO: Decodable {
        var storyTitle: String
        var hookIdea: String
        var alternateAngle: String?
        var targetDurationSeconds: Int?
        var heyGenLines: [RawHeyGenDTO]?
        var editBeats: [RawBeatDTO]?
        var course3DNotes: String?
        var spoilersToCrop: String?
    }

    private func parseJSONResponse(_ text: String, game: CroquetGame) throws -> ReplayAnalysisResult {
        // Strip optional ```json ... ``` fences
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if cleaned.hasSuffix("```") {
                cleaned = String(cleaned.dropLast(3))
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let data = cleaned.data(using: .utf8) else {
            throw AnalyzerError.invalidJSONResponse("Non-UTF8 output")
        }

        let dto: RawAnalysisDTO
        do {
            dto = try JSONDecoder().decode(RawAnalysisDTO.self, from: data)
        } catch {
            throw AnalyzerError.invalidJSONResponse(error.localizedDescription)
        }

        let shots: [ShotEntry] = (dto.shots ?? []).map { s in
            let color = BallColor(rawValue: s.ballColor.lowercased()) ?? .red
            let fallbackName = game.player(for: color)?.playerName ?? color.displayName
            let conf = ShotConfidence(rawValue: (s.confidence ?? "SURE").uppercased()) ?? .sure
            return ShotEntry(
                shotNumber: s.shotNumber,
                ballColor: color,
                playerName: s.playerName ?? fallbackName,
                struckTime: s.struckTime,
                actionSummary: s.actionSummary,
                actionTime: s.actionTime,
                stopTime: s.stopTime,
                clearedWickets: s.clearedWickets ?? [],
                hitBalls: (s.hitBalls ?? []).compactMap { BallColor(rawValue: $0.lowercased()) },
                hitDeadBall: s.hitDeadBall ?? false,
                hitTurnStake: s.hitTurnStake ?? false,
                hitPoisonStake: s.hitPoisonStake ?? false,
                knockedOutBalls: (s.knockedOutBalls ?? []).compactMap { BallColor(rawValue: $0.lowercased()) },
                knockedOpponentThroughWicket: s.knockedOpponentThroughWicket ?? false,
                outOfBounds: s.outOfBounds ?? false,
                placedBesideBall: s.placedBesideBall ?? false,
                isPoisonBall: s.isPoisonBall ?? false,
                shotsLeftBefore: nil,
                shotsLeftAfter: s.shotsLeftAfter,
                isLastShot: false,
                confidence: conf,
                checkReason: s.checkReason
            )
        }

        let highlights: [HighlightEntry] = (dto.highlights ?? []).map { h in
            HighlightEntry(
                rank: h.rank,
                title: h.title,
                timestamp: h.timestamp,
                whyItMatters: h.whyItMatters,
                category: h.category ?? "Highlight"
            )
        }

        let prep: PCSNBroadcastPrep? = dto.broadcastPrep.map { p in
            PCSNBroadcastPrep(
                storyTitle: p.storyTitle,
                hookIdea: p.hookIdea,
                alternateAngle: p.alternateAngle,
                targetDurationSeconds: p.targetDurationSeconds ?? 30,
                heyGenLines: (p.heyGenLines ?? []).map { l in
                    HeyGenLine(
                        clipFilename: l.clipFilename,
                        section: l.section,
                        spokenText: l.spokenText,
                        approxSeconds: l.approxSeconds ?? 4.0,
                        isOnCameraHost: l.isOnCameraHost ?? true
                    )
                },
                editBeats: (p.editBeats ?? []).map { b in
                    EditBeat(
                        timeRange: b.timeRange,
                        treatment: b.treatment,
                        lowerThirdHeadline: b.lowerThirdHeadline,
                        sourceTimestamp: b.sourceTimestamp
                    )
                },
                course3DNotes: p.course3DNotes ?? "",
                spoilersToCrop: p.spoilersToCrop ?? ""
            )
        }

        let detectedGameInfo: DetectedGameInfo? = dto.detectedGameInfo.map { info in
            let parsedPlayers: [DetectedPlayerInfo] = (info.players ?? []).compactMap { p in
                guard let color = BallColor(rawValue: p.ballColor.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
                    return nil
                }
                var name = p.playerName.trimmingCharacters(in: .whitespacesAndNewlines)
                if name.caseInsensitiveCompare("YOU") == .orderedSame {
                    name = "Dave"
                }
                if name.isEmpty {
                    name = color.displayName
                }
                let cleanedTeam = p.teamName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalTeam = (cleanedTeam == nil || cleanedTeam == "" || cleanedTeam?.lowercased() == "null") ? nil : cleanedTeam
                return DetectedPlayerInfo(
                    playerName: name,
                    ballColor: color,
                    teamName: finalTeam,
                    nextWicket: p.nextWicket,
                    isPoison: p.isPoison
                )
            }
            let parsedFormat: GameFormat? = {
                guard let raw = info.format?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty, raw != "null" else {
                    return nil
                }
                if let exact = GameFormat.allCases.first(where: { $0.rawValue.lowercased() == raw }) {
                    return exact
                }
                if raw.contains("2v2") || raw.contains("team") { return .teamsTwoVsTwo }
                if raw.contains("1v1") || raw.contains("head") { return .headToHead }
                if raw.contains("2-ball") || raw.contains("two") { return .freeForAllTwoBall }
                if raw.contains("ffa") || raw.contains("1-ball") { return .freeForAllOneBall }
                return nil
            }()
            let cleanCourse = info.courseName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalCourse = (cleanCourse == nil || cleanCourse == "" || cleanCourse?.lowercased() == "null") ? nil : cleanCourse
            let cleanTitle = info.suggestedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = (cleanTitle == nil || cleanTitle == "" || cleanTitle?.lowercased() == "null") ? nil : cleanTitle

            return DetectedGameInfo(
                suggestedTitle: finalTitle,
                courseName: finalCourse,
                format: parsedFormat,
                isRated: info.isRated,
                players: parsedPlayers
            )
        }

        return ReplayAnalysisResult(
            summary: dto.summary,
            detectedReplaySpeed: dto.detectedReplaySpeed ?? "Unknown",
            usableWindowNote: dto.usableWindowNote ?? "Check overview.jpg",
            spoilersNote: dto.spoilersNote ?? "",
            missingTurnDetected: dto.missingTurnDetected ?? false,
            missingTurnExplanation: dto.missingTurnExplanation ?? "",
            detectedGameInfo: detectedGameInfo,
            shots: shots,
            highlights: highlights,
            openQuestions: dto.openQuestions ?? [],
            broadcastPrep: prep
        )
    }
}
