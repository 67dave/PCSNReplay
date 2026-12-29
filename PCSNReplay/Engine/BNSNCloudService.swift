import Foundation

/// Live client for `bnsn.online` Website v0.216 (`MAC-APP-FORMAT.md`).
/// Uses `Authorization: Bearer <appKey>` to read PCSN broadcasts, download/play saved videos,
/// and upload on-device scan bundles via `POST /bnadmin/handoffs/post`.
struct BNSNCloudService {

    enum CloudError: LocalizedError {
        case missingCredentials
        case invalidURL(String)
        case httpError(Int, String)
        case invalidPayload(String)

        var errorDescription: String? {
            switch self {
            case .missingCredentials:
                return "Enter your bnsn.online App API Key in Settings to connect."
            case .invalidURL(let s):
                return "Invalid bnsn.online URL: \(s)"
            case .httpError(let code, let msg):
                if code == 401 { return "bnsn.online rejected the API key (401). Check Settings." }
                return "bnsn.online error (\(code)): \(msg)"
            case .invalidPayload(let msg):
                return "Unexpected response from bnsn.online: \(msg)"
            }
        }
    }

    let baseURL: String
    let apiKey: String

    private var cleanBase: String {
        var b = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if b.isEmpty { b = "https://bnsn.online" }
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }

    private var cleanKey: String {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Broadcasts

    /// Lists broadcasts filtered by `network` (default `"PCSN"`).
    func fetchBroadcasts(network: String = "PCSN") async throws -> [BNSNBroadcastSummary] {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let encodedNet = network.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? network
        let urlStr = "\(cleanBase)/bnadmin/api/broadcasts?network=\(encodedNet)"
        let data = try await get(urlString: urlStr)

        let root = try JSONSerialization.jsonObject(with: data)
        let list: [[String: Any]]
        if let arr = root as? [[String: Any]] {
            list = arr
        } else if let dict = root as? [String: Any], let arr = dict["broadcasts"] as? [[String: Any]] {
            list = arr
        } else {
            throw CloudError.invalidPayload("Expected broadcasts list")
        }

        return list.compactMap { parseBroadcastSummary($0) }
    }

    /// Fetches full details, parts (script/rundown), files (saved videos), and scans for one broadcast.
    func fetchBroadcastDetail(id: Int) async throws -> BNSNBroadcastDetail {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let data = try await get(urlString: "\(cleanBase)/bnadmin/api/broadcasts/\(id)")

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudError.invalidPayload("Expected broadcast object")
        }
        let obj = (root["broadcast"] as? [String: Any]) ?? root
        guard let summary = parseBroadcastSummary(obj) else {
            throw CloudError.invalidPayload("Missing broadcast id/title")
        }

        let parts = obj["parts"] as? [String: Any] ?? [:]
        let script = extractPartText(parts["script"])
        let graphics = extractPartText(parts["graphics"])
        let notes = extractPartText(parts["notes"])
        let rundown = extractRundown(parts["rundown"])

        let rawFiles = (obj["files"] as? [[String: Any]]) ?? []
        let files = rawFiles.compactMap { parseCloudFile($0) }

        let rawScans = (obj["scans"] as? [[String: Any]]) ?? []
        let scans: [BNSNScanEntry] = rawScans.enumerated().map { idx, sc in
            let scFiles = (sc["files"] as? [[String: Any]] ?? []).compactMap { parseCloudFile($0) }
            let scID = stringVal(sc["id"]) ?? "scan-\(idx + 1)"
            let note = stringVal(sc["note"]) ?? "Scan #\(idx + 1)"
            let savedAt = stringVal(sc["saved_at"]) ?? stringVal(sc["created_at"])
            return BNSNScanEntry(id: scID, note: note, savedAt: savedAt, files: scFiles)
        }

        return BNSNBroadcastDetail(
            summary: summary,
            script: script,
            graphics: graphics,
            notes: notes,
            rundown: rundown,
            files: files,
            scans: scans
        )
    }

