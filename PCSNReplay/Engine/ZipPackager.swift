import Foundation
import zlib

/// Pure-Swift streaming ZIP archive writer (Store mode, CRC-32 via system zlib).
/// Ideal for iPhone screen recordings (.mp4/.mov) because videos are already compressed:
/// streams in 1 MB chunks with minimal RAM and zips hundreds of MB in a fraction of a second.
enum ZipPackager {

    struct Entry {
        /// Path inside the ZIP archive (use forward slashes, e.g. "My_Game/01_Clip_1.mp4").
        let archivePath: String
        /// Source file on disk, OR raw in-memory data.
        let fileURL: URL?
        let data: Data?

        init(archivePath: String, fileURL: URL) {
            self.archivePath = archivePath
            self.fileURL = fileURL
            self.data = nil
        }

        init(archivePath: String, data: Data) {
            self.archivePath = archivePath
            self.fileURL = nil
            self.data = data
        }
    }

    enum ZipError: LocalizedError {
        case emptyArchive
        case cannotCreateOutput(URL)
        case unreadableEntry(String)

        var errorDescription: String? {
            switch self {
            case .emptyArchive: return "There are no recordings to package yet."
            case .cannotCreateOutput(let url): return "Could not create ZIP file at \(url.lastPathComponent)."
            case .unreadableEntry(let name): return "Could not read file for ZIP: \(name)"
            }
        }
    }

    private struct CentralRecord {
        let nameData: Data
        let crc: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
        let dosTime: UInt16
        let dosDate: UInt16
    }

    /// Default maximum size per ZIP part: 400 MB (safely under 500 MB upload limits).
    static let defaultMaxPartBytes: UInt64 = 400 * 1024 * 1024

    /// Creates one `.zip` file if total size <= `maxPartBytes`, or multiple standalone
    /// `*_part1ofN.zip`, `*_part2ofN.zip`, ... archives if total size exceeds `maxPartBytes`.
    static func createSplitZips(
        entries: [Entry],
        directory: URL,
        baseName: String,
        maxPartBytes: UInt64 = defaultMaxPartBytes
    ) throws -> [URL] {
        guard !entries.isEmpty else { throw ZipError.emptyArchive }

        // Group entries into bins each <= maxPartBytes (accounting for ~256 bytes ZIP header overhead per entry)
        var buckets: [[Entry]] = []
        var currentBucket: [Entry] = []
        var currentBytes: UInt64 = 22 // EOCD record

        for entry in entries {
            let entrySize = try estimatedEntryBytes(for: entry)
            let overhead: UInt64 = 128 + UInt64(entry.archivePath.utf8.count * 2)
            let needed = entrySize + overhead

            if !currentBucket.isEmpty && (currentBytes + needed) > maxPartBytes {
                buckets.append(currentBucket)
                currentBucket = [entry]
                currentBytes = 22 + needed
            } else {
                currentBucket.append(entry)
                currentBytes += needed
            }
        }
        if !currentBucket.isEmpty {
            buckets.append(currentBucket)
        }

        if buckets.count == 1 {
            let dest = directory.appendingPathComponent("\(baseName).zip")
            let url = try createZip(entries: buckets[0], at: dest)
            return [url]
        }

        let totalParts = buckets.count
        var urls: [URL] = []
        urls.reserveCapacity(totalParts)
        for (idx, bucket) in buckets.enumerated() {
            let partName = "\(baseName)_part\(idx + 1)of\(totalParts).zip"
            let dest = directory.appendingPathComponent(partName)
            let url = try createZip(entries: bucket, at: dest)
            urls.append(url)
        }
        return urls
    }

