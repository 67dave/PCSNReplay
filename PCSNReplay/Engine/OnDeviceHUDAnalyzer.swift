import AVFoundation
import CoreGraphics
import Foundation
import UIKit
import Vision

/// Native Swift port of `croquet_scan.py v1.0.0` (from BNSN Studio / `#185`).
/// Runs 100% on-device using Apple Vision OCR (`VNRecognizeTextRequest`) + pixel heuristics:
/// - Zero AI API calls, zero cost, works offline
/// - Detects RED/BLUE turn transitions, `+1 SHOT!` crimson starburst, HUD wickets/distances/shots-left,
///   mid-screen callouts (`WICKET CLEARED`, `CONTACT`, `POISON!`), silent-recording motion bursts,
///   and overhead map scoreboard standings.
enum OnDeviceHUDAnalyzer {

    struct MultiGameSegment: Sendable {
        let startTime: Double
        let endTime: Double
        let opponentName: String?
        let meBalls: [BallColor]
        let otherBalls: [BallColor]

        var allBalls: [BallColor] {
            (meBalls + otherBalls).sorted { $0.orderIndex < $1.orderIndex }
        }

        var detectedPlayers: [DetectedPlayerInfo] {
            var out: [DetectedPlayerInfo] = []
            let opp = (opponentName?.isEmpty == false) ? opponentName! : "Opponent"
            for b in meBalls {
                out.append(DetectedPlayerInfo(playerName: "Dave", ballColor: b, teamName: nil, nextWicket: nil, isPoison: nil))
            }
            for b in otherBalls {
                out.append(DetectedPlayerInfo(playerName: opp, ballColor: b, teamName: nil, nextWicket: nil, isPoison: nil))
            }
            return out.sorted { $0.ballColor.orderIndex < $1.ballColor.orderIndex }
        }
    }

    struct HUDScanOutput {
        let players: [DetectedPlayerInfo]
        let events: [HUDEvent]
        let visualMomentTimes: [Double]
        let audioSilent: Bool
        let hasDualMapPass: Bool
        let detectedCourseName: String?
    }

    struct HUDEvent {
        let time: Double
        let ballColor: BallColor
        let eventLabel: String
        let wicket: Int?
        let distanceFt: Int?
        let shotsLeft: Int?
        let sure: Bool
        let detail: String
        let clearedWicket: Int?
        let hitBall: BallColor?
        let becamePoison: Bool
        let isMapPass: Bool
    }

    // MARK: - Main Entry Point

    static func analyze(
        videoURL: URL,
        duration: Double,
        sounds: [SoundEvent],
        mapImageURLs: [URL],
        mapWindows: [(Double, Double)] = [],
        game: CroquetGame,
        onProgress: @Sendable (String) -> Void = { _ in }
    ) async -> HUDScanOutput {
        let audioSilent = sounds.isEmpty
        let asset = AVURLAsset(url: videoURL)
        // A sustained map window (> 4s) alongside normal course frames indicates a dual-pass recording (Course + Map)
        let sustainedMapWindows = mapWindows.filter { ($0.1 - $0.0) >= 4.0 }
        let hasDualMapPass = !sustainedMapWindows.isEmpty

        func inSustainedMap(_ t: Double) -> Bool {
            sustainedMapWindows.contains { t >= $0.0 && t <= $0.1 }
        }

        // 1. Parse players/standings & course from detected map_NN.jpg frames via Apple Vision OCR
        onProgress("Reading course map scoreboard (on-device)…")
        let mapPlayers = parseMapPlayers(mapImageURLs: mapImageURLs)
        let detectedCourse = detectCourse(from: mapImageURLs)

        // 2. Stream 1 fps frames to detect HUD turn colors (incl. Black/Yellow), swing-meter contact,
        //    REPLAYING opponent banners, top-corner cards, HUNT poison, stakes, wickets, distances, callouts & motion
        onProgress("Scanning HUD & shots at 1 fps (zero AI)…")
        let (hudEvents, visualMoments, cardPlayers) = await scanHUDFrames(
            asset: asset,
            duration: duration,
            audioSilent: audioSilent,
            sustainedMapWindows: sustainedMapWindows,
            game: game
        )
        let resolvedPlayers = mapPlayers.isEmpty ? cardPlayers : mapPlayers

        // 3. Merge audio chimes if voiced
        var merged = hudEvents
        let chimes = sounds.filter { $0.kind == .chime }
        for ch in chimes {
            let picTime = max(0.0, ch.time - 0.15) // audio lags picture by ~0.15s
            let nearExisting = merged.contains { abs($0.time - picTime) < 1.2 }
            if !nearExisting {
                let nearestBall = merged.min(by: { abs($0.time - picTime) < abs($1.time - picTime) })?.ballColor
                    ?? game.currentTurnColor
                    ?? game.orderedPlayers.first?.ballColor
                    ?? .red
                let onMap = inSustainedMap(picTime)
                merged.append(HUDEvent(
                    time: (picTime * 10.0).rounded() / 10.0,
                    ballColor: nearestBall,
                    eventLabel: onMap ? "[MAP PASS] CHIME (Wicket / Stake)" : "CHIME (Wicket / Stake)",
                    wicket: nil,
                    distanceFt: nil,
                    shotsLeft: 1,
                    sure: true,
                    detail: onMap ? "195 Hz chime during map replay pass" : "195 Hz score chime (+1 shot)",
                    clearedWicket: nil,
                    hitBall: nil,
                    becamePoison: false,
                    isMapPass: onMap
                ))
            }
        }
        merged.sort { $0.time < $1.time }

        return HUDScanOutput(
            players: resolvedPlayers,
            events: merged,
            visualMomentTimes: visualMoments,
            audioSilent: audioSilent,
            hasDualMapPass: hasDualMapPass,
            detectedCourseName: detectedCourse
        )
    }