    /// Downloads any cloud file (saved PCSN video, audio, or still) using the same Bearer key and caches it locally.
    func downloadFile(_ file: BNSNCloudFile, toCacheDir cacheDir: URL) async throws -> URL {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let safeName = ZipPackager.sanitizeFilename(
            URL(fileURLWithPath: file.name).deletingPathExtension().lastPathComponent
        )
        let ext = URL(fileURLWithPath: file.name).pathExtension
        let finalName = ext.isEmpty ? safeName : "\(safeName).\(ext)"
        let localURL = cacheDir.appendingPathComponent(finalName)

        if FileManager.default.fileExists(atPath: localURL.path) {
            return localURL
        }

        let fullURLString = file.url.hasPrefix("http") ? file.url : "\(cleanBase)\(file.url.hasPrefix("/") ? "" : "/")\(file.url)"
        guard let url = URL(string: fullURLString) else {
            throw CloudError.invalidURL(fullURLString)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 180

        let (tempURL, response) = try await URLSession.shared.download(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CloudError.invalidPayload("No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CloudError.httpError(http.statusCode, "Download failed for \(file.name)")
        }
        if FileManager.default.fileExists(atPath: localURL.path) {
            try FileManager.default.removeItem(at: localURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: localURL)
        return localURL
    }

    /// Uploads an on-device scan bundle (`draft-log.md`, `sounds.csv`, `overview.jpg`, `map_NN.jpg`, `closeup_NN.jpg`)
    /// to an existing PCSN broadcast via `POST /bnadmin/handoffs/post` (`kind=scan`, `broadcast=<id>`).
    func uploadScan(
        broadcastID: Int,
        note: String,
        files: [(name: String, data: Data, mimeType: String)]
    ) async throws {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        // Per MAC-APP-FORMAT.md: verify key with a small GET before sending a big multipart upload
        _ = try await fetchBroadcasts(network: "PCSN")

        guard let url = URL(string: "\(cleanBase)/bnadmin/handoffs/post") else {
            throw CloudError.invalidURL("\(cleanBase)/bnadmin/handoffs/post")
        }

        let boundary = "PCSNBoundary-\(UUID().uuidString)"
        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("kind", "scan")
        appendField("broadcast", "\(broadcastID)")
        appendField("note", note)

        for f in files {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"files\"; filename=\"\(f.name)\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: \(f.mimeType)\r\n\r\n".data(using: .utf8)!)
            body.append(f.data)
            body.append("\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 180
        req.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CloudError.invalidPayload("No HTTP response")
        }
        if (200..<300).contains(http.statusCode) {
            return
        }
        let message = parseErrorMessage(data)
        // Per MAC-APP-FORMAT.md: "Sending the same file again is refused with 'already has that file'; treat that as done."
        if message.lowercased().contains("already has that file") {
            return
        }
        throw CloudError.httpError(http.statusCode, message)
    }

    // MARK: - Website v0.217 PCSN Games & Replays (`PCSN-APP-FORMAT.md`)

    func fetchPCSNGames() async throws -> [BNSNPCSNGame] {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let data = try await get(urlString: "\(cleanBase)/bnadmin/api/pcsn/games")
        let root = try JSONSerialization.jsonObject(with: data)
        let list: [[String: Any]]
        if let arr = root as? [[String: Any]] {
            list = arr
        } else if let dict = root as? [String: Any], let arr = dict["games"] as? [[String: Any]] {
            list = arr
        } else {
            throw CloudError.invalidPayload("Expected PCSN games list")
        }
        return list.compactMap { parsePCSNGame($0) }
    }

    /// Fetches BNSN (Clash of Clans) Replay Center submissions (`GET /bnadmin/api/replays`).
    func fetchClashReplays() async throws -> [BNSNClashReplay] {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let data = try await get(urlString: "\(cleanBase)/bnadmin/api/replays")
        let root = try JSONSerialization.jsonObject(with: data)
        let list: [[String: Any]]
        if let arr = root as? [[String: Any]] {
            list = arr
        } else if let dict = root as? [String: Any], let arr = dict["replays"] as? [[String: Any]] {
            list = arr
        } else {
            throw CloudError.invalidPayload("Expected BNSN replays list")
        }
        return list.compactMap { parseClashReplay($0) }
    }

    /// Streams & caches a BNSN Replay Center video (`GET /bnadmin/api/replays/<id>/video`).
    func downloadClashReplayVideo(_ replay: BNSNClashReplay, toCacheDir cacheDir: URL) async throws -> URL {
        let ext = replay.fileName.flatMap { URL(fileURLWithPath: $0).pathExtension }.flatMap { $0.isEmpty ? nil : $0 } ?? "mp4"
        let cloudFile = BNSNCloudFile(
            name: "BNSN_Replay_\(replay.id).\(ext)",
            url: "/bnadmin/api/replays/\(replay.id)/video",
            sizeBytes: replay.bytes,
            note: replay.title,
            sha256: nil,
            contentType: nil
        )
        return try await downloadFile(cloudFile, toCacheDir: cacheDir)
    }

    private func parseClashReplay(_ dict: [String: Any]) -> BNSNClashReplay? {
        guard let id = intVal(dict["id"]) else { return nil }
        let title = stringVal(dict["title"]) ?? "Replay #\(id)"
        let perm = dict["broadcast_permission"] as? Bool
        return BNSNClashReplay(
            id: id,
            title: title,
            playerName: stringVal(dict["player_name"]),
            playerTag: stringVal(dict["player_tag"]),
            clanName: stringVal(dict["clan_name"]),
            clanTag: stringVal(dict["clan_tag"]),
            notes: stringVal(dict["notes"]),
            status: stringVal(dict["status"]) ?? "New",
            broadcastPermission: perm,
            submittedAt: stringVal(dict["submitted_at"]),
            fileName: stringVal(dict["file_name"]),
            bytes: intVal(dict["bytes"]),
            analysisState: stringVal(dict["analysis"])
        )
    }

    /// Fetches available board chat names (`GET /bnadmin/api/chats`, Website v0.219+).
    func fetchChatNames() async throws -> [String] {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let data = try await get(urlString: "\(cleanBase)/bnadmin/api/chats")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let chats = root["chats"] as? [String] else {
            throw CloudError.invalidPayload("Expected chats list")
        }
        return chats
    }

    /// Sends a synced PCSN replay or game to a board chat (`POST /bnadmin/api/handoffs`, Website v0.219+).
    func sendToChat(
        to chatName: String,
        message: String,
        subject: String? = nil,
        pcsnReplayID: Int? = nil,
        pcsnGameID: Int? = nil
    ) async throws -> Int {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        var body: [String: Any] = ["to": [chatName]]
        if !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["message"] = message
        }
        if let subject, !subject.isEmpty { body["subject"] = subject }
        if let rid = pcsnReplayID { body["pcsn_replay"] = rid }
        if let gid = pcsnGameID { body["pcsn_game"] = gid }

        let data = try await postJSON(urlString: "\(cleanBase)/bnadmin/api/handoffs", body: body)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let number = intVal(root["number"]) else {
            throw CloudError.invalidPayload("Expected handoff number")
        }
        return number
    }

    /// Moves an existing replay to another game on `bnsn.online` (`PATCH /bnadmin/api/pcsn/replays/<id>`, per #195).
    func patchReplayGame(serverReplayID: Int, serverGameID: Int?) async throws {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let urlStr = "\(cleanBase)/bnadmin/api/pcsn/replays/\(serverReplayID)"
        guard let url = URL(string: urlStr) else { throw CloudError.invalidURL(urlStr) }

        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        let payload: [String: Any] = ["game": serverGameID ?? "none"]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw CloudError.httpError(code, parseErrorMessage(data))
        }
    }

    /// Creates or idempotently fetches a PCSN game on `bnsn.online` using `local_id` UUID.
    func upsertPCSNGame(_ game: CroquetGame) async throws -> BNSNPCSNGame {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        var payload: [String: Any] = [
            "local_id": game.id.uuidString,
            "title": game.title,
            "status": game.status == .finished ? "finished" : "ongoing",
            "facts": Self.buildFacts(game: game, includeNextWickets: true)
        ]
        if !game.notes.isEmpty {
            payload["notes"] = game.notes
        }
        let data = try await postJSON(urlString: "\(cleanBase)/bnadmin/api/pcsn/games", body: payload)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parsed = parsePCSNGame((root["game"] as? [String: Any]) ?? root) else {
            throw CloudError.invalidPayload("Expected PCSN game object")
        }
        return parsed
    }

    /// Saves a PCSN replay on `bnsn.online` using `local_id` UUID; site auto-matches or uses explicit `serverGameID`.
    func upsertPCSNReplay(clip: ReplayClip, game: CroquetGame, explicitServerGameID: Int? = nil) async throws -> BNSNPCSNReplay {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        // Per PCSN-APP-FORMAT.md: omit "next" on in-game 2x replays where scoreboard can show live game
        let isInGameReplay = (clip.analysis?.detectedReplaySpeed.lowercased().contains("2x") ?? false)
            || (clip.analysis?.detectedReplaySpeed.lowercased().contains("replay") ?? false)

        var payload: [String: Any] = [
            "local_id": clip.id.uuidString,
            "title": "\(game.title) — \(clip.label)",
            "recorded_at": iso.string(from: clip.importedAt),
            "facts": Self.buildFacts(game: game, includeNextWickets: !isInGameReplay)
        ]
        if let dur = clip.artifacts?.durationSeconds {
            payload["seconds"] = (dur * 10.0).rounded() / 10.0
        }
        if let summary = clip.analysis?.summary, !summary.isEmpty {
            payload["notes"] = summary
        }
        if let gid = explicitServerGameID {
            payload["game"] = gid
        }

        let data = try await postJSON(urlString: "\(cleanBase)/bnadmin/api/pcsn/replays", body: payload)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parsed = parsePCSNReplay((root["replay"] as? [String: Any]) ?? root) else {
            throw CloudError.invalidPayload("Expected PCSN replay object")
        }
        return parsed
    }

    /// Uploads files (stills, sounds.csv, report.md, shots.json, and/or raw video) to a `pcsn_replay=<id>`.
    func uploadPCSNReplayFiles(
        serverReplayID: Int,
        note: String,
        files: [(name: String, data: Data, mimeType: String)]
    ) async throws {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        guard let url = URL(string: "\(cleanBase)/bnadmin/handoffs/post") else {
            throw CloudError.invalidURL("\(cleanBase)/bnadmin/handoffs/post")
        }

        let boundary = "PCSNReplayBoundary-\(UUID().uuidString)"
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("pcsn_replay", "\(serverReplayID)")
        appendField("note", note)

        for f in files {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"files\"; filename=\"\(f.name)\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: \(f.mimeType)\r\n\r\n".data(using: .utf8)!)
            body.append(f.data)
            body.append("\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 300
        req.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CloudError.invalidPayload("No HTTP response")
        }
        if (200..<300).contains(http.statusCode) { return }
        let message = parseErrorMessage(data)
        if message.lowercased().contains("already has that file") { return }
        throw CloudError.httpError(http.statusCode, message)
    }

    /// Builds the `facts` dictionary matching `PCSN-APP-FORMAT.md`.
    static func buildFacts(game: CroquetGame, includeNextWickets: Bool) -> [String: Any] {
        var facts: [String: Any] = [:]
        let trimmedCourse = game.courseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerCourse = trimmedCourse.lowercased()
        if !trimmedCourse.isEmpty
            && lowerCourse != "auto-detect"
            && lowerCourse != "custom course"
            && lowerCourse != "unknown" {
            facts["course"] = trimmedCourse
        }
        let fmt: String = {
            switch game.format {
            case .headToHead: return "1v1"
            case .teamsTwoVsTwo: return "2v2"
            case .freeForAllOneBall: return "1-ball"
            case .freeForAllTwoBall: return "2-ball"
            }
        }()
        facts["format"] = fmt
        if !game.players.isEmpty {
            facts["balls"] = game.players.count
            let playersArr: [[String: Any]] = game.orderedPlayers.map { p in
                var d: [String: Any] = [
                    "ball": p.ballColor.rawValue,
                    "name": p.playerName
                ]
                if let team = p.teamName, !team.isEmpty {
                    d["team"] = team
                }
                if includeNextWickets {
                    if p.isEliminated {
                        d["next"] = "out"
                    } else if p.isPoison {
                        d["next"] = "poison"
                    } else if p.nextWicket == 15 {
                        d["next"] = "stake"
                    } else if (1...14).contains(p.nextWicket) {
                        d["next"] = "\(p.nextWicket)"
                    }
                }
                return d
            }
            facts["players"] = playersArr
        }
        return facts
    }

    /// Saves the versioned `/save` JSON object on a PCSN game (`PUT /bnadmin/api/pcsn/games/<id>/save`).
    func savePCSNGameJSON(serverGameID: Int, baseVersion: Int = 0, content: [String: Any]) async throws {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let urlStr = "\(cleanBase)/bnadmin/api/pcsn/games/\(serverGameID)/save"
        guard let url = URL(string: urlStr) else { throw CloudError.invalidURL(urlStr) }

        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = try JSONSerialization.data(withJSONObject: ["base_version": baseVersion, "content": content])

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 409,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cur = root["current"] as? [String: Any],
           let curVer = intVal(cur["version"]) {
            req.httpBody = try JSONSerialization.data(withJSONObject: ["base_version": curVer, "content": content])
            _ = try await URLSession.shared.data(for: req)
        }
    }

    /// Saves the versioned `/save` JSON object on a PCSN replay (`PUT /bnadmin/api/pcsn/replays/<id>/save`).
    func savePCSNReplayJSON(serverReplayID: Int, baseVersion: Int = 0, content: [String: Any]) async throws {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let urlStr = "\(cleanBase)/bnadmin/api/pcsn/replays/\(serverReplayID)/save"
        guard let url = URL(string: urlStr) else { throw CloudError.invalidURL(urlStr) }

        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        let payload: [String: Any] = ["base_version": baseVersion, "content": content]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { return }
        // If 409 stale, retry once with the server's current version
        if http.statusCode == 409,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cur = root["current"] as? [String: Any],
           let curVer = intVal(cur["version"]) {
            req.httpBody = try JSONSerialization.data(withJSONObject: ["base_version": curVer, "content": content])
            _ = try await URLSession.shared.data(for: req)
        }
    }

    /// Builds a unified `shots.json` + Website v0.225 `/save` payload (`#234` + `croquet_scan.py` `schema_version: 1`).
    static func buildShotsJSONObject(game: CroquetGame, clip: ReplayClip, clipOrder: Int? = nil) -> [String: Any]? {
        let audioSilent = (clip.artifacts?.sounds.isEmpty ?? true)
        let chimeCount = clip.artifacts?.sounds.filter { $0.kind == .chime }.count ?? 0

        // Sync each player's wicket with the highest wicket observed in this clip's shots (fixes #223 mismatch)
        var highestWicketByColor: [BallColor: Int] = [:]
        for s in (clip.analysis?.shots ?? []) {
            if let maxCleared = s.clearedWickets.max() {
                highestWicketByColor[s.ballColor] = max(highestWicketByColor[s.ballColor] ?? 0, maxCleared + 1)
            }
            if let (hudWk, _) = Optional(OnDeviceHUDAnalyzer.parseWicketAndDist(s.actionSummary)), let wk = hudWk {
                highestWicketByColor[s.ballColor] = max(highestWicketByColor[s.ballColor] ?? 0, wk)
            }
        }

        let playersArr: [[String: Any]] = game.orderedPlayers.map { p in
            let syncedWicket = max(p.nextWicket, highestWicketByColor[p.ballColor] ?? p.nextWicket)
            return [
                "color": p.ballColor.rawValue.uppercased(),
                "ball": p.ballColor.rawValue,
                "name": p.playerName,
                "wicket": syncedWicket
            ]
        }

        let eventsArr: [[String: Any]] = (clip.analysis?.shots ?? []).map { s in
            [
                "t": s.struckTime,
                "ball": s.ballColor.rawValue,
                "event": s.actionSummary,
                "shots_left": s.shotsLeftAfter.map { "\($0) SHOT" } ?? "",
                "sure": s.confidence != .check,
                "last": s.isLastShot,
                "detail": s.userNote ?? ""
            ]
        }
        let mapsArr: [[String: Any]] = zip(
            clip.artifacts?.mapTimestamps ?? [],
            clip.artifacts?.mapImageNames ?? []
        ).map { t, name in ["t": t, "still": name] }

        // Keep needs_person concise (one summary line if many shots need checking, per #223/#234)
        let checkShots = (clip.analysis?.shots ?? []).filter { $0.confidence == .check }
        let needsPerson: [String]
        if checkShots.count > 4 {
            needsPerson = ["\(checkShots.count) events marked check — review in Sheets & Zoom."]
        } else {
            needsPerson = checkShots.map { "Shot \($0.shotNumber) @ \($0.formattedStruck): \($0.checkReason ?? $0.actionSummary)" }
        }

        var root: [String: Any] = [
            "schema_version": 1,
            "script_version": "iOS-1.1.1",
            "video": clip.originalFilename,
            "duration": ((clip.artifacts?.durationSeconds ?? 0) * 10.0).rounded() / 10.0,
            "chimes": chimeCount,
            "start": clip.artifacts?.usableStart ?? 0,
            "end": clip.artifacts?.usableEnd ?? (clip.artifacts?.durationSeconds ?? 0),
            "audio_silent": audioSilent,
            "players": playersArr,
            "events": eventsArr,
            "maps": mapsArr,
            "needs_person": needsPerson
        ]

        // Clip order number (#234)
        if let order = clipOrder {
            root["clip"] = order
        } else if let parsedNum = Int(clip.label.filter(\.isNumber)) {
            root["clip"] = parsedNum
        }

        // Website v0.225 Full Details & PCSN Prep fields (#234)
        if let analysis = clip.analysis {
            root["recap"] = analysis.summary
            root["highlights"] = analysis.highlights
                .sorted { $0.rank < $1.rank }
                .map { h in
                    [
                        "t": h.timestamp,
                        "text": h.whyItMatters.isEmpty ? h.title : "\(h.title) — \(h.whyItMatters)"
                    ] as [String: Any]
                }

            if let prep = analysis.broadcastPrep {
                let heygenArr: [[String: Any]] = prep.heyGenLines.map { l in
                    [
                        "title": l.section.isEmpty ? l.clipFilename : l.section,
                        "text": l.spokenText
                    ]
                }
                let beatsArr: [[String: Any]] = prep.editBeats.map { b in
                    let (startSec, endSec) = Self.parseBeatRange(b.timeRange)
                    var d: [String: Any] = [
                        "start": startSec,
                        "end": endSec,
                        "text": b.lowerThirdHeadline.map { "\($0): \(b.treatment)" } ?? b.treatment
                    ]
                    if let src = b.sourceTimestamp { d["source"] = src }
                    return d
                }
                root["prep"] = [
                    "hook": prep.hookIdea.isEmpty ? prep.storyTitle : "\(prep.storyTitle) — \(prep.hookIdea)",
                    "heygen": heygenArr,
                    "beats": beatsArr
                ]
            }
        }

        if let hash = clip.contentHash { root["video_sha256"] = hash }
        return root
    }

    private static func parseBeatRange(_ range: String) -> (Double, Double) {
        let normalized = range.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
        let parts = normalized.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
        func toSec(_ s: String) -> Double {
            let comps = s.split(separator: ":")
            if comps.count == 2, let m = Double(comps[0]), let sec = Double(comps[1]) {
                return m * 60.0 + sec
            }
            return Double(s.replacingOccurrences(of: "s", with: "")) ?? 0
        }
        if parts.count == 2 {
            return (toSec(parts[0]), toSec(parts[1]))
        }
        return (0, 0)
    }

    /// Builds a shared `shots.json` compatible with `croquet_scan.py v1.1.0` (`schema_version: 1`) + Website v0.225.
    static func buildShotsJSONData(game: CroquetGame, clip: ReplayClip, clipOrder: Int? = nil) -> Data? {
        guard let root = buildShotsJSONObject(game: game, clip: clip, clipOrder: clipOrder) else { return nil }
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    private func postJSON(urlString: String, body: [String: Any]) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw CloudError.invalidURL(urlString)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 30
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CloudError.invalidPayload("No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CloudError.httpError(http.statusCode, parseErrorMessage(data))
        }
        return data
    }

    private func parsePCSNGame(_ dict: [String: Any]) -> BNSNPCSNGame? {
        guard let id = intVal(dict["id"]) else { return nil }
        let title = stringVal(dict["title"]) ?? "Game #\(id)"
        let status = stringVal(dict["status"]) ?? "ongoing"
        let known = (dict["known"] as? [String: Any]) ?? (dict["facts"] as? [String: Any]) ?? [:]
        let rawReplays = (dict["replays"] as? [[String: Any]]) ?? []
        let replays = rawReplays.compactMap { parsePCSNReplay($0) }
        let files = (dict["files"] as? [[String: Any]] ?? []).compactMap { parseCloudFile($0) }
        return BNSNPCSNGame(
            id: id,
            localID: stringVal(dict["local_id"]),
            title: title,
            status: status,
            course: stringVal(known["course"]),
            format: stringVal(known["format"]),
            balls: intVal(known["balls"]),
            replayCount: replays.count,
            replays: replays,
            files: files
        )
    }

    private func parsePCSNReplay(_ dict: [String: Any]) -> BNSNPCSNReplay? {
        guard let id = intVal(dict["id"]) else { return nil }
        let title = stringVal(dict["title"]) ?? "Replay #\(id)"
        let gameID = intVal(dict["game"])
        let gameFrom = stringVal(dict["game_from"]) ?? "auto"
        var autoMatch: BNSNPCSNAutoMatch? = nil
        if let auto = dict["auto"] as? [String: Any] {
            let maybes = (auto["maybe"] as? [Any] ?? []).compactMap { intVal($0) }
            autoMatch = BNSNPCSNAutoMatch(
                gameID: intVal(auto["game"]),
                why: stringVal(auto["why"]) ?? "",
                sure: (auto["sure"] as? Bool) ?? false,
                maybeGameIDs: maybes
            )
        }
        let files = (dict["files"] as? [[String: Any]] ?? []).compactMap { parseCloudFile($0) }
        let sec = (dict["seconds"] as? Double) ?? (dict["seconds"] as? NSNumber)?.doubleValue
        return BNSNPCSNReplay(
            id: id,
            localID: stringVal(dict["local_id"]),
            title: title,
            gameID: gameID,
            gameFrom: gameFrom,
            autoMatch: autoMatch,
            seconds: sec,
            recordedAt: stringVal(dict["recorded_at"]),
            files: files
        )
    }

    // MARK: - HTTP & Parsing Helpers

    private func get(urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw CloudError.invalidURL(urlString)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CloudError.invalidPayload("No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CloudError.httpError(http.statusCode, parseErrorMessage(data))
        }
        return data
    }

    private func parseErrorMessage(_ data: Data) -> String {
        if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let msg = dict["message"] as? String {
            return msg
        }
        return String(data: data, encoding: .utf8)?.prefix(200).description ?? "Request failed"
    }

    private func parseBroadcastSummary(_ dict: [String: Any]) -> BNSNBroadcastSummary? {
        guard let id = intVal(dict["id"]) else { return nil }
        let title = stringVal(dict["title"]) ?? "Broadcast #\(id)"
        let network = (stringVal(dict["network"]) ?? "PCSN").uppercased()
        let kind = stringVal(dict["kind"]) ?? "short"
        let status = stringVal(dict["status"]) ?? "planning"
        return BNSNBroadcastSummary(
            id: id,
            title: title,
            network: network,
            kind: kind,
            status: status,
            plannedFor: stringVal(dict["planned_for"]),
            airedAt: stringVal(dict["aired_at"]),
            videoLink: stringVal(dict["video_link"]),
            updatedAt: stringVal(dict["updated_at"])
        )
    }

    private func parseCloudFile(_ dict: [String: Any]) -> BNSNCloudFile? {
        guard let url = stringVal(dict["url"]) else { return nil }
        let name = stringVal(dict["name"]) ?? stringVal(dict["filename"]) ?? URL(string: url)?.lastPathComponent ?? "file"
        return BNSNCloudFile(
            name: name,
            url: url,
            sizeBytes: intVal(dict["size"]) ?? intVal(dict["size_bytes"]),
            note: stringVal(dict["note"]),
            sha256: stringVal(dict["sha256"]),
            contentType: stringVal(dict["content_type"])
        )
    }

    private func extractPartText(_ partObj: Any?) -> String? {
        if let s = stringVal(partObj) { return s }
        if let d = partObj as? [String: Any] {
            return stringVal(d["content"])
        }
        return nil
    }

    private func extractRundown(_ partObj: Any?) -> [BNSNRundownItem] {
        let rawList: [[String: Any]]
        if let arr = partObj as? [[String: Any]] {
            rawList = arr
        } else if let d = partObj as? [String: Any], let arr = d["content"] as? [[String: Any]] {
            rawList = arr
        } else {
            return []
        }
        return rawList.enumerated().map { idx, item in
            BNSNRundownItem(
                id: stringVal(item["id"]) ?? "row-\(idx)",
                section: stringVal(item["section"]) ?? "",
                host: stringVal(item["host"]) ?? "",
                text: stringVal(item["text"]) ?? ""
            )
        }
    }

    private func stringVal(_ v: Any?) -> String? {
        guard let v, !(v is NSNull) else { return nil }
        if let s = v as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private func intVal(_ v: Any?) -> Int? {
        guard let v, !(v is NSNull) else { return nil }
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }
}
