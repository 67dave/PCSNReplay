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