    /// Converts deterministic `HUDScanOutput` into a complete `ReplayAnalysisResult` (including rules check & PCSN template prep).
    static func buildAnalysisResult(
        from scan: HUDScanOutput,
        game: CroquetGame,
        artifacts: ProcessedMediaArtifacts
    ) -> ReplayAnalysisResult {
        var shots: [ShotEntry] = []
        for (idx, ev) in scan.events.enumerated() {
            let playerName = scan.players.first(where: { $0.ballColor == ev.ballColor })?.playerName
                ?? game.player(for: ev.ballColor)?.playerName
                ?? ev.ballColor.displayName

            let summaryText = ev.detail.isEmpty ? ev.eventLabel : "\(ev.eventLabel) (\(ev.detail))"
            shots.append(ShotEntry(
                shotNumber: idx + 1,
                ballColor: ev.ballColor,
                playerName: playerName,
                struckTime: ev.time,
                actionSummary: summaryText,
                actionTime: ev.time,
                stopTime: nil,
                clearedWickets: ev.clearedWicket.map { [$0] } ?? [],
                hitBalls: ev.hitBall.map { [$0] } ?? [],
                hitDeadBall: false,
                hitTurnStake: false,
                hitPoisonStake: ev.becamePoison,
                knockedOutBalls: [],
                knockedOpponentThroughWicket: false,
                outOfBounds: ev.eventLabel.contains("OUT OF BOUNDS"),
                placedBesideBall: false,
                isPoisonBall: ev.becamePoison,
                shotsLeftBefore: nil,
                shotsLeftAfter: ev.shotsLeft,
                isLastShot: ev.shotsLeft == 1,
                confidence: ev.sure ? .sure : .check,
                checkReason: ev.sure ? nil : "Verify moment in close-up sheet or 20 fps zoom."
            ))
        }

        // Validate through Poison Croquet rules engine
        shots = PoisonCroquetRules.validateAndAnnotate(shots, initialGame: game)

        // Rank highlights from key callouts/chimes
        let priorityEvents = shots.filter { s in
            let up = s.actionSummary.uppercased()
            return up.contains("POISON")
                || up.contains("WICKET CLEARED")
                || up.contains("CONTACT")
                || up.contains("+1 SHOT")
                || up.contains("+2 SHOT")
                || up.contains("CHIME")
                || !s.clearedWickets.isEmpty
        }
        let highlights: [HighlightEntry] = priorityEvents.prefix(5).enumerated().map { idx, s in
            HighlightEntry(
                rank: idx + 1,
                title: "\(s.playerName): \(s.actionSummary)",
                timestamp: s.struckTime,
                whyItMatters: s.isLastShot ? "High-pressure last-shot moment." : "Key turning point detected on-device.",
                category: s.actionSummary.uppercased().contains("POISON") ? "Poison" : "Key Shot"
            )
        }

        let usableStr: String = {
            if let s = artifacts.usableStart, let e = artifacts.usableEnd {
                return "\(ShotEntry.formatTime(s)) to \(ShotEntry.formatTime(e))"
            }
            return "0:00.0 to \(ShotEntry.formatTime(artifacts.durationSeconds))"
        }()

        let audioNote = scan.audioSilent ? "Muted recording (visual HUD fallback used)." : "Audio active (\(artifacts.sounds.filter { $0.kind == .chime }.count) chimes)."
        let dualNote = scan.hasDualMapPass ? " Dual-pass recording detected (Course + Map View) — map-pass events tagged [MAP PASS]." : ""
        let summary = "On-device scan of \(game.title) (\(String(format: "%.1fs", artifacts.durationSeconds))): detected \(shots.count) event(s) and \(artifacts.mapImageNames.count) map peek(s). \(audioNote)\(dualNote)"

        // Deterministic template PCSN Broadcast Prep (zero AI tokens)
        let topHighlight = highlights.first
        let playerNames = (scan.players.isEmpty ? game.orderedPlayers.map(\.playerName) : scan.players.map(\.playerName))
            .prefix(3)
            .joined(separator: " and ")
        let effectiveCourse: String = {
            if let detected = scan.detectedCourseName, !detected.isEmpty { return detected }
            let c = game.courseName.trimmingCharacters(in: .whitespacesAndNewlines)
            if c.isEmpty || c.caseInsensitiveCompare("Auto-Detect") == .orderedSame || c.caseInsensitiveCompare("Custom Course") == .orderedSame {
                return "the lawn"
            }
            return c
        }()
        let openerText = PCSNPrepFormatter.applyHeyGenPronunciation(
            "Welcome back to \(effectiveCourse), where \(playerNames.isEmpty ? "the field is" : "\(playerNames) are") locked in a tight battle."
        )
        let actionText = PCSNPrepFormatter.applyHeyGenPronunciation(
            topHighlight.map { "Watch this key moment at \(ShotEntry.formatTime($0.timestamp)): \($0.title)." }
                ?? "Every shot counts here as the players work their way toward poison."
        )
        let signoffText = "Who's out next? Stay tuned to Poison Croquet Sports Network."

        let prep = PCSNBroadcastPrep(
            storyTitle: topHighlight?.title ?? "\(game.title) Highlights",
            hookIdea: topHighlight?.whyItMatters ?? "Tight battle on \(effectiveCourse).",
            alternateAngle: "Use 'Enhance with AI' anytime if you want a custom-written broadcast script.",
            targetDurationSeconds: 30,
            heyGenLines: [
                HeyGenLine(clipFilename: "PCSN-01-Opener", section: "Opener", spokenText: openerText, approxSeconds: 4.5, isOnCameraHost: true),
                HeyGenLine(clipFilename: "PCSN-02-Action", section: "Action", spokenText: actionText, approxSeconds: 5.5, isOnCameraHost: false),
                HeyGenLine(clipFilename: "PCSN-03-Signoff", section: "Sign-off", spokenText: signoffText, approxSeconds: 3.0, isOnCameraHost: true)
            ],
            editBeats: [
                EditBeat(timeRange: "0:00–0:05", treatment: "Animated host opener (no score spoiler)", lowerThirdHeadline: effectiveCourse.uppercased(), sourceTimestamp: nil),
                EditBeat(timeRange: "0:05–0:24", treatment: "Live gameplay on top, 3D course below", lowerThirdHeadline: topHighlight?.category.uppercased() ?? "KEY MOMENT", sourceTimestamp: topHighlight.map { ShotEntry.formatTime($0.timestamp) }),
                EditBeat(timeRange: "0:24–0:26.5", treatment: "Full-screen 3D course standings", lowerThirdHeadline: "WHERE IT STANDS", sourceTimestamp: nil),
                EditBeat(timeRange: "0:26.5–0:30.3", treatment: "Host sign-off + 3.8s registered PCSN outro", lowerThirdHeadline: "WHO'S OUT NEXT?", sourceTimestamp: nil)
            ],
            course3DNotes: artifacts.mapImageNames.isEmpty ? "No map peek detected in this clip." : "Use \(artifacts.mapImageNames.joined(separator: ", ")) for exact ball positions.",
            spoilersToCrop: "Crop top scoreboard banner if this is an in-game 2x replay."
        )

        let detectedInfo: DetectedGameInfo? = (scan.players.isEmpty && scan.detectedCourseName == nil) ? nil : DetectedGameInfo(
            suggestedTitle: nil,
            courseName: scan.detectedCourseName,
            format: nil,
            isRated: nil,
            players: scan.players
        )

        return ReplayAnalysisResult(
            summary: summary,
            detectedReplaySpeed: scan.audioSilent ? "Muted (check 1x/2x)" : "1x live / 2x replay",
            usableWindowNote: usableStr,
            spoilersNote: "Check top scoreboard banner before editing.",
            missingTurnDetected: false,
            missingTurnExplanation: "",
            detectedGameInfo: detectedInfo,
            shots: shots,
            highlights: highlights,
            openQuestions: scan.audioSilent ? ["Audio track was silent — verify shot timings in Sheets & Zoom."] : [],
            broadcastPrep: prep
        )
    }

