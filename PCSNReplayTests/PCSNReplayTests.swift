import XCTest
@testable import PCSNReplay

final class PCSNReplayTests: XCTestCase {

    func testPoisonCroquetRulesMathAndWicketReset() {
        let game = CroquetGame(
            title: "Test Game",
            players: [
                PlayerBall(playerName: "Dave", ballColor: .red, nextWicket: 4),
                PlayerBall(playerName: "Mike VR", ballColor: .blue, nextWicket: 4),
                PlayerBall(playerName: "Pete", ballColor: .yellow, nextWicket: 5)
            ]
        )

        let shots: [ShotEntry] = [
            // Shot 1 (LAST): hits yellow -> +2 shots
            ShotEntry(shotNumber: 1, ballColor: .red, playerName: "Dave", struckTime: 10.0, actionSummary: "Hits yellow", hitBalls: [.yellow]),
            // Shot 2: sends yellow away, no bonus -> 1 left
            ShotEntry(shotNumber: 2, ballColor: .red, playerName: "Dave", struckTime: 14.0, actionSummary: "Sends yellow"),
            // Shot 3 (LAST): hits blue -> +2 shots
            ShotEntry(shotNumber: 3, ballColor: .red, playerName: "Dave", struckTime: 18.0, actionSummary: "Hits blue", hitBalls: [.blue]),
            // Shot 4: clears wicket 4 -> wipes saved shot, leaves 1
            ShotEntry(shotNumber: 4, ballColor: .red, playerName: "Dave", struckTime: 22.0, actionSummary: "Clears wicket 4", clearedWickets: [4]),
            // Shot 5 (LAST): misses -> 0 left, turn over
            ShotEntry(shotNumber: 5, ballColor: .red, playerName: "Dave", struckTime: 26.0, actionSummary: "Rolls short")
        ]

        let validated = PoisonCroquetRules.validateAndAnnotate(shots, initialGame: game)
        XCTAssertEqual(validated.count, 5)
        XCTAssertTrue(validated[0].isLastShot)
        XCTAssertEqual(validated[0].shotsLeftAfter, 2)
        XCTAssertEqual(validated[1].shotsLeftAfter, 1)
        XCTAssertTrue(validated[2].isLastShot)
        XCTAssertEqual(validated[2].shotsLeftAfter, 2)
        XCTAssertEqual(validated[3].shotsLeftAfter, 1)
        XCTAssertTrue(validated[4].isLastShot)
        XCTAssertEqual(validated[4].shotsLeftAfter, 0)

        let updatedGame = PoisonCroquetRules.apply(shots: validated, to: game)
        XCTAssertEqual(updatedGame.player(for: .red)?.nextWicket, 5)
        XCTAssertEqual(updatedGame.currentTurnColor, .yellow)
    }

    func testRulesFlagsMismatchWhenTurnContinuesAfterZero() {
        let shots: [ShotEntry] = [
            ShotEntry(shotNumber: 1, ballColor: .yellow, playerName: "Pete", struckTime: 5.0, actionSummary: "No event logged"),
            ShotEntry(shotNumber: 2, ballColor: .yellow, playerName: "Pete", struckTime: 8.0, actionSummary: "Still shooting")
        ]
        let validated = PoisonCroquetRules.validateAndAnnotate(shots)
        XCTAssertEqual(validated[0].confidence, .check)
        XCTAssertNotNil(validated[0].checkReason)
    }

    func testDoubleChimeAudioDetectionAt195Hz() {
        // Synthesize 2.0 seconds of 16 kHz mono audio with two 195 Hz chimes spaced 0.14 s apart
        let sr = 16_000
        let total = sr * 2
        var samples = [Float](repeating: 0, count: total)

        func addChime(at startSec: Double, duration: Double = 0.06) {
            let s0 = Int(startSec * Double(sr))
            let len = Int(duration * Double(sr))
            for i in 0..<len where (s0 + i) < total {
                let t = Double(i) / Double(sr)
                let env = sin(Double.pi * Double(i) / Double(len))
                samples[s0 + i] += Float(0.35 * env * sin(2.0 * Double.pi * 195.0 * t))
            }
        }

        addChime(at: 0.50)
        addChime(at: 0.64)

        let events = OnDeviceVideoProcessor.detectSoundsFromPCM(samples)
        let chimes = events.filter { $0.kind == .chime }
        XCTAssertGreaterThanOrEqual(chimes.count, 2, "10 ms hop should resolve two close 195 Hz chimes")
    }

    func testHeyGenPronunciationFixes() {
        let input = "Mike VR and V1ctor battle at Dino Valley."
        let fixed = PCSNPrepFormatter.applyHeyGenPronunciation(input)
        XCTAssertEqual(fixed, "Mike V.R. and Victor battle at Dyno Valley.")
    }

