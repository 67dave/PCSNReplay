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
        case uploadPassExpired
        case uploadServiceBusy(String)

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
            case .uploadPassExpired:
                return "Upload pass expired before transfer finished. Please retry."
            case .uploadServiceBusy(let msg):
                return msg.isEmpty ? "Upload server is temporarily busy (503). Please retry." : msg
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

        let (data, http) = try await sendWithRetry(req)
        if (200..<300).contains(http.statusCode) {
            return
        }
        let message = parseErrorMessage(data, statusCode: http.statusCode)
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

    /// Parses a BNSN (Clash of Clans) Replay Center item (`id` is a 16-char hex public_id string in v0.237+).
    static func parseClashReplayDict(_ dict: [String: Any]) -> BNSNClashReplay? {
        let idStr: String?
        if let s = dict["id"] as? String, !s.isEmpty {
            idStr = s
        } else if let n = dict["id"] as? Int {
            idStr = String(n)
        } else if let n = dict["id"] as? NSNumber {
            idStr = n.stringValue
        } else {
            idStr = nil
        }
        guard let id = idStr else { return nil }
        let title = (dict["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Replay \(id.prefix(8))"
        let perm = dict["broadcast_permission"] as? Bool
        let bytesVal = (dict["bytes"] as? Int) ?? (dict["bytes"] as? NSNumber)?.intValue
        return BNSNClashReplay(
            id: id,
            title: title,
            playerName: (dict["player_name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            playerTag: (dict["player_tag"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            clanName: (dict["clan_name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            clanTag: (dict["clan_tag"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            notes: (dict["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            status: (dict["status"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "New",
            broadcastPermission: perm,
            submittedAt: (dict["submitted_at"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            fileName: (dict["file_name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            bytes: bytesVal,
            analysisState: (dict["analysis"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    private func parseClashReplay(_ dict: [String: Any]) -> BNSNClashReplay? {
        Self.parseClashReplayDict(dict)
    }

    // MARK: - Website v0.237 Direct 2-Step BNSN Replay Upload (`#388`)

    /// Step 1: Announce a BNSN (Clash of Clans) replay on `bnsn.online` and receive a short-lived upload pass.
    func announceClashReplay(_ meta: BNSNClashUploadMetadata) async throws -> BNSNReplayAnnounceResult {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        var body: [String: Any] = [
            "file_name": meta.fileName,
            "bytes": meta.bytes,
            "player_name": meta.playerName,
            "broadcast_permission": meta.broadcastPermission,
            "local_id": meta.localID,
            "analyze": meta.analyze
        ]
        if let t = meta.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { body["title"] = t }
        if let pt = meta.playerTag?.trimmingCharacters(in: .whitespacesAndNewlines), !pt.isEmpty { body["player_tag"] = pt }
        if let ct = meta.clanTag?.trimmingCharacters(in: .whitespacesAndNewlines), !ct.isEmpty { body["clan_tag"] = ct }
        if let cn = meta.clanName?.trimmingCharacters(in: .whitespacesAndNewlines), !cn.isEmpty { body["clan_name"] = cn }
        if let n = meta.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { body["notes"] = n }
        if let h = meta.sha256, !h.isEmpty { body["sha256"] = h }

        let data = try await postJSON(urlString: "\(cleanBase)/bnadmin/api/replays", body: body)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudError.invalidPayload("Expected replay announce JSON")
        }
        let idStr = (root["id"] as? String) ?? (root["id"] as? NSNumber)?.stringValue ?? ""
        guard !idStr.isEmpty else {
            throw CloudError.invalidPayload("Missing replay id in announce response")
        }
        let state = (root["state"] as? String) ?? "send"
        var uploadSpec: BNSNReplayUploadSpec? = nil
        if let up = root["upload"] as? [String: Any],
           let url = up["url"] as? String, !url.isEmpty {
            let method = (up["method"] as? String) ?? "POST"
            let headers = (up["headers"] as? [String: String]) ?? [:]
            let expiresAt = up["expires_at"] as? String
            let maxBytes = (up["max_bytes"] as? Int64) ?? (up["max_bytes"] as? NSNumber)?.int64Value
            uploadSpec = BNSNReplayUploadSpec(
                method: method,
                url: url,
                headers: headers,
                expiresAt: expiresAt,
                maxBytes: maxBytes
            )
        }
        return BNSNReplayAnnounceResult(id: idStr, state: state, upload: uploadSpec)
    }

    /// Step 2: Streams the raw unmodified video file directly to `replays.bnsn.online` using ONLY the returned upload headers.
    /// Security (#388): NEVER attaches the app Bearer key and NEVER logs or persists `X-Upload-Ticket`.
    func uploadClashReplayRawFile(
        fileURL: URL,
        spec: BNSNReplayUploadSpec,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> BNSNReplayUploadResult {
        guard let url = URL(string: spec.url) else {
            throw CloudError.invalidURL(spec.url)
        }
        var req = URLRequest(url: url)
        req.httpMethod = spec.method
        req.timeoutInterval = 600
        for (k, v) in spec.headers {
            // Never allow an Authorization header to leak to the raw upload host
            if k.caseInsensitiveCompare("Authorization") == .orderedSame { continue }
            req.setValue(v, forHTTPHeaderField: k)
        }

        let delegate = RawFileUploadDelegate(onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data, URLResponse), Error>) in
            delegate.setContinuation(cont)
            let task = session.uploadTask(with: req, fromFile: fileURL)
            task.resume()
        }

        guard let http = response as? HTTPURLResponse else {
            throw CloudError.invalidPayload("No HTTP response from upload host")
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = (json["code"] as? String) ?? ""
        let message = (json["message"] as? String) ?? parseErrorMessage(data)

        if (200..<300).contains(http.statusCode) {
            let idStr = (json["id"] as? String) ?? (json["id"] as? NSNumber)?.stringValue ?? ""
            let scan = json["scan"] as? String
            return BNSNReplayUploadResult(
                id: idStr,
                code: code.isEmpty ? "received" : code,
                scan: scan,
                alreadyReceived: http.statusCode == 200 || code == "already"
            )
        }
        if http.statusCode == 401 && code == "bad_pass" {
            throw CloudError.uploadPassExpired
        }
        if http.statusCode == 503 {
            throw CloudError.uploadServiceBusy(message)
        }
        throw CloudError.httpError(http.statusCode, message)
    }

    /// Full 2-step direct upload with automatic retry on `503` (same pass) and `401 bad_pass` (fresh pass with same `local_id`).
    func uploadClashReplayTwoStep(
        fileURL: URL,
        metadata: BNSNClashUploadMetadata,
        onStatus: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> BNSNReplayUploadResult {
        onStatus("Step 1/2: Announcing replay to bnsn.online…")
        var announced = try await announceClashReplay(metadata)
        if announced.state == "received" {
            onProgress(1.0)
            return BNSNReplayUploadResult(id: announced.id, code: "already", scan: nil, alreadyReceived: true)
        }
        guard var spec = announced.upload else {
            throw CloudError.invalidPayload("Server did not return upload instructions.")
        }

        onStatus("Step 2/2: Uploading raw video…")
        do {
            let res = try await uploadClashReplayRawFile(fileURL: fileURL, spec: spec, onProgress: onProgress)
            return BNSNReplayUploadResult(
                id: res.id.isEmpty ? announced.id : res.id,
                code: res.code,
                scan: res.scan,
                alreadyReceived: res.alreadyReceived
            )
        } catch CloudError.uploadServiceBusy {
            onStatus("Upload server busy — retrying with same pass…")
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let res = try await uploadClashReplayRawFile(fileURL: fileURL, spec: spec, onProgress: onProgress)
            return BNSNReplayUploadResult(
                id: res.id.isEmpty ? announced.id : res.id,
                code: res.code,
                scan: res.scan,
                alreadyReceived: res.alreadyReceived
            )
        } catch CloudError.uploadPassExpired {
            onStatus("Pass expired — requesting fresh pass…")
            announced = try await announceClashReplay(metadata)
            if announced.state == "received" {
                onProgress(1.0)
                return BNSNReplayUploadResult(id: announced.id, code: "already", scan: nil, alreadyReceived: true)
            }
            guard let refreshedSpec = announced.upload else {
                throw CloudError.invalidPayload("Server did not return refreshed upload instructions.")
            }
            spec = refreshedSpec
            onStatus("Step 2/2: Uploading raw video…")
            let res = try await uploadClashReplayRawFile(fileURL: fileURL, spec: spec, onProgress: onProgress)
            return BNSNReplayUploadResult(
                id: res.id.isEmpty ? announced.id : res.id,
                code: res.code,
                scan: res.scan,
                alreadyReceived: res.alreadyReceived
            )
        }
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

        let (data, http) = try await sendWithRetry(req)
        guard (200..<300).contains(http.statusCode) else {
            throw CloudError.httpError(http.statusCode, parseErrorMessage(data, statusCode: http.statusCode))
        }
    }

    /// Updates the `notes` field on an existing PCSN replay (`PATCH /bnadmin/api/pcsn/replays/<id>`, per Website #518).
    /// Loads existing notes first so nothing else is clobbered, and places `"Look for: <note>"` cleanly at the top.
    func patchReplayLookForNote(serverReplayID: Int, lookForNote: String, fallbackSummary: String?) async throws {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        var existingNotes = ""
        if let getData = try? await get(urlString: "\(cleanBase)/bnadmin/api/pcsn/replays/\(serverReplayID)"),
           let root = try? JSONSerialization.jsonObject(with: getData) as? [String: Any] {
            let obj = (root["replay"] as? [String: Any]) ?? root
            existingNotes = (obj["notes"] as? String) ?? ""
        }
        let combined = Self.composeReplayNotes(lookForNote: lookForNote, existingNotes: existingNotes.isEmpty ? (fallbackSummary ?? "") : existingNotes)

        let urlStr = "\(cleanBase)/bnadmin/api/pcsn/replays/\(serverReplayID)"
        guard let url = URL(string: urlStr) else { throw CloudError.invalidURL(urlStr) }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = try JSONSerialization.data(withJSONObject: ["notes": combined])

        let (data, http) = try await sendWithRetry(req)
        guard (200..<300).contains(http.statusCode) else {
            throw CloudError.httpError(http.statusCode, parseErrorMessage(data, statusCode: http.statusCode))
        }
    }

    /// Formats replay notes with `"Look for: ..."` at the top while keeping any other notes intact (#518).
    static func composeReplayNotes(lookForNote: String?, existingNotes: String?) -> String {
        let trimmedLook = (lookForNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let otherLines = (existingNotes ?? "")
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("look for:") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedLook.isEmpty { return otherLines }
        let lookLine = "Look for: \(trimmedLook)"
        return otherLines.isEmpty ? lookLine : "\(lookLine)\n\n\(otherLines)"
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
            "facts": Self.buildFacts(game: game, clip: clip, includeNextWickets: !isInGameReplay)
        ]
        if let dur = clip.artifacts?.durationSeconds {
            payload["seconds"] = (dur * 10.0).rounded() / 10.0
        }
        let composedNotes = Self.composeReplayNotes(lookForNote: clip.lookForNote, existingNotes: clip.analysis?.summary)
        if !composedNotes.isEmpty {
            payload["notes"] = composedNotes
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

    /// Uploads files (stills, sounds.csv, report.md, shots.json, turns.json, and/or raw video) to a `pcsn_replay=<id>`.
    /// Streams from a temp file via `URLSession.uploadTask(with:fromFile:)` for low RAM and live byte-by-byte progress (#471).
    func uploadPCSNReplayFiles(
        serverReplayID: Int,
        note: String,
        files: [(name: String, data: Data, mimeType: String)],
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onRetryStatus: (@Sendable (String) -> Void)? = nil
    ) async throws {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        guard let url = URL(string: "\(cleanBase)/bnadmin/handoffs/post") else {
            throw CloudError.invalidURL("\(cleanBase)/bnadmin/handoffs/post")
        }

        let boundary = "PCSNReplayBoundary-\(UUID().uuidString)"
        let tempBodyURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("pcsn_upload_\(UUID().uuidString).multipart")
        defer { try? FileManager.default.removeItem(at: tempBodyURL) }

        FileManager.default.createFile(atPath: tempBodyURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tempBodyURL)
        func writeStr(_ s: String) throws {
            if let d = s.data(using: .utf8) { try handle.write(contentsOf: d) }
        }
        func writeField(_ name: String, _ value: String) throws {
            try writeStr("--\(boundary)\r\n")
            try writeStr("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            try writeStr("\(value)\r\n")
        }

        try writeField("pcsn_replay", "\(serverReplayID)")
        try writeField("note", note)
        for f in files {
            try writeStr("--\(boundary)\r\n")
            try writeStr("Content-Disposition: form-data; name=\"files\"; filename=\"\(f.name)\"\r\n")
            try writeStr("Content-Type: \(f.mimeType)\r\n\r\n")
            try handle.write(contentsOf: f.data)
            try writeStr("\r\n")
        }
        try writeStr("--\(boundary)--\r\n")
        try handle.close()

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 600

        let (data, http) = try await sendFileUploadWithRetry(
            req,
            fromFile: tempBodyURL,
            onProgress: onProgress,
            onRetryStatus: onRetryStatus
        )
        if (200..<300).contains(http.statusCode) { return }
        let message = parseErrorMessage(data, statusCode: http.statusCode)
        if message.lowercased().contains("already has that file") { return }
        throw CloudError.httpError(http.statusCode, message)
    }

    /// Builds the `facts` dictionary matching `PCSN-APP-FORMAT.md`.
    /// When `clip` is provided, uses the highest wicket observed in that clip's events so `facts.players[].next` never stays stuck at "1" (#379).
    static func buildFacts(game: CroquetGame, clip: ReplayClip? = nil, includeNextWickets: Bool) -> [String: Any] {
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

        var highestWicketByColor: [BallColor: Int] = [:]
        if let shots = clip?.analysis?.shots {
            for s in shots {
                if let maxCleared = s.clearedWickets.max() {
                    highestWicketByColor[s.ballColor] = max(highestWicketByColor[s.ballColor] ?? 0, maxCleared + 1)
                }
                let (hudWk, _) = OnDeviceHUDAnalyzer.parseWicketAndDist(s.actionSummary)
                if let wk = hudWk {
                    highestWicketByColor[s.ballColor] = max(highestWicketByColor[s.ballColor] ?? 0, wk)
                }
            }
        }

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
                    let effectiveWicket = max(p.nextWicket, highestWicketByColor[p.ballColor] ?? p.nextWicket)
                    if p.isEliminated {
                        d["next"] = "out"
                    } else if p.isPoison {
                        d["next"] = "poison"
                    } else if effectiveWicket == 15 {
                        d["next"] = "stake"
                    } else if (1...14).contains(effectiveWicket) {
                        d["next"] = "\(effectiveWicket)"
                    }
                }
                return d
            }
            facts["players"] = playersArr
        }
        return facts
    }

    /// Reads the current `/save` JSON object & version on a PCSN game (`GET /bnadmin/api/pcsn/games/<id>/save`).
    func fetchPCSNGameSave(serverGameID: Int) async throws -> (version: Int, content: [String: Any]) {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let data = try await get(urlString: "\(cleanBase)/bnadmin/api/pcsn/games/\(serverGameID)/save")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (0, [:])
        }
        let ver = intVal(root["version"]) ?? 0
        let content = (root["content"] as? [String: Any]) ?? [:]
        return (ver, content)
    }

    /// Read-merge-writes `/bnadmin/api/pcsn/games/<id>/save` preserving existing keys (`turn`, `players_by_hand`, etc.).
    /// Per BNSN Studio `#379`: `players_by_hand` is only written when Dave manually set/swapped players,
    /// and newest `set_at` UTC timestamp wins across Mac & iPhone (with 409 conflict re-compare retry).
    func mergeAndSavePCSNGameJSON(
        serverGameID: Int,
        turnColor: BallColor?,
        handPlayers: [PlayerBall]?,
        handSetAt: Date?
    ) async throws {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        guard turnColor != nil || (handPlayers != nil && handSetAt != nil) else { return }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        func mergeContent(existing: [String: Any]) -> [String: Any] {
            var merged = existing
            if let turnColor {
                merged["turn"] = turnColor.rawValue
            }
            if let handPlayers, !handPlayers.isEmpty, let localSetAt = handSetAt {
                var shouldWriteHand = true
                if let remoteHand = existing["players_by_hand"] as? [String: Any],
                   let remoteSetStr = remoteHand["set_at"] as? String,
                   let remoteDate = iso.date(from: remoteSetStr),
                   remoteDate > localSetAt {
                    shouldWriteHand = false
                }
                if shouldWriteHand {
                    var namesMap: [String: String] = [:]
                    for p in handPlayers {
                        namesMap[p.ballColor.rawValue] = p.playerName
                    }
                    merged["players_by_hand"] = [
                        "names": namesMap,
                        "set_at": iso.string(from: localSetAt),
                        "by": "PCSN Studio",
                        "said_by": "Dave"
                    ]
                }
            }
            return merged
        }

        let current: (version: Int, content: [String: Any]) = (try? await fetchPCSNGameSave(serverGameID: serverGameID)) ?? (version: 0, content: [:])
        let merged = mergeContent(existing: current.content)

        let urlStr = "\(cleanBase)/bnadmin/api/pcsn/games/\(serverGameID)/save"
        guard let url = URL(string: urlStr) else { throw CloudError.invalidURL(urlStr) }

        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = try JSONSerialization.data(withJSONObject: ["base_version": current.version, "content": merged])

        let (data, http) = try await sendWithRetry(req)
        if http.statusCode == 409,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cur = root["current"] as? [String: Any],
           let curVer = intVal(cur["version"]) {
            let curContent = (cur["content"] as? [String: Any]) ?? [:]
            let reMerged = mergeContent(existing: curContent)
            req.httpBody = try JSONSerialization.data(withJSONObject: ["base_version": curVer, "content": reMerged])
            _ = try await sendWithRetry(req)
        }
    }

    /// Reads the current `/save` JSON object & version on a PCSN replay (`GET /bnadmin/api/pcsn/replays/<id>/save`).
    func fetchPCSNReplaySave(serverReplayID: Int) async throws -> (version: Int, content: [String: Any]) {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let data = try await get(urlString: "\(cleanBase)/bnadmin/api/pcsn/replays/\(serverReplayID)/save")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (0, [:])
        }
        let ver = intVal(root["version"]) ?? 0
        let content = (root["content"] as? [String: Any]) ?? [:]
        return (ver, content)
    }

    /// Read-merge-writes `/bnadmin/api/pcsn/replays/<id>/save` preserving Mac BNSN Studio fields (`hud_events`, `recap_by`, etc. per #465).
    func savePCSNReplayJSON(serverReplayID: Int, baseVersion: Int = 0, content: [String: Any]) async throws {
        guard !cleanKey.isEmpty else { throw CloudError.missingCredentials }
        let urlStr = "\(cleanBase)/bnadmin/api/pcsn/replays/\(serverReplayID)/save"
        guard let url = URL(string: urlStr) else { throw CloudError.invalidURL(urlStr) }

        func mergeReplayContent(existing: [String: Any]) -> [String: Any] {
            var merged = existing
            for (k, v) in content {
                merged[k] = v
            }
            // Per BNSN Studio #465: preserve `hud_events` if already written, and never overwrite Mac's `BNSN Studio` recap
            if let existingHud = existing["hud_events"], merged["hud_events"] == nil {
                merged["hud_events"] = existingHud
            }
            if let existingBy = existing["recap_by"] as? String,
               existingBy.caseInsensitiveCompare("BNSN Studio") == .orderedSame,
               let existingRecap = existing["recap"] {
                merged["recap"] = existingRecap
                merged["recap_by"] = existingBy
            } else if merged["recap"] != nil {
                merged["recap_by"] = "PCSN Studio iOS"
            }
            return merged
        }

        let current: (version: Int, content: [String: Any]) = (try? await fetchPCSNReplaySave(serverReplayID: serverReplayID)) ?? (version: baseVersion, content: [:])
        let merged = mergeReplayContent(existing: current.content)

        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = try JSONSerialization.data(withJSONObject: ["base_version": current.version, "content": merged])

        let (data, http) = try await sendWithRetry(req)
        if http.statusCode == 409,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cur = root["current"] as? [String: Any],
           let curVer = intVal(cur["version"]) {
            let curContent = (cur["content"] as? [String: Any]) ?? [:]
            let reMerged = mergeReplayContent(existing: curContent)
            req.httpBody = try JSONSerialization.data(withJSONObject: ["base_version": curVer, "content": reMerged])
            _ = try await sendWithRetry(req)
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
            let nextVal: Any = p.isEliminated ? "out" : (p.isPoison ? "poison" : (syncedWicket == 15 ? ("stake" as Any) : (syncedWicket as Any)))
            return [
                "color": p.ballColor.rawValue.uppercased(),
                "ball": p.ballColor.rawValue,
                "name": p.playerName,
                "wicket": syncedWicket,
                "next": nextVal
            ]
        }

        // Send all balls explicitly for 2-ball games (#442)
        let ballsArr: [[String: Any]] = game.orderedPlayers.map { p in
            let syncedWicket = max(p.nextWicket, highestWicketByColor[p.ballColor] ?? p.nextWicket)
            let nextVal: Any = p.isEliminated ? "out" : (p.isPoison ? "poison" : (syncedWicket == 15 ? ("stake" as Any) : (syncedWicket as Any)))
            return [
                "ball": p.ballColor.rawValue,
                "name": p.playerName,
                "next": nextVal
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
            "script_version": "iOS-1.3.1",
            "video": clip.originalFilename,
            "duration": ((clip.artifacts?.durationSeconds ?? 0) * 10.0).rounded() / 10.0,
            "chimes": chimeCount,
            "start": clip.artifacts?.usableStart ?? 0,
            "end": clip.artifacts?.usableEnd ?? (clip.artifacts?.durationSeconds ?? 0),
            "audio_silent": audioSilent,
            "players": playersArr,
            "balls": ballsArr,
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
            root["recap_by"] = "PCSN Studio iOS"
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

        let (data, http) = try await sendWithRetry(req)
        guard (200..<300).contains(http.statusCode) else {
            throw CloudError.httpError(http.statusCode, parseErrorMessage(data, statusCode: http.statusCode))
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

    // MARK: - HTTP & Parsing Helpers (With 429/503 Auto-Retry per #471)

    /// Executes an HTTP request with automatic backoff on 429 Too Many Requests / 503 Service Unavailable.
    /// Honors `Retry-After` if provided; otherwise waits 5s, 15s, 30s, 60s before failing cleanly.
    private func sendWithRetry(
        _ req: URLRequest,
        onRetryStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let backoffSeconds: [Double] = [5, 15, 30, 60]
        var attempt = 0
        while true {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw CloudError.invalidPayload("No HTTP response")
            }
            if (http.statusCode == 429 || http.statusCode == 503) && attempt < backoffSeconds.count {
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                let waitSec = max(1.0, min(90.0, retryAfter ?? backoffSeconds[attempt]))
                onRetryStatus?("The server is busy, trying again in \(Int(waitSec))s…")
                try? await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
                attempt += 1
                continue
            }
            return (data, http)
        }
    }

    /// Streams a file-backed upload with real byte-by-byte progress and automatic 429/503 backoff retry.
    private func sendFileUploadWithRetry(
        _ req: URLRequest,
        fromFile fileURL: URL,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onRetryStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let backoffSeconds: [Double] = [5, 15, 30, 60]
        var attempt = 0
        while true {
            let delegate = RawFileUploadDelegate(onProgress: { _ in }, onBytesProgress: onProgress)
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data, URLResponse), Error>) in
                    delegate.setContinuation(cont)
                    let task = session.uploadTask(with: req, fromFile: fileURL)
                    task.resume()
                }
                session.finishTasksAndInvalidate()
            } catch {
                session.invalidateAndCancel()
                throw error
            }
            guard let http = response as? HTTPURLResponse else {
                throw CloudError.invalidPayload("No HTTP response")
            }
            if (http.statusCode == 429 || http.statusCode == 503) && attempt < backoffSeconds.count {
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                let waitSec = max(1.0, min(90.0, retryAfter ?? backoffSeconds[attempt]))
                onRetryStatus?("The server is busy, trying again in \(Int(waitSec))s…")
                try? await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
                attempt += 1
                continue
            }
            return (data, http)
        }
    }

    private func get(urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw CloudError.invalidURL(urlString)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 30

        let (data, http) = try await sendWithRetry(req)
        guard (200..<300).contains(http.statusCode) else {
            throw CloudError.httpError(http.statusCode, parseErrorMessage(data, statusCode: http.statusCode))
        }
        return data
    }

    private func parseErrorMessage(_ data: Data, statusCode: Int = 0) -> String {
        if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let msg = dict["message"] as? String, !msg.isEmpty {
            return msg
        }
        if statusCode == 429 || statusCode == 503 {
            return "The server is busy — please try again in a moment."
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = raw.lowercased()
        // Never show raw nginx HTML error pages (#471)
        if lower.contains("<html") || lower.contains("<!doctype") || lower.contains("<title>") {
            return statusCode == 429
                ? "The server is busy — please try again in a moment."
                : "Server returned an unexpected error (HTTP \(statusCode))."
        }
        return raw.isEmpty ? "Request failed" : String(raw.prefix(200))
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

/// Streams raw file upload progress for `URLSession.uploadTask(with:fromFile:)` without buffering the video in RAM.
private final class RawFileUploadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private let onBytesProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var receivedData = Data()
    private var response: URLResponse?

    init(
        onProgress: @escaping @Sendable (Double) -> Void,
        onBytesProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) {
        self.onProgress = onProgress
        self.onBytesProgress = onBytesProgress
    }

    func setContinuation(_ cont: CheckedContinuation<(Data, URLResponse), Error>) {
        lock.lock()
        self.continuation = cont
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        let pct = min(1.0, max(0.0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
        onProgress(pct)
        onBytesProgress?(pct, totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        self.response = response
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        self.receivedData.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let cont = self.continuation
        self.continuation = nil
        let data = self.receivedData
        let resp = self.response ?? task.response
        lock.unlock()

        guard let cont else { return }
        if let error {
            cont.resume(throwing: error)
        } else if let resp {
            cont.resume(returning: (data, resp))
        } else {
            cont.resume(throwing: BNSNCloudService.CloudError.invalidPayload("Upload ended without HTTP response"))
        }
    }
}