    // MARK: - 1 fps HUD Frame Scanner

    private static func scanHUDFrames(
        asset: AVURLAsset,
        duration: Double,
        audioSilent: Bool,
        sustainedMapWindows: [(Double, Double)],
        game: CroquetGame
    ) async -> ([HUDEvent], [Double], [DetectedPlayerInfo]) {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 540, height: 1200)
        let tol = CMTime(seconds: 0.15, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol

        var hudEvents: [HUDEvent] = []
        var visualMoments: [Double] = []
        var opponentVotes: [String: Int] = [:]
        var bestMeBalls: [BallColor] = []
        var bestOtherBalls: [BallColor] = []
        var topCardSamples = 0

        var prevColor: BallColor? = nil
        var prevWicket: Int? = nil
        var prevShotsLeft: Int? = nil
        var lastWicketByColor: [BallColor: Int] = [:]
        var prevDist: Int? = nil
        var prevCallout: String = ""
        var lastCalloutT: Double = -10.0
        var lastSwingT: Double = -10.0
        var lastHitT: Double = -10.0
        var prevRecapShot: String = ""
        var prevLawnLuma: [UInt8]? = nil
        var lastMotionT: Double = -10.0

        let maxSec = Int(duration)
        for sec in 0..<max(1, maxSec) {
            let t = Double(sec) + 0.5
            guard t < duration else { break }
            let cm = CMTime(seconds: t, preferredTimescale: 600)
            guard let cg = try? await generator.image(at: cm).image else { continue }

            // Bottom HUD bar OCR first so we know if a real gameplay HUD bar is visible (needed for Black bar detection!)
            let barCrop = cropNormalized(cg, x: 0.0, y: 0.84, w: 1.0, h: 0.07)
            let barText = barCrop.map { recognizeText($0, fast: true) } ?? ""
            let (wk, ft) = parseWicketAndDist(barText)
            let shotsLeft = parseShotsLeft(barText)
            let barGoal = parseBarGoal(barText)
            let hasHUDText = (shotsLeft != nil || wk != nil || ft != nil || barGoal != nil)

            // Require real HUD text on the bottom bar so green/colored menu buttons before kickoff aren't read as a turn (#515)
            guard hasHUDText, let barColor = detectTurnColor(cg, allowBlack: true) else {
                prevLawnLuma = nil
                continue
            }

            // Check opponent replay banner ("REPLAYING MIKE VR'S TURN - 1 OF 4") — per croquet_read.py (#445)
            // During an opponent's replay, the bottom bar already shows the NEXT player's ball!
            let bannerCrop = cropNormalized(cg, x: 0.18, y: 0.15, w: 0.66, h: 0.06)
            let bannerText = bannerCrop.map { recognizeText($0, fast: true) } ?? ""
            if let recap = parseReplayBanner(bannerText) {
                let cleanOpp = cleanPlayerName(recap.player)
                if !cleanOpp.isEmpty { opponentVotes[cleanOpp, default: 0] += 3 }
                let recapKey = "\(recap.player)-\(recap.shotIndex)-\(recap.total)"
                if recapKey != prevRecapShot {
                    prevRecapShot = recapKey
                    // Attribute to opponent's ball (match by name or previous ball in order)
                    let recapBall: BallColor = game.orderedPlayers.first(where: {
                        $0.playerName.localizedCaseInsensitiveContains(recap.player)
                    })?.ballColor ?? previousBallColor(before: barColor, in: game)
                    hudEvents.append(HUDEvent(
                        time: (t * 10.0).rounded() / 10.0,
                        ballColor: recapBall,
                        eventLabel: "Opponent Replay: \(recap.player) (\(recap.shotIndex)/\(recap.total))",
                        wicket: nil,
                        distanceFt: nil,
                        shotsLeft: nil,
                        sure: true,
                        detail: "REPLAYING \(recap.player.uppercased())'S TURN \(recap.shotIndex) OF \(recap.total)",
                        clearedWicket: nil,
                        hitBall: nil,
                        becamePoison: false,
                        isMapPass: false
                    ))
                }
                continue
            } else {
                prevRecapShot = ""
            }

            let color = barColor
            let starburst = hasRedStarburst(cg)

            // Sample top-corner player cards on up to 6 frames so opponent name & 2-ball colors are detected even with no map peek (#505)
            if topCardSamples < 6 {
                let cards = detectTopCards(cg)
                if !cards.meBalls.isEmpty && !cards.otherBalls.isEmpty {
                    topCardSamples += 1
                    if cards.meBalls.count >= bestMeBalls.count {
                        bestMeBalls = cards.meBalls
                        bestOtherBalls = cards.otherBalls
                    }
                    if let opp = cards.opponentName, !opp.isEmpty {
                        opponentVotes[opp, default: 0] += 1
                    }
                }
            }

            // Swing-meter quality label ("GREEN / YELLOW / RED CONTACT") at left mid-screen (#445)
            // This is a 1-per-swing shot counter, NOT a ball hit!
            let swingCrop = cropNormalized(cg, x: 0.05, y: 0.40, w: 0.45, h: 0.08)
            let swingContact = swingCrop.flatMap { extractSwingContact(recognizeText($0, fast: true)) }

            // Mid-screen callout OCR only on starburst, turn switch, or wicket change
            var callout = ""
            if starburst || color != prevColor || (wk != nil && wk != prevWicket) {
                if let midCrop = cropNormalized(cg, x: 0.04, y: 0.25, w: 0.92, h: 0.60) {
                    callout = extractCallout(recognizeText(midCrop, fast: true))
                }
            }
            if starburst && callout.isEmpty {
                callout = "+1 SHOT!"
            }

            // Motion burst detector for muted recordings
            var motionSpike = false
            if audioSilent, let luma = extractLawnLuma(cg) {
                if let prev = prevLawnLuma, prev.count == luma.count {
                    var sumDiff = 0
                    for i in 0..<luma.count {
                        sumDiff += abs(Int(luma[i]) - Int(prev[i]))
                    }
                    let meanDiff = Double(sumDiff) / Double(max(1, luma.count))
                    if meanDiff > 14.0 && (t - lastMotionT) > 2.5 {
                        motionSpike = true
                        lastMotionT = t
                    }
                }
                prevLawnLuma = luma
            }

            var evLabel = ""
            var sure = true
            var clearedWk: Int? = nil
            var hitBall: BallColor? = nil
            var becamePoison = (barGoal == "hunt")

            // Ball hit detection (#520): if shots left jumps up (e.g. 1 -> 2) while wicket stayed the same, the ball hit another ball!
            let jumpedShotsSameWicket = (color == prevColor)
                && (prevShotsLeft != nil && shotsLeft != nil && shotsLeft! > prevShotsLeft!)
                && (wk == nil || prevWicket == nil || wk == prevWicket)
                && (t - lastHitT) > 2.0

            if jumpedShotsSameWicket {
                evLabel = "Ball Hit (+2 Shots)"
                lastHitT = t
                // In 1v1 (2 balls), we know the exact ball that was hit
                let others = game.orderedPlayers.map(\.ballColor).filter { $0 != color }
                if others.count == 1 { hitBall = others[0] }
            } else if let swing = swingContact, (t - lastSwingT) > 1.5 {
                evLabel = "Swing (\(swing))"
                lastSwingT = t
            } else if !callout.isEmpty && (callout != prevCallout || (t - lastCalloutT) > 3.0) {
                evLabel = callout
                prevCallout = callout
                lastCalloutT = t
                if callout == "WICKET CLEARED", let w = prevWicket ?? wk { clearedWk = w }
                if callout == "POISON!" {
                    // A ball can only become poison after wicket 14 — never while the HUD shows wicket 1..13
                    let knownWicket = wk ?? lastWicketByColor[color]
                    let isOnEarlyWicket = (knownWicket ?? 14) < 14
                    if !isOnEarlyWicket {
                        becamePoison = true
                    } else {
                        // Stray "POISON" OCR (e.g. opponent's poison indicator in frame) — ignore
                        evLabel = ""
                    }
                }
            } else if let w = wk, let pw = prevWicket, w != pw, color == prevColor {
                evLabel = "Wicket \(pw) → \(w)"
                if w > pw { clearedWk = pw }
            } else if color != prevColor {
                evLabel = "\(color.displayName) Turn"
            } else if let f = ft, let pf = prevDist, abs(f - pf) >= 2 {
                evLabel = "Shot / Move (\(pf) ft → \(f) ft)"
                sure = false
            } else if audioSilent && motionSpike {
                evLabel = "Visual shot / camera pan"
                sure = false
            }

            if !evLabel.isEmpty {
                var details: [String] = []
                if barGoal == "hunt" {
                    details.append("HUNT (POISON)")
                } else if barGoal == "stake" {
                    details.append("POISON STAKE")
                } else if barGoal == "turn" {
                    details.append("TURN STAKE")
                } else if let w = wk {
                    details.append("Wicket \(w)")
                }
                if let f = ft { details.append("\(f) ft") }
                if let sl = shotsLeft { details.append(sl == 1 ? "1 SHOT" : "\(sl) SHOTS") }

                let onMap = sustainedMapWindows.contains { t >= $0.0 && t <= $0.1 }
                let taggedLabel = onMap ? "[MAP PASS] \(evLabel)" : evLabel
                hudEvents.append(HUDEvent(
                    time: (t * 10.0).rounded() / 10.0,
                    ballColor: color,
                    eventLabel: taggedLabel,
                    wicket: wk,
                    distanceFt: ft,
                    shotsLeft: shotsLeft,
                    sure: sure,
                    detail: details.joined(separator: " • "),
                    clearedWicket: clearedWk,
                    hitBall: hitBall,
                    becamePoison: becamePoison,
                    isMapPass: onMap
                ))

                if !evLabel.hasSuffix("Turn") {
                    if visualMoments.isEmpty || (t - (visualMoments.last ?? -9.0)) > 2.5 {
                        visualMoments.append(t)
                    }
                }
            }

            prevColor = color
            if let wk {
                prevWicket = wk
                lastWicketByColor[color] = wk
            }
            if let sl = shotsLeft { prevShotsLeft = sl }
            if let ft { prevDist = ft }
        }

        var cardPlayers: [DetectedPlayerInfo] = []
        let winningOpponent = opponentVotes.max(by: { $0.value < $1.value })?.key
        if !bestMeBalls.isEmpty || !bestOtherBalls.isEmpty {
            let oppName = winningOpponent ?? "Opponent"
            for b in bestMeBalls {
                cardPlayers.append(DetectedPlayerInfo(playerName: "Dave", ballColor: b, teamName: nil, nextWicket: nil, isPoison: nil))
            }
            for b in bestOtherBalls {
                cardPlayers.append(DetectedPlayerInfo(playerName: oppName, ballColor: b, teamName: nil, nextWicket: nil, isPoison: nil))
            }
            cardPlayers.sort { $0.ballColor.orderIndex < $1.ballColor.orderIndex }
        } else if let winningOpponent {
            // Fallback when banner gave opponent name even if badges weren't clear
            cardPlayers = [
                DetectedPlayerInfo(playerName: "Dave", ballColor: .blue, teamName: nil, nextWicket: nil, isPoison: nil),
                DetectedPlayerInfo(playerName: winningOpponent, ballColor: .red, teamName: nil, nextWicket: nil, isPoison: nil)
            ]
        }

        return (hudEvents, visualMoments, cardPlayers)
    }