    func testZipPackagerCreatesValidArchive() throws {
        let tmp = FileManager.default.temporaryDirectory
        let zipURL = tmp.appendingPathComponent("pcsn_unit_test_\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let entries = [
            ZipPackager.Entry(archivePath: "Match_A/01_Clip_1.txt", data: Data("hello croquet".utf8)),
            ZipPackager.Entry(archivePath: "Match_A/report.md", data: Data("# PCSN Report".utf8))
        ]
        let out = try ZipPackager.createZip(entries: entries, at: zipURL)
        let bytes = try Data(contentsOf: out)
        // Standard PKZIP Local File Header signature: 50 4B 03 04
        XCTAssertEqual(Array(bytes.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertGreaterThan(bytes.count, 100)
    }

    func testZipPackagerSplitsOverLimit() throws {
        let tmp = FileManager.default.temporaryDirectory
        let base = "pcsn_split_test_\(UUID().uuidString)"
        let entries = [
            ZipPackager.Entry(archivePath: "Match/01.bin", data: Data(repeating: 0x11, count: 600)),
            ZipPackager.Entry(archivePath: "Match/02.bin", data: Data(repeating: 0x22, count: 600)),
            ZipPackager.Entry(archivePath: "Match/03.bin", data: Data(repeating: 0x33, count: 600))
        ]
        let urls = try ZipPackager.createSplitZips(entries: entries, directory: tmp, baseName: base, maxPartBytes: 1000)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

        XCTAssertEqual(urls.count, 3)
        XCTAssertTrue(urls[0].lastPathComponent.hasSuffix("_part1of3.zip"))
        XCTAssertTrue(urls[2].lastPathComponent.hasSuffix("_part3of3.zip"))
        for url in urls {
            let bytes = try Data(contentsOf: url)
            XCTAssertEqual(Array(bytes.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        }
    }

    func testResilientVisionJSONParsingWithMessyLLMTypes() throws {
        let messy = """
        Here is your analysis:
        ```json
        {
          "summary": "Magnus clears wicket 7.",
          "shots": [
            {
              "shotNumber": "1",
              "ballColor": "Blue",
              "playerName": null,
              "struckTime": "1:04.5",
              "actionSummary": "Clears wicket 7",
              "actionTime": "65.2s",
              "clearedWickets": ["W7"],
              "shotsLeftAfter": "1"
            }
          ],
          "highlights": [
            { "rank": "1", "title": "Clutch shot", "timestamp": "1:04.5", "whyItMatters": "Big wicket" }
          ],
          "broadcastPrep": {
            "storyTitle": "Magnus at Pyramids",
            "hookIdea": "One shot left.",
            "editBeats": [
              { "timeRange": "0:00-0:05", "treatment": "Opener", "sourceTimestamp": 64.5 }
            ]
          }
        }
        ```
        """
        let game = CroquetGame(title: "Magnus at Pyramids", players: [PlayerBall(playerName: "Magnus", ballColor: .blue)])
        let parsed = try VisionAnalyzerService().parseJSONResponse(messy, game: game)
        XCTAssertEqual(parsed.shots.count, 1)
        XCTAssertEqual(parsed.shots[0].struckTime, 64.5, accuracy: 0.01)
        XCTAssertEqual(parsed.shots[0].clearedWickets, [7])
        XCTAssertEqual(parsed.shots[0].playerName, "Magnus")
        XCTAssertEqual(parsed.highlights.first?.timestamp ?? 0, 64.5, accuracy: 0.01)
        XCTAssertEqual(parsed.broadcastPrep?.editBeats.first?.sourceTimestamp, "64.5")
    }

    func testSHA256DuplicateFileFingerprint() throws {
        let tmp = FileManager.default.temporaryDirectory
        let f1 = tmp.appendingPathComponent("dup_a_\(UUID().uuidString).bin")
        let f2 = tmp.appendingPathComponent("dup_b_\(UUID().uuidString).bin")
        let f3 = tmp.appendingPathComponent("dup_c_\(UUID().uuidString).bin")
        defer {
            try? FileManager.default.removeItem(at: f1)
            try? FileManager.default.removeItem(at: f2)
            try? FileManager.default.removeItem(at: f3)
        }
        try Data("same video bytes".utf8).write(to: f1)
        try Data("same video bytes".utf8).write(to: f2)
        try Data("different video bytes".utf8).write(to: f3)

        let h1 = AppStore.sha256Hex(of: f1)
        let h2 = AppStore.sha256Hex(of: f2)
        let h3 = AppStore.sha256Hex(of: f3)
        XCTAssertNotNil(h1)
        XCTAssertEqual(h1, h2)
        XCTAssertNotEqual(h1, h3)
    }

    func testOnDeviceHUDTextParsers() {
        let (wk, ft) = OnDeviceHUDAnalyzer.parseWicketAndDist("WICKET 9 • 14 FT • 1 SHOT")
        XCTAssertEqual(wk, 9)
        XCTAssertEqual(ft, 14)
        XCTAssertEqual(OnDeviceHUDAnalyzer.parseShotsLeft("2 SHOTS"), 2)
        XCTAssertEqual(OnDeviceHUDAnalyzer.extractCallout("NICE! WICKET CLEARED"), "WICKET CLEARED")
        XCTAssertEqual(OnDeviceHUDAnalyzer.extractCallout("YELLOW CONTACT"), "")
        XCTAssertEqual(OnDeviceHUDAnalyzer.extractSwingContact("YELLOW CONTACT"), "Yellow Contact")
        XCTAssertEqual(OnDeviceHUDAnalyzer.extractSwingContact("GREEN CONTACT"), "Green Contact")
        XCTAssertEqual(OnDeviceHUDAnalyzer.parseBarGoal("HUNT RED • 12 FT"), "hunt")
        XCTAssertEqual(OnDeviceHUDAnalyzer.parseBarGoal("POISON STAKE • 9 FT"), "stake")
        XCTAssertEqual(OnDeviceHUDAnalyzer.parseBarGoal("TURN STAKE • 4 FT"), "turn")
        let banner = OnDeviceHUDAnalyzer.parseReplayBanner("REPLAYING MIKE VR'S TURN - 2 OF 4")
        XCTAssertEqual(banner?.player, "MIKE VR")
        XCTAssertEqual(banner?.shotIndex, 2)
        XCTAssertEqual(banner?.total, 4)
    }

    func testRulesDoesNotSpamErrorsOnTurnMarkersChimesAndMapPass() {
        let shots: [ShotEntry] = [
            ShotEntry(shotNumber: 1, ballColor: .blue, playerName: "David", struckTime: 1.5, actionSummary: "Blue Turn (Wicket 4 • 1 ft • 1 SHOT)", shotsLeftAfter: 1),
            ShotEntry(shotNumber: 2, ballColor: .blue, playerName: "David", struckTime: 3.7, actionSummary: "CHIME (Wicket / Stake) (195 Hz score chime (+1 shot))", shotsLeftAfter: 1),
            ShotEntry(shotNumber: 3, ballColor: .blue, playerName: "David", struckTime: 10.9, actionSummary: "[MAP PASS] CHIME (Wicket / Stake)", shotsLeftAfter: 1)
        ]
        let validated = PoisonCroquetRules.validateAndAnnotate(shots)
        XCTAssertEqual(validated[0].confidence, .sure)
        XCTAssertEqual(validated[1].confidence, .sure)
        XCTAssertEqual(validated[2].confidence, .sure)
        XCTAssertEqual(validated[1].shotsLeftAfter, 1)
    }

    func testLegacyProcessedMediaArtifactsDecodesWithoutMapWindows() throws {
        let legacyJSON = """
        {"durationSeconds": 40.2, "width": 1284, "height": 2778, "overviewImageName": "overview.jpg", "closeupImageNames": [], "mapImageNames": [], "mapTimestamps": [], "zoomImageNames": [], "sounds": [], "processingSeconds": 3.2}
        """
        let decoded = try JSONDecoder().decode(ProcessedMediaArtifacts.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.durationSeconds, 40.2, accuracy: 0.01)
        XCTAssertTrue(decoded.mapWindowStarts.isEmpty)
        XCTAssertTrue(decoded.mapWindowEnds.isEmpty)
    }

    func testFalsePositivePoisonPrevention() {
        XCTAssertEqual(OnDeviceHUDAnalyzer.extractCallout("POISON CROQUET"), "")
        XCTAssertEqual(OnDeviceHUDAnalyzer.extractCallout("AIM FOR POISON STAKE"), "")
        XCTAssertEqual(OnDeviceHUDAnalyzer.extractCallout("POISON!"), "POISON!")

        let game = CroquetGame(
            title: "Dave vs Mary",
            players: [
                PlayerBall(playerName: "Dave", ballColor: .blue, nextWicket: 7, isPoison: false),
                PlayerBall(playerName: "Mary", ballColor: .red, nextWicket: 16, isPoison: true)
            ]
        )
        let strayPoisonShot = ShotEntry(
            shotNumber: 1,
            ballColor: .blue,
            playerName: "Dave",
            struckTime: 5.0,
            actionSummary: "POISON!",
            hitPoisonStake: true,
            isPoisonBall: true
        )
        let updated = PoisonCroquetRules.apply(shots: [strayPoisonShot], to: game)
        XCTAssertFalse(updated.player(for: .blue)?.isPoison ?? true)
        XCTAssertTrue(updated.player(for: .red)?.isPoison ?? false)
    }

    func testClashReplayStringPublicIDDecoding() {
        let dict: [String: Any] = [
            "id": "0f3a12bc99887766",
            "title": "War Attack #1",
            "player_name": "Dave",
            "status": "New",
            "broadcast_permission": true,
            "analysis": "draft",
            "bytes": 24_000_000
        ]
        let parsed = BNSNCloudService.parseClashReplayDict(dict)
        XCTAssertEqual(parsed?.id, "0f3a12bc99887766")
        XCTAssertEqual(parsed?.analysisState, "draft")
    }

    func testBuildFactsUsesHighestObservedWicket() {
        let game = CroquetGame(
            title: "Test",
            players: [PlayerBall(playerName: "Dave", ballColor: .blue, nextWicket: 1)]
        )
        var clip = ReplayClip(
            gameID: game.id,
            label: "Clip 1",
            originalFilename: "c1.mp4",
            localVideoRelativePath: "videos/c1.mp4",
            artifactsFolderRelativePath: "artifacts/c1"
        )
        clip.analysis = ReplayAnalysisResult(
            summary: "Test",
            shots: [
                ShotEntry(shotNumber: 1, ballColor: .blue, playerName: "Dave", struckTime: 2.0, actionSummary: "Blue Turn (Wicket 8 • 5 ft • 1 SHOT)")
            ]
        )
        let facts = BNSNCloudService.buildFacts(game: game, clip: clip, includeNextWickets: true)
        let players = facts["players"] as? [[String: Any]]
        XCTAssertEqual(players?.first?["next"] as? String, "8")
    }

    func testDefaultGameTitleUsesDateAndOpponent() {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 29; comps.hour = 12
        let date = Calendar.current.date(from: comps) ?? Date()

        let oneVsOne = [
            PlayerBall(playerName: "Dave", ballColor: .blue),
            PlayerBall(playerName: "Mary", ballColor: .red)
        ]
        XCTAssertEqual(CroquetGame.defaultTitle(players: oneVsOne, date: date), "Dec 29 · vs Mary")

        let multi = [
            PlayerBall(playerName: "Dave", ballColor: .blue),
            PlayerBall(playerName: "Mary", ballColor: .red),
            PlayerBall(playerName: "Bob", ballColor: .black)
        ]
        XCTAssertEqual(CroquetGame.defaultTitle(players: multi, date: date), "Dec 29 · vs Mary & Bob")

        let empty = CroquetGame.defaultTitle(players: [], date: date)
        XCTAssertEqual(empty, "Dec 29 · New Match")
        XCTAssertTrue(CroquetGame.isPlaceholderTitle(empty))

        // Same-day #2 numbering
        let second = CroquetGame.uniqueDefaultTitle(
            players: oneVsOne,
            date: date,
            existingTitles: ["Dec 29 · vs Mary"]
        )
        XCTAssertEqual(second, "Dec 29 · vs Mary #2")

        // Loose opponent name matching (BOB vs DOD per #505)
        XCTAssertTrue(OnDeviceHUDAnalyzer.namesRoughlyMatch("BOB", "DOD"))
        XCTAssertTrue(OnDeviceHUDAnalyzer.namesRoughlyMatch("MIKE VR", "Mike VR"))
        XCTAssertFalse(OnDeviceHUDAnalyzer.namesRoughlyMatch("BOB", "MIKE VR"))

        // YOU / Y0U / YU / YO recognized as Dave, never as opponent (#521)
        XCTAssertTrue(OnDeviceHUDAnalyzer.isSelfCardLabel("YOU"))
        XCTAssertTrue(OnDeviceHUDAnalyzer.isSelfCardLabel("YU"))
        XCTAssertTrue(OnDeviceHUDAnalyzer.isSelfCardLabel("Y0U"))
        XCTAssertTrue(OnDeviceHUDAnalyzer.isSelfCardLabel("YO"))
        XCTAssertEqual(OnDeviceHUDAnalyzer.cleanPlayerName("YU"), "")
        XCTAssertEqual(OnDeviceHUDAnalyzer.cleanPlayerName("MAGNUS"), "Magnus")

        // Look For note composition (#518)
        let composed = BNSNCloudService.composeReplayNotes(lookForNote: "Double wicket at 0:19", existingNotes: "On-device scan summary")
        XCTAssertTrue(composed.hasPrefix("Look for: Double wicket at 0:19"))
        XCTAssertTrue(composed.contains("On-device scan summary"))
    }
}