    private static func estimatedEntryBytes(for entry: Entry) throws -> UInt64 {
        if let data = entry.data {
            return UInt64(data.count)
        }
        guard let url = entry.fileURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            throw ZipError.unreadableEntry(entry.archivePath)
        }
        return size.uint64Value
    }

    /// Creates a standard `.zip` file at `destinationURL` containing all provided `entries`.
    static func createZip(entries: [Entry], at destinationURL: URL) throws -> URL {
        guard !entries.isEmpty else { throw ZipError.emptyArchive }

        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            throw ZipError.cannotCreateOutput(destinationURL)
        }

        let outHandle = try FileHandle(forWritingTo: destinationURL)
        defer { try? outHandle.close() }

        let (dosTime, dosDate) = currentDosDateTime()
        var records: [CentralRecord] = []
        var offset: UInt64 = 0

        for entry in entries {
            let safePath = entry.archivePath
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let nameData = safePath.data(using: .utf8), !nameData.isEmpty else { continue }

            let (crc, size) = try computeCRCAndSize(for: entry)
            let localOffset = UInt32(truncatingIfNeeded: offset)

            // Local File Header (30 bytes + filename)
            var lfh = Data(capacity: 30 + nameData.count)
            lfh.appendLE(UInt32(0x04034B50)) // Signature
            lfh.appendLE(UInt16(20))         // Version needed (2.0)
            lfh.appendLE(UInt16(0x0800))     // UTF-8 filename flag
            lfh.appendLE(UInt16(0))          // Compression: 0 = Store
            lfh.appendLE(dosTime)
            lfh.appendLE(dosDate)
            lfh.appendLE(crc)
            lfh.appendLE(size)               // Compressed size
            lfh.appendLE(size)               // Uncompressed size
            lfh.appendLE(UInt16(nameData.count))
            lfh.appendLE(UInt16(0))          // Extra field length
            lfh.append(nameData)

            try outHandle.write(contentsOf: lfh)
            offset += UInt64(lfh.count)

            // Stream file payload in 1 MB chunks
            let written = try writePayload(of: entry, to: outHandle)
            offset += written

            records.append(CentralRecord(
                nameData: nameData,
                crc: crc,
                size: size,
                localHeaderOffset: localOffset,
                dosTime: dosTime,
                dosDate: dosDate
            ))
        }

        // Central Directory
        let centralDirOffset = UInt32(truncatingIfNeeded: offset)
        var centralDirSize: UInt64 = 0

        for rec in records {
            var cdh = Data(capacity: 46 + rec.nameData.count)
            cdh.appendLE(UInt32(0x02014B50)) // Central directory header signature
            cdh.appendLE(UInt16(20))         // Version made by
            cdh.appendLE(UInt16(20))         // Version needed
            cdh.appendLE(UInt16(0x0800))     // UTF-8 flag
            cdh.appendLE(UInt16(0))          // Compression: Store
            cdh.appendLE(rec.dosTime)
            cdh.appendLE(rec.dosDate)
            cdh.appendLE(rec.crc)
            cdh.appendLE(rec.size)
            cdh.appendLE(rec.size)
            cdh.appendLE(UInt16(rec.nameData.count))
            cdh.appendLE(UInt16(0))          // Extra len
            cdh.appendLE(UInt16(0))          // Comment len
            cdh.appendLE(UInt16(0))          // Disk number start
            cdh.appendLE(UInt16(0))          // Internal attrs
            cdh.appendLE(UInt32(0))          // External attrs
            cdh.appendLE(rec.localHeaderOffset)
            cdh.append(rec.nameData)

            try outHandle.write(contentsOf: cdh)
            centralDirSize += UInt64(cdh.count)
        }

        // End of Central Directory Record (22 bytes)
        var eocd = Data(capacity: 22)
        eocd.appendLE(UInt32(0x06054B50))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(records.count))
        eocd.appendLE(UInt16(records.count))
        eocd.appendLE(UInt32(truncatingIfNeeded: centralDirSize))
        eocd.appendLE(centralDirOffset)
        eocd.appendLE(UInt16(0)) // Comment length

        try outHandle.write(contentsOf: eocd)
        return destinationURL
    }

    // MARK: - Helpers

    private static func computeCRCAndSize(for entry: Entry) throws -> (UInt32, UInt32) {
        if let data = entry.data {
            let crc = data.withUnsafeBytes { ptr -> UInt32 in
                guard let base = ptr.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                return UInt32(crc32(0, base, uInt(data.count)))
            }
            return (crc, UInt32(truncatingIfNeeded: data.count))
        }

        guard let url = entry.fileURL, let handle = try? FileHandle(forReadingFrom: url) else {
            throw ZipError.unreadableEntry(entry.archivePath)
        }
        defer { try? handle.close() }

        var crcVal: uLong = crc32(0, nil, 0)
        var totalSize: UInt64 = 0
        let chunkSize = 1_048_576 // 1 MB

        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            totalSize += UInt64(chunk.count)
            crcVal = chunk.withUnsafeBytes { ptr in
                guard let base = ptr.bindMemory(to: Bytef.self).baseAddress else { return crcVal }
                return crc32(crcVal, base, uInt(chunk.count))
            }
        }

        return (UInt32(truncatingIfNeeded: crcVal), UInt32(truncatingIfNeeded: totalSize))
    }

    private static func writePayload(of entry: Entry, to outHandle: FileHandle) throws -> UInt64 {
        if let data = entry.data {
            try outHandle.write(contentsOf: data)
            return UInt64(data.count)
        }

        guard let url = entry.fileURL, let inHandle = try? FileHandle(forReadingFrom: url) else {
            throw ZipError.unreadableEntry(entry.archivePath)
        }
        defer { try? inHandle.close() }

        var written: UInt64 = 0
        let chunkSize = 1_048_576
        while true {
            let chunk = try inHandle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            try outHandle.write(contentsOf: chunk)
            written += UInt64(chunk.count)
        }
        return written
    }

    private static func currentDosDateTime() -> (UInt16, UInt16) {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let year = max(1980, comps.year ?? 2026) - 1980
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = (comps.second ?? 0) / 2

        let dosTime = UInt16((hour << 11) | (minute << 5) | second)
        let dosDate = UInt16((year << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }

    static func sanitizeFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let collapsed = String(cleaned).replacingOccurrences(of: "__+", with: "_", options: .regularExpression)
        let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return trimmed.isEmpty ? "PCSN_Export" : String(trimmed.prefix(48))
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