    // MARK: - Top-Corner Card Reader & Multi-Game Recording Detector (#505)

    /// Loose 3-letter name comparison (handles small OCR slips like `BOB` vs `DOD` per #505).
    static func namesRoughlyMatch(_ a: String, _ b: String) -> Bool {
        let ca = a.uppercased().filter { $0.isLetter || $0.isNumber }
        let cb = b.uppercased().filter { $0.isLetter || $0.isNumber }
        guard !ca.isEmpty && !cb.isEmpty else { return true }
        if ca == cb { return true }
        if ca.contains(cb) || cb.contains(ca) { return true }
        if ca.count >= 3 && cb.count >= 3 {
            if ca.prefix(3) == cb.prefix(3) || ca.suffix(3) == cb.suffix(3) { return true }
        }
        // 1-character edit tolerance for 3-letter names like BOB / DOD
        if ca.count == cb.count && ca.count <= 4 {
            let diffs = zip(ca, cb).filter { $0 != $1 }.count
            if diffs <= 1 { return true }
        }
        return false
    }

    /// Recognizes Dave's own card label (`YOU`, `Y0U`, `YU`, `YO`, `DAVE`) on either side (#519, #520, #521).
    static func isSelfCardLabel(_ raw: String) -> Bool {
        let up = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        let selfTokens: Set<String> = ["YOU", "Y0U", "YU", "YO", "Y0", "DAVE", "DAVID"]
        return selfTokens.contains(up)
    }

    static func cleanPlayerName(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "!", with: "I")
            .replacingOccurrences(of: "M1", with: "MI")
            .replacingOccurrences(of: "MIKEVR", with: "MIKE VR")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        s = String(s.unicodeScalars.filter { allowed.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let up = s.uppercased()
        let banned: Set<String> = ["YOU", "Y0U", "YU", "YO", "Y0", "OPPONENT", "WAITING", "PLAY", "TURN", "HOME", "MAP", "START", "ONLINE", "GAMES", "REPLAY", "POISON", "SETTINGS", "SOUND", "MUSIC", "AUDIO"]
        if s.count < 2 || s.count > 22 || banned.contains(up) || isSelfCardLabel(up) { return "" }
        if up == "MIKE VR" { return "Mike VR" }
        // Title-case all-caps names (keep short 2-3 char names tidy too)
        if s == up {
            return s.lowercased().capitalized
        }
        return s
    }

    /// Reads BOTH top-left and top-right corner cards using full-width `.accurate` Apple Vision OCR (#519, #520, #521).
    /// Does NOT require badge ring pixel matching to read player names — reads the generous top band (`y: 10%..22%`)
    /// and separates left card (`midX < 0.38`) vs right card (`midX > 0.62`), automatically swapping sides if `YOU`/`YU` is on the right!
    static func detectTopCards(_ cg: CGImage) -> (opponentName: String?, meBalls: [BallColor], otherBalls: [BallColor]) {
        guard cg.height > cg.width else { return (nil, [], []) }

        // 1. Generous full-width top-card band (10%..22% from top) with .accurate Vision OCR
        var leftTexts: [String] = []
        var rightTexts: [String] = []
        if let topBand = cropNormalized(cg, x: 0.0, y: 0.10, w: 1.0, h: 0.12) {
            let obs = recognizeTextObservations(topBand, fast: false)
            // Sort top-to-bottom so the name line (above the badge numbers) comes first
            let sorted = obs.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            for o in sorted {
                guard let raw = o.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty else { continue }
                // Skip pure numbers / single-letter badge tokens (e.g. "4", "13", "PS", "T")
                let lettersOnly = raw.filter(\.isLetter)
                guard lettersOnly.count >= 2 else { continue }
                let cx = o.boundingBox.midX
                if cx < 0.38 {
                    leftTexts.append(raw)
                } else if cx > 0.62 {
                    rightTexts.append(raw)
                }
            }
        }

        let leftIsMe = leftTexts.contains { isSelfCardLabel($0) }
        let rightIsMe = rightTexts.contains { isSelfCardLabel($0) }

        let leftName = leftTexts.compactMap { let c = cleanPlayerName($0); return c.isEmpty ? nil : c }.first
        let rightName = rightTexts.compactMap { let c = cleanPlayerName($0); return c.isEmpty ? nil : c }.first

        // 2. Best-effort ball badge color detection (bonus — never blocks name detection!)
        let layouts: [(y: CGFloat, leftXs: [CGFloat], rightXs: [CGFloat])] = [
            (0.1785, [0.056, 0.151], [0.849, 0.944]),
            (0.1641, [0.087], [0.911])
        ]
        var leftBalls: [BallColor] = []
        var rightBalls: [BallColor] = []
        for layout in layouts {
            var lf: [BallColor] = []
            var rf: [BallColor] = []
            for x in layout.leftXs {
                if let c = detectBadgeRingColor(cg, normX: x, normY: layout.y), !lf.contains(c) { lf.append(c) }
            }
            for x in layout.rightXs {
                if let c = detectBadgeRingColor(cg, normX: x, normY: layout.y), !rf.contains(c) && !lf.contains(c) { rf.append(c) }
            }
            if lf.count == layout.leftXs.count && rf.count == layout.rightXs.count {
                leftBalls = lf
                rightBalls = rf
                break
            }
        }

        // If names were read cleanly but badge rings weren't (e.g. orange active ring), default to Blue (left) / Red (right)
        if leftBalls.isEmpty && rightBalls.isEmpty && (leftIsMe || rightIsMe || leftName != nil || rightName != nil) {
            leftBalls = [.blue]
            rightBalls = [.red]
        }

        if rightIsMe && !leftIsMe {
            return (leftName, rightBalls, leftBalls)
        } else if leftIsMe && !rightIsMe {
            return (rightName, leftBalls, rightBalls)
        } else if let rightName {
            return (rightName, leftBalls, rightBalls)
        } else if let leftName {
            return (leftName, rightBalls, leftBalls)
        }
        return (nil, leftBalls, rightBalls)
    }

    private static func detectBadgeRingColor(_ cg: CGImage, normX: CGFloat, normY: CGFloat) -> BallColor? {
        // Sample left & right rim of the circular badge (radius ~ 0.030 width)
        let dx: CGFloat = 0.028
        let patchW: CGFloat = 0.012
        let patchH: CGFloat = 0.010
        let leftRect = cropNormalized(cg, x: max(0, normX - dx - patchW / 2), y: max(0, normY - patchH / 2), w: patchW, h: patchH)
        let rightRect = cropNormalized(cg, x: min(1 - patchW, normX + dx - patchW / 2), y: max(0, normY - patchH / 2), w: patchW, h: patchH)

        var rs: [Int] = [], gs: [Int] = [], bs: [Int] = []
        for patch in [leftRect, rightRect].compactMap({ $0 }) {
            guard let rgba = extractRGBA(patch) else { continue }
            let n = patch.width * patch.height
            for i in stride(from: 0, to: n * 4, by: 4) {
                rs.append(Int(rgba[i])); gs.append(Int(rgba[i + 1])); bs.append(Int(rgba[i + 2]))
            }
        }
        guard !rs.isEmpty else { return nil }
        rs.sort(); gs.sort(); bs.sort()
        let mid = rs.count / 2
        let r = rs[mid], g = gs[mid], b = bs[mid]
        let hi = max(r, max(g, b))
        let lo = min(r, min(g, b))
        if hi < 55 { return .black }
        if hi - lo < 55 { return nil }
        if b == hi && (b - r) > 65 && b > (g + 35) { return .blue }
        if r == hi {
            if g < 85 { return .red }
            if g > 140 { return .yellow }
            if g > 95 { return .orange }
        }
        if g == hi { return .green }
        return nil
    }

    /// Scans a video at 2 fps to detect whether it contains 1 or multiple Poison Croquet games (#505).
    /// Triggers a split when the top-corner opponent name or ball count changes across 3 consecutive gameplay frames.
    static func detectMultiGameSegments(
        videoURL: URL,
        onProgress: @Sendable (String) -> Void = { _ in }
    ) async -> [MultiGameSegment] {
        let asset = AVURLAsset(url: videoURL)
        let durCM = (try? await asset.load(.duration)) ?? .zero
        let duration = CMTimeGetSeconds(durCM).isFinite ? max(0.0, CMTimeGetSeconds(durCM)) : 0.0
        guard duration >= 4.0 else {
            return [MultiGameSegment(startTime: 0, endTime: duration, opponentName: nil, meBalls: [], otherBalls: [])]
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 540, height: 1200)
        let tol = CMTime(seconds: 0.15, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol

        onProgress("Checking for multiple games in recording…")

        struct Sample {
            let t: Double
            let opp: String?
            let meBalls: [BallColor]
            let otherBalls: [BallColor]
        }

        var samples: [Sample] = []
        let step = 1.0 // 1 fps with .accurate top-band OCR (fast even across 12 clips)
        var t = 0.5
        while t < duration {
            let cm = CMTime(seconds: t, preferredTimescale: 600)
            if let cg = try? await generator.image(at: cm).image {
                // Require a real gameplay HUD bar before counting a frame as gameplay (prevents settings menu false splits, #519!)
                let barText = cropNormalized(cg, x: 0.0, y: 0.84, w: 1.0, h: 0.07).map { recognizeText($0, fast: true) } ?? ""
                let (wk, ft) = parseWicketAndDist(barText)
                let sl = parseShotsLeft(barText)
                let goal = parseBarGoal(barText)
                guard sl != nil || wk != nil || ft != nil || goal != nil else {
                    t += step
                    continue
                }

                let cards = detectTopCards(cg)
                var opp = cards.opponentName
                if opp == nil {
                    if let banner = cropNormalized(cg, x: 0.16, y: 0.14, w: 0.68, h: 0.08),
                       let parsed = parseReplayBanner(recognizeText(banner, fast: false)) {
                        let c = cleanPlayerName(parsed.player)
                        if !c.isEmpty { opp = c }
                    }
                }
                if opp != nil || (!cards.meBalls.isEmpty && !cards.otherBalls.isEmpty) {
                    samples.append(Sample(t: t, opp: opp, meBalls: cards.meBalls, otherBalls: cards.otherBalls))
                }
            }
            t += step
        }

        guard !samples.isEmpty else {
            return [MultiGameSegment(startTime: 0, endTime: duration, opponentName: nil, meBalls: [], otherBalls: [])]
        }

        // Walk samples and require 3 consecutive frames with a different opponent or ball count to cut (#505)
        var cuts: [Double] = [0.0]
        var curOpp: String? = samples.first?.opp
        var curBallCount: Int = (samples.first?.meBalls.count ?? 0) + (samples.first?.otherBalls.count ?? 0)
        var streak = 0
        var streakStartT: Double = 0.0

        for s in samples {
            let totalBalls = s.meBalls.count + s.otherBalls.count
            let ballsChanged = (curBallCount > 0 && totalBalls != curBallCount)
            let oppChanged: Bool = {
                guard let a = curOpp, let b = s.opp else { return false }
                return !namesRoughlyMatch(a, b)
            }()

            if ballsChanged || oppChanged {
                if streak == 0 { streakStartT = s.t }
                streak += 1
                if streak >= 3 {
                    let cutTime = max(0.0, streakStartT - 0.25)
                    if cutTime - (cuts.last ?? 0.0) >= 4.0 && (duration - cutTime) >= 4.0 {
                        cuts.append(cutTime)
                    }
                    curOpp = s.opp ?? curOpp
                    curBallCount = totalBalls
                    streak = 0
                }
            } else {
                streak = 0
                if curOpp == nil, let o = s.opp { curOpp = o }
                if curBallCount == 0 { curBallCount = totalBalls }
            }
        }

        // Build segments with majority-vote opponent name and ball colors per segment
        var segments: [MultiGameSegment] = []
        let boundaries = cuts + [duration]
        for idx in 0..<(boundaries.count - 1) {
            let a = boundaries[idx]
            let b = boundaries[idx + 1]
            let segSamples = samples.filter { $0.t >= a && $0.t < b }
            var oppCounts: [String: Int] = [:]
            var bestMe: [BallColor] = []
            var bestOther: [BallColor] = []
            for s in segSamples {
                if let o = s.opp { oppCounts[o, default: 0] += 1 }
                if s.meBalls.count >= bestMe.count {
                    bestMe = s.meBalls
                    bestOther = s.otherBalls
                }
            }
            let topOpp = oppCounts.max(by: { $0.value < $1.value })?.key
            let seg = MultiGameSegment(
                startTime: a,
                endTime: b,
                opponentName: topOpp,
                meBalls: bestMe,
                otherBalls: bestOther
            )
            // Merge adjacent segments if they have the same opponent & ball count (e.g. before/after a settings menu, #519)
            if let prev = segments.last {
                let sameBallCount = prev.allBalls.count == seg.allBalls.count
                let sameOpp: Bool = {
                    if let oa = prev.opponentName, let ob = seg.opponentName {
                        return namesRoughlyMatch(oa, ob)
                    }
                    return prev.opponentName == nil || seg.opponentName == nil
                }()
                if sameBallCount && sameOpp {
                    segments[segments.count - 1] = MultiGameSegment(
                        startTime: prev.startTime,
                        endTime: seg.endTime,
                        opponentName: prev.opponentName ?? seg.opponentName,
                        meBalls: prev.meBalls.count >= seg.meBalls.count ? prev.meBalls : seg.meBalls,
                        otherBalls: prev.otherBalls.count >= seg.otherBalls.count ? prev.otherBalls : seg.otherBalls
                    )
                    continue
                }
            }
            segments.append(seg)
        }

        return segments.isEmpty
            ? [MultiGameSegment(startTime: 0, endTime: duration, opponentName: nil, meBalls: [], otherBalls: [])]
            : segments
    }

    private static func previousBallColor(before color: BallColor, in game: CroquetGame) -> BallColor {
        let ordered = game.orderedPlayers.map(\.ballColor)
        if let idx = ordered.firstIndex(of: color), !ordered.isEmpty {
            return ordered[(idx - 1 + ordered.count) % ordered.count]
        }
        return color == .blue ? .red : .blue
    }

    // MARK: - Map Scoreboard OCR (`map_NN.jpg`) — Reads Actual Pixel Color Per Panel (Fixes #376)

    private static func parseMapPlayers(mapImageURLs: [URL]) -> [DetectedPlayerInfo] {
        for url in mapImageURLs.reversed() {
            guard let img = UIImage(contentsOfFile: url.path),
                  let cg = img.cgImage,
                  let roi = cropNormalized(cg, x: 0.0, y: 0.44, w: 1.0, h: 0.28) else { continue }

            let observations = recognizeTextObservations(roi, fast: false)
            guard !observations.isEmpty else { continue }

            // Sort top-to-bottom (Vision y=1 is top, y=0 is bottom)
            let sorted = observations.sorted { $0.boundingBox.midY > $1.boundingBox.midY }

            var players: [DetectedPlayerInfo] = []
            var seenColors: Set<BallColor> = []
            var curColor: BallColor? = nil
            var curName: String = ""

            for obs in sorted {
                guard let raw = obs.topCandidates(1).first?.string else { continue }
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }
                let up = line.uppercased()

                // 1. Check if the text itself explicitly names a ball color
                if let matchedColor = BallColor.allCases.first(where: { up == $0.rawValue.uppercased() || up.hasPrefix($0.rawValue.uppercased() + " ") }) {
                    curColor = matchedColor
                    continue
                }

                // 2. Sample the actual pixel color behind/beside this text box (never guess by list order!)
                let boxColor = detectColorNearObservation(obs.boundingBox, in: roi)
                if let boxColor {
                    curColor = boxColor
                }

                let isPoisonStatusLine = (up == "POISON" || up == "POISON!" || up == "POISONED" || up.hasPrefix("POISON ") || up.hasSuffix(" POISON") || up.contains("HUNT"))
                    && !up.contains("POISON CROQUET")
                    && !up.contains("POISON STAKE")

                if up.contains("WICKET") || isPoisonStatusLine {
                    let (wk, _) = parseWicketAndDist(up)
                    // Never guess color by position (#376): skip if color wasn't reliably read
                    guard let color = curColor, !seenColors.contains(color) else {
                        curName = ""
                        curColor = nil
                        continue
                    }
                    // Never fill in placeholder color/generic names (#186, #376)
                    let trimmedName = curName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isPlaceholder = trimmedName.isEmpty
                        || trimmedName.caseInsensitiveCompare("Player") == .orderedSame
                        || BallColor.allCases.contains(where: { $0.rawValue.caseInsensitiveCompare(trimmedName) == .orderedSame })
                    guard !isPlaceholder else {
                        curName = ""
                        curColor = nil
                        continue
                    }

                    // A player showing Wicket 1..14 on the scoreboard is NOT poison
                    let actuallyPoison = (wk == nil) && isPoisonStatusLine
                    let finalName = trimmedName.caseInsensitiveCompare("YOU") == .orderedSame ? "Dave" : trimmedName
                    seenColors.insert(color)
                    players.append(DetectedPlayerInfo(
                        playerName: finalName,
                        ballColor: color,
                        teamName: nil,
                        nextWicket: wk,
                        isPoison: actuallyPoison
                    ))
                    curName = ""
                    curColor = nil
                } else if !["OPPONENT", "WAITING", "START", "HOME", "SCORES", "PLAYERS", "POISON CROQUET"].contains(where: { up.contains($0) }),
                          line.count >= 2 && line.count <= 24 {
                    curName = line
                    if let boxColor { curColor = boxColor }
                }
            }

            if !players.isEmpty { return players }
        }
        return []
    }

    /// Samples pixels inside and immediately to the left of a Vision text bounding box to identify the ball/panel color.
    private static func detectColorNearObservation(_ normBox: CGRect, in cg: CGImage) -> BallColor? {
        // Vision boundingBox has origin at bottom-left; CGImage cropping has origin at top-left
        let leftX = max(0.0, normBox.minX - 0.14)
        let rightX = min(1.0, normBox.maxX + 0.04)
        let topY = max(0.0, 1.0 - normBox.maxY - 0.03)
        let bottomY = min(1.0, 1.0 - normBox.minY + 0.03)
        let w = max(0.02, rightX - leftX)
        let h = max(0.02, bottomY - topY)

        guard let patch = cropNormalized(cg, x: leftX, y: topY, w: w, h: h),
              let rgba = extractRGBA(patch) else { return nil }
        let count = patch.width * patch.height
        guard count > 0 else { return nil }

        var redHits = 0, blueHits = 0, yellowHits = 0, greenHits = 0, orangeHits = 0
        for i in stride(from: 0, to: count * 4, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
            if r > 140 && (r - g) > 55 && (r - b) > 55 {
                redHits += 1
            } else if b > 140 && (b - r) > 50 && (b - g) > 15 {
                blueHits += 1
            } else if r > 180 && g > 155 && b < 80 {
                yellowHits += 1
            } else if g > 135 && (g - r) > 40 && (g - b) > 40 {
                greenHits += 1
            } else if r > 185 && g > 90 && g < 155 && b < 60 {
                orangeHits += 1
            }
        }

        let total = Double(count)
        let candidates: [(BallColor, Double)] = [
            (.red, Double(redHits) / total),
            (.blue, Double(blueHits) / total),
            (.yellow, Double(yellowHits) / total),
            (.green, Double(greenHits) / total),
            (.orange, Double(orangeHits) / total)
        ]
        if let best = candidates.max(by: { $0.1 < $1.1 }), best.1 > 0.06 {
            return best.0
        }
        return nil
    }

    private static func recognizeTextObservations(_ cgImage: CGImage, fast: Bool) -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fast ? .fast : .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        return request.results ?? []
    }

    // MARK: - Apple Vision OCR & Pixel Helpers

    private static func recognizeText(_ cgImage: CGImage, fast: Bool) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fast ? .fast : .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }

    private static func cropNormalized(_ cg: CGImage, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> CGImage? {
        let W = CGFloat(cg.width)
        let H = CGFloat(cg.height)
        let rect = CGRect(x: floor(x * W), y: floor(y * H), width: floor(w * W), height: floor(h * H))
        return cg.cropping(to: rect)
    }

    /// Detects the course from map_NN.jpg frames using `croquet_read.py`'s `ground(im)` color rules (#442, #445).
    private static func detectCourse(from mapImageURLs: [URL]) -> String? {
        for url in mapImageURLs.reversed() {
            guard let img = UIImage(contentsOfFile: url.path),
                  let cg = img.cgImage,
                  let patch = cropNormalized(cg, x: 0.07, y: 0.11, w: 0.86, h: 0.25),
                  let rgba = extractRGBA(patch) else { continue }
            let count = patch.width * patch.height
            guard count > 0 else { continue }
            var sumR = 0, sumG = 0
            var sandHits = 0, pondHits = 0
            for i in stride(from: 0, to: count * 4, by: 4) {
                let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
                sumR += r
                sumG += g
                if r > 125 && g > 78 && g < 155 && b < 100 && (r - g) > 22 && (g - b) > 25 {
                    sandHits += 1
                }
                if b > 115 && b < 185 && g > 85 && g < 155 && r < 85 {
                    pondHits += 1
                }
            }
            let rMean = Double(sumR) / Double(count)
            let gMean = Double(sumG) / Double(count)
            if rMean > gMean + 20.0 {
                return "Pyramids"
            }
            let sandFrac = Double(sandHits) / Double(count)
            let pondFrac = Double(pondHits) / Double(count)
            if sandFrac > 0.025 && pondFrac > 0.012 {
                return "Tour Championship"
            }
        }
        return nil
    }

    private static func detectTurnColor(_ cg: CGImage, allowBlack: Bool = false) -> BallColor? {
        guard let bar = cropNormalized(cg, x: 0.0, y: 0.84, w: 1.0, h: 0.06) else { return nil }
        guard let rgba = extractRGBA(bar) else { return nil }
        let count = bar.width * bar.height
        guard count > 0 else { return nil }

        var redHits = 0
        var blueHits = 0
        var yellowHits = 0
        var greenHits = 0
        var orangeHits = 0
        var blackHits = 0

        for i in stride(from: 0, to: count * 4, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
            let hi = max(r, max(g, b))
            if hi < 48 {
                blackHits += 1
            } else if r > 135 && (r - g) > 55 && (r - b) > 55 {
                redHits += 1
            } else if b > 135 && (b - r) > 50 && (b - g) > 15 {
                blueHits += 1
            } else if r > 175 && g > 140 && b < 85 {
                yellowHits += 1
            } else if g > 135 && (g - r) > 40 && (g - b) > 40 {
                greenHits += 1
            } else if r > 180 && g > 90 && g < 155 && b < 60 {
                orangeHits += 1
            }
        }

        let total = Double(count)
        let colored: [(BallColor, Double)] = [
            (.red, Double(redHits) / total),
            (.blue, Double(blueHits) / total),
            (.yellow, Double(yellowHits) / total),
            (.green, Double(greenHits) / total),
            (.orange, Double(orangeHits) / total)
        ]
        if let best = colored.max(by: { $0.1 < $1.1 }), best.1 > 0.22 {
            return best.0
        }
        // Black ball turns have a solid dark bar (only accepted when HUD text is present so dark menus don't trigger it, #445)
        if allowBlack && (Double(blackHits) / total) > 0.35 {
            return .black
        }
        return nil
    }

    private static func hasRedStarburst(_ cg: CGImage) -> Bool {
        guard let roi = cropNormalized(cg, x: 0.04, y: 0.25, w: 0.56, h: 0.25),
              let rgba = extractRGBA(roi) else { return false }
        let count = roi.width * roi.height
        guard count > 0 else { return false }
        var hits = 0
        for i in stride(from: 0, to: count * 4, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
            if r > 180 && g < 65 && b < 65 { hits += 1 }
        }
        return (Double(hits) / Double(count)) >= 0.018
    }

    private static func extractLawnLuma(_ cg: CGImage) -> [UInt8]? {
        guard let roi = cropNormalized(cg, x: 0.0, y: 0.20, w: 1.0, h: 0.60) else { return nil }
        // Downsample to 90x90 grayscale for fast motion diff
        let w = 90, h = 90
        var gray = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(
            data: &gray,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        ctx.draw(roi, in: CGRect(x: 0, y: 0, width: w, height: h))
        return gray
    }

    private static func extractRGBA(_ cg: CGImage) -> [UInt8]? {
        let w = cg.width, h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return rgba
    }

    // MARK: - Regex Text Parsers (Matches croquet_scan.py)

    static func parseWicketAndDist(_ text: String) -> (Int?, Int?) {
        let up = text.uppercased()
        var wk: Int? = nil
        var ft: Int? = nil
        if let m = firstCapture(pattern: #"WICKET\s*(\d+)"#, in: up) {
            wk = Int(m)
        }
        if let m = firstCapture(pattern: #"(\d+)\s*FT"#, in: up) {
            ft = Int(m)
        }
        return (wk, ft)
    }

    static func parseShotsLeft(_ text: String) -> Int? {
        let up = text.uppercased()
        if let m = firstCapture(pattern: #"(\d+)\s*SH[O0]TS?"#, in: up) {
            return Int(m)
        }
        return nil
    }

    /// Parses special bar goals from `croquet_read.py` (`HUNT`, `POISON STAKE`, `TURN STAKE`).
    static func parseBarGoal(_ text: String) -> String? {
        let up = text.uppercased()
        if up.contains("HUNT") { return "hunt" }
        if up.contains("POISON STAKE") { return "stake" }
        if up.contains("TURN STAKE") { return "turn" }
        return nil
    }

    /// Parses opponent replay banner (`REPLAYING MIKE VR'S TURN - 1 OF 4`, #445).
    static func parseReplayBanner(_ text: String) -> (player: String, shotIndex: Int, total: Int)? {
        let up = text.uppercased().replacingOccurrences(of: "\n", with: " ")
        guard up.contains("REPLAYING") && up.contains("TURN") else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"REPLAYING\s+(.+?)(?:'S)?\s+TURN[^\d]*(\d+)\s*OF\s*(\d+)"#),
              let match = regex.firstMatch(in: up, range: NSRange(up.startIndex..., in: up)),
              match.numberOfRanges == 4,
              let r1 = Range(match.range(at: 1), in: up),
              let r2 = Range(match.range(at: 2), in: up),
              let r3 = Range(match.range(at: 3), in: up),
              let idx = Int(up[r2]),
              let total = Int(up[r3]) else {
            return nil
        }
        let name = String(up[r1]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (name.isEmpty ? "Opponent" : name, idx, total)
    }

    /// Swing-meter timing contact label (`GREEN / YELLOW / RED CONTACT` = swing quality, NOT a ball hit, #445).
    static func extractSwingContact(_ text: String) -> String? {
        let up = text.uppercased()
        if up.contains("GREEN CONTACT") { return "Green Contact" }
        if up.contains("YELLOW CONTACT") { return "Yellow Contact" }
        if up.contains("RED CONTACT") { return "Red Contact" }
        return nil
    }

    static func extractCallout(_ text: String) -> String {
        let up = text.uppercased()
        let pairs: [(String, String)] = [
            ("WICKET CLEARED", "WICKET CLEARED"),
            ("+1 SHOT", "+1 SHOT!"),
            ("+2 SHOT", "+2 SHOTS!"),
            ("OUT OF BOUNDS", "OUT OF BOUNDS"),
            ("GAME OVER", "GAME OVER")
        ]
        for (needle, label) in pairs where up.contains(needle) {
            return label
        }
        // Only match an explicit POISON! callout banner — never "POISON CROQUET", "POISON STAKE", or stray opponent labels
        let lines = up.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        for line in lines {
            if line == "POISON!" || line == "POISON" || line == "YOU ARE POISON!" || line == "BECAME POISON" {
                return "POISON!"
            }
        }
        return ""
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }
}
