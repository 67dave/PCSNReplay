import Accelerate
import AVFoundation
import CoreGraphics
import Foundation
import UIKit

/// Native iOS port of `croquet_replay-v2.py` using AVFoundation hardware decode + Accelerate vDSP.
/// Runs 100% on-device with zero server or ffmpeg dependency.
actor OnDeviceVideoProcessor {

    enum ProcessorError: LocalizedError {
        case unreadableVideo
        case noVideoTrack
        case failedToSaveImage

        var errorDescription: String? {
            switch self {
            case .unreadableVideo: return "Could not open the selected video file."
            case .noVideoTrack: return "The selected file does not contain a video track."
            case .failedToSaveImage: return "Could not write processed contact sheet to storage."
            }
        }
    }

    // MARK: - Public Full Pass

    func processReplay(
        videoURL: URL,
        outputDir: URL,
        onProgress: @Sendable (String) -> Void = { _ in }
    ) async throws -> ProcessedMediaArtifacts {
        let startClock = Date()
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let asset = AVURLAsset(url: videoURL)
        let durationCM = try await asset.load(.duration)
        let duration = CMTimeGetSeconds(durationCM)
        guard duration.isFinite, duration > 0.1 else {
            throw ProcessorError.unreadableVideo
        }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let vTrack = videoTracks.first else {
            throw ProcessorError.noVideoTrack
        }
        let naturalSize = try await vTrack.load(.naturalSize)
        let preferredTransform = try await vTrack.load(.preferredTransform)
        let displaySize = naturalSize.applying(preferredTransform)
        let width = max(2, Int(abs(displaySize.width).rounded()))
        let height = max(2, Int(abs(displaySize.height).rounded()))

        onProgress("Scanning audio for strikes & chimes…")
        let sounds = await detectSounds(asset: asset)
        try writeSoundsCSV(sounds: sounds, to: outputDir.appendingPathComponent("sounds.csv"))

        // Cluster moments > 0.6 s apart (matches croquet_replay-v2.py)
        var moments: [Double] = []
        for ev in sounds {
            if moments.isEmpty || (ev.time - (moments.last ?? -9.0)) > 0.6 {
                moments.append(ev.time)
            }
        }

        onProgress("Sampling overview & detecting map peeks…")
        let sampleCount = min(48, max(32, Int(duration / 2.0)))
        let sampledFrames = await sampleFrames(
            asset: asset,
            times: linspace(start: 0, end: max(0.0, duration - 0.1), count: sampleCount),
            maxWidth: 230,
            toleranceSeconds: 0.25
        )

        // Build overview.jpg (32 frames in 8x4 grid)
        let overviewName = "overview.jpg"
        let overviewTiles = pickSubset(sampledFrames, targetCount: 32, duration: duration)
        if !overviewTiles.isEmpty {
            let stamped = overviewTiles.map { stamp(image: $0.image, text: String(format: "%.1f", $0.time)) }
            let grid = makeGrid(tiles: stamped, columns: 8)
            try saveJPEG(grid, to: outputDir.appendingPathComponent(overviewName), quality: 0.80)
        }

        // Detect overhead map peeks & usable gameplay window
        let (mapTimes, mapWindows) = Self.detectMapWindows(frames: sampledFrames, duration: duration)
        let usable = Self.detectUsableWindow(frames: sampledFrames)

        // Save high-res map frames
        var mapNames: [String] = []
        if !mapTimes.isEmpty {
            onProgress("Extracting \(mapTimes.count) overhead map frame(s)…")
            let mapFrames = await sampleFrames(asset: asset, times: mapTimes, maxWidth: 640, toleranceSeconds: 0.08)
            for (idx, frame) in mapFrames.enumerated() {
                let name = String(format: "map_%02d.jpg", idx + 1)
                let stamped = stamp(image: frame.image, text: String(format: "MAP %.1fs", frame.time))
                try saveJPEG(stamped, to: outputDir.appendingPathComponent(name), quality: 0.82)
                mapNames.append(name)
            }
        }

        // Extract 10 fps closeup sheets (7 rows x 10 cols per sheet)
        var closeupNames: [String] = []
        if !moments.isEmpty {
            onProgress("Building close-up strips for \(moments.count) moment(s)…")
            closeupNames = try await buildCloseupSheets(
                asset: asset,
                moments: moments,
                duration: duration,
                mapWindows: mapWindows,
                outputDir: outputDir
            )
        }

        let elapsed = Date().timeIntervalSince(startClock)
        return ProcessedMediaArtifacts(
            durationSeconds: duration,
            width: width,
            height: height,
            overviewImageName: overviewTiles.isEmpty ? nil : overviewName,
            closeupImageNames: closeupNames,
            mapImageNames: mapNames,
            mapTimestamps: mapTimes,
            mapWindowStarts: mapWindows.map(\.0),
            mapWindowEnds: mapWindows.map(\.1),
            zoomImageNames: [],
            sounds: sounds,
            usableStart: usable?.0,
            usableEnd: usable?.1,
            processingSeconds: elapsed
        )
    }

    // MARK: - On-Demand Closeups for Muted Visual Moments

    func buildVisualCloseupSheets(
        videoURL: URL,
        moments: [Double],
        duration: Double,
        outputDir: URL
    ) async throws -> [String] {
        guard !moments.isEmpty else { return [] }
        let asset = AVURLAsset(url: videoURL)
        return try await buildCloseupSheets(
            asset: asset,
            moments: Array(moments.prefix(24)),
            duration: duration,
            mapWindows: [],
            outputDir: outputDir
        )
    }

    // MARK: - On-Demand 20 fps Zoom Strip (--at equivalent)

    func generateZoomStrip(
        videoURL: URL,
        outputDir: URL,
        at timestamp: Double,
        fps: Double = 20.0,
        count: Int = 20
    ) async throws -> String {
        let asset = AVURLAsset(url: videoURL)
        let duration = CMTimeGetSeconds(try await asset.load(.duration))
        let start = max(0.0, timestamp - (Double(count) / fps) / 2.0)
        var times: [Double] = []
        for i in 0..<count {
            let t = min(max(0.0, duration - 0.02), start + Double(i) / fps)
            times.append(t)
        }

        let frames = await sampleFrames(asset: asset, times: times, maxWidth: 380, toleranceSeconds: 0.015)
        let cropped = frames.map { frame -> UIImage in
            let lawn = cropVerticalSlice(frame.image, mapMode: false)
            return stamp(image: lawn, text: String(format: "%.2f", frame.time))
        }
        let grid = makeGrid(tiles: cropped, columns: 5)
        let filename = String(format: "at_%.1f.jpg", timestamp)
        try saveJPEG(grid, to: outputDir.appendingPathComponent(filename), quality: 0.90)
        return filename
    }

    // MARK: - Audio Detection (5-bin 195 Hz DFT + RMS Strike Detector)

    private func detectSounds(asset: AVURLAsset) async -> [SoundEvent] {
        guard let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
              let audioTrack = audioTracks.first else {
            return []
        }

        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var samples: [Float] = []
        samples.reserveCapacity(16_000 * 60)

        while reader.status == .reading, let sampleBuffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var length = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &length,
                dataPointerOut: &dataPointer
            )
            if status == kCMBlockBufferNoErr, let ptr = dataPointer, length > 0 {
                let floatCount = length / MemoryLayout<Float>.size
                ptr.withMemoryRebound(to: Float.self, capacity: floatCount) { floatPtr in
                    samples.append(contentsOf: UnsafeBufferPointer(start: floatPtr, count: floatCount))
                }
            }
        }

        return Self.detectSoundsFromPCM(samples)
    }

    /// Pure DSP function matching `croquet_replay-v2.py` (16 kHz mono, N=1024, H=160 / 10ms hop, 4096-pt DFT bins 48..52).
    static func detectSoundsFromPCM(_ x: [Float], sampleRate: Double = 16_000.0) -> [SoundEvent] {
        let N = 1024
        let H = 160 // 10 ms hop
        guard x.count >= N else { return [] }

        let frameCount = (x.count - N) / H + 1
        guard frameCount > 8 else { return [] }

        // Precompute Hanning window
        var hann = [Float](repeating: 0, count: N)
        vDSP_hann_window(&hann, vDSP_Length(N), Int32(vDSP_HANN_NORM))

        // Exact DFT bins in (185, 206) Hz for 4096-point FFT at 16 kHz -> bins 48, 49, 50, 51, 52
        let fftN = 4096.0
        var cosBases: [[Float]] = []
        var sinBases: [[Float]] = []
        for bin in 48...52 {
            var c = [Float](repeating: 0, count: N)
            var s = [Float](repeating: 0, count: N)
            let factor = -2.0 * Double.pi * Double(bin) / fftN
            for n in 0..<N {
                let angle = factor * Double(n)
                c[n] = hann[n] * Float(cos(angle))
                s[n] = hann[n] * Float(sin(angle))
            }
            cosBases.append(c)
            sinBases.append(s)
        }

        var tone = [Float](repeating: 0, count: frameCount)
        var loud = [Float](repeating: 0, count: frameCount)

        x.withUnsafeBufferPointer { buf in
            guard let basePtr = buf.baseAddress else { return }
            for k in 0..<frameCount {
                let ptr = basePtr.advanced(by: k * H)

                // Standard deviation (loudness)
                var mean: Float = 0
                vDSP_meanv(ptr, 1, &mean, vDSP_Length(N))
                var meanSq: Float = 0
                vDSP_measqv(ptr, 1, &meanSq, vDSP_Length(N))
                let variance = max(0, meanSq - mean * mean)
                loud[k] = sqrt(variance)

                // Max magnitude across the 5 chime bins
                var maxMag: Float = 0
                for b in 0..<cosBases.count {
                    var re: Float = 0
                    var im: Float = 0
                    vDSP_dotpr(ptr, 1, cosBases[b], 1, &re, vDSP_Length(N))
                    vDSP_dotpr(ptr, 1, sinBases[b], 1, &im, vDSP_Length(N))
                    let mag = hypot(re, im)
                    if mag > maxMag { maxMag = mag }
                }
                tone[k] = maxMag
            }
        }

        var found: [SoundEvent] = []
        var lastChime: Double = -9.0
        var lastSound: Double = -9.0

        for k in 4..<(frameCount - 4) {
            let t = Double(k * H) / sampleRate
            let roundedT = (t * 100.0).rounded() / 100.0

            // Chime check
            let localMax = tone[max(0, k - 4)...(k + 4)].max() ?? 0
            let localMin = tone[max(0, k - 8)...k].min() ?? 0
            if tone[k] > 5.0
                && tone[k] == localMax
                && tone[k] > 1.2 * localMin
                && (t - lastChime) > 0.065 {
                found.append(SoundEvent(time: roundedT, kind: .chime))
                lastChime = t
            }

            // Strike / contact check
            if loud[k] > 0.006
                && loud[k] > 1.8 * loud[k - 4]
                && (t - lastSound) > 0.08 {
                found.append(SoundEvent(time: roundedT, kind: .sound))
                lastSound = t
            }
        }

        return found
    }

    private func writeSoundsCSV(sounds: [SoundEvent], to url: URL) throws {
        var lines = ["sound_time,type"]
        for s in sounds {
            lines.append(String(format: "%.2f,%@", s.time, s.kind.rawValue))
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Frame Sampling & Contact Sheets

    struct TimedFrame {
        let time: Double
        let image: UIImage
    }

    private func sampleFrames(
        asset: AVURLAsset,
        times: [Double],
        maxWidth: CGFloat,
        toleranceSeconds: Double
    ) async -> [TimedFrame] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth * 2.5)
        let tol = CMTime(seconds: toleranceSeconds, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol

        var results: [TimedFrame] = []
        results.reserveCapacity(times.count)
        for t in times {
            let cm = CMTime(seconds: max(0.0, t), preferredTimescale: 600)
            if let cgImage = try? await generator.image(at: cm).image {
                results.append(TimedFrame(time: t, image: UIImage(cgImage: cgImage)))
            }
        }
        return results
    }

    private func buildCloseupSheets(
        asset: AVURLAsset,
        moments: [Double],
        duration: Double,
        mapWindows: [(Double, Double)],
        outputDir: URL
    ) async throws -> [String] {
        var allRows: [[UIImage]] = []

        for t in moments {
            let isMap = mapWindows.contains { t >= $0.0 && t <= $0.1 }
            let rowStart = max(0.0, t - 0.5)
            let times = (0..<10).map { j in
                min(max(0.0, duration - 0.05), rowStart + Double(j) * 0.1)
            }
            let frames = await sampleFrames(asset: asset, times: times, maxWidth: 220, toleranceSeconds: 0.03)
            var rowImages: [UIImage] = []
            for j in 0..<10 {
                if j < frames.count {
                    let cropped = cropVerticalSlice(frames[j].image, mapMode: isMap)
                    let prefix = (isMap && j == 0) ? "M " : ""
                    let label = String(format: "%@%.1f", prefix, rowStart + Double(j) * 0.1)
                    rowImages.append(stamp(image: cropped, text: label))
                }
            }
            if !rowImages.isEmpty {
                allRows.append(rowImages)
            }
        }

        var names: [String] = []
        let rowsPerSheet = 7
        var sheetIndex = 1
        var cursor = 0
        while cursor < allRows.count {
            let slice = Array(allRows[cursor..<min(cursor + rowsPerSheet, allRows.count)])
            let tiles = slice.flatMap { $0 }
            let grid = makeGrid(tiles: tiles, columns: 10)
            let name = String(format: "closeup_%02d.jpg", sheetIndex)
            try saveJPEG(grid, to: outputDir.appendingPathComponent(name), quality: 0.80)
            names.append(name)
            cursor += rowsPerSheet
            sheetIndex += 1
        }
        return names
    }

    // MARK: - Map Peek & Usable Window Heuristics (Ported from croquet_replay-v2.py)

    private static func detectMapWindows(
        frames: [TimedFrame],
        duration: Double
    ) -> (mapTimes: [Double], mapWindows: [(Double, Double)]) {
        guard frames.count >= 3 else { return ([], []) }

        var isMap: [Bool] = []
        for f in frames {
            guard let cg = f.image.cgImage else {
                isMap.append(false)
                continue
            }
            let w = cg.width
            let h = cg.height
            if h < w {
                isMap.append(false)
                continue
            }
            guard let stats = analyzeRegions(cgImage: cg) else {
                isMap.append(false)
                continue
            }
            let flag = stats.topBright > 55.0
                && stats.botBright < 50.0
                && stats.botDarkFrac > 0.78
                && (stats.topBright - stats.botBright) > 28.0
            isMap.append(flag)
        }

        var groups: [[Int]] = []
        var cur: [Int] = []
        for (i, flag) in isMap.enumerated() {
            if flag {
                if let last = cur.last, (frames[i].time - frames[last].time) > 2.5 {
                    groups.append(cur)
                    cur = [i]
                } else {
                    cur.append(i)
                }
            }
        }
        if !cur.isEmpty { groups.append(cur) }

        var mapTimes: [Double] = []
        var mapWindows: [(Double, Double)] = []
        for g in groups {
            let t0 = frames[g.first!].time
            let t1 = frames[g.last!].time
            mapWindows.append((max(0.0, t0 - 0.6), min(duration, t1 + 0.6)))
            if (t1 - t0) <= 4.0 || g.count < 3 {
                mapTimes.append(frames[g[g.count / 2]].time)
            } else {
                mapTimes.append(t0)
                mapTimes.append(t1)
            }
        }
        return (mapTimes, mapWindows)
    }

    private static func detectUsableWindow(frames: [TimedFrame]) -> (Double, Double)? {
        guard frames.count >= 3 else { return nil }
        var inGame: [Bool] = []
        for f in frames {
            guard let cg = f.image.cgImage, let stats = analyzeRegions(cgImage: cg) else {
                inGame.append(false)
                continue
            }
            inGame.append(stats.midGreenMinusBlue > 18.0)
        }
        guard let first = inGame.firstIndex(of: true),
              let last = inGame.lastIndex(of: true) else {
            return nil
        }
        if first == 0 && last == inGame.count - 1 { return nil }
        return (frames[first].time, frames[last].time)
    }

    private struct RegionStats {
        let topBright: Double
        let botBright: Double
        let botDarkFrac: Double
        let midGreenMinusBlue: Double
    }

    private static func analyzeRegions(cgImage: CGImage) -> RegionStats? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 16, h > 16 else { return nil }

        let bytesPerRow = w * 4
        var rgba = [UInt8](repeating: 0, count: h * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let x0 = Int(Double(w) * 0.08)
        let x1 = Int(Double(w) * 0.92)
        let topY0 = Int(Double(h) * 0.18), topY1 = Int(Double(h) * 0.50)
        let botY0 = Int(Double(h) * 0.62), botY1 = Int(Double(h) * 0.83)
        let midY0 = Int(Double(h) * 0.18), midY1 = Int(Double(h) * 0.55)

        var topSum = 0.0, topCount = 0
        var botSum = 0.0, botDark = 0, botCount = 0
        var midGBSum = 0.0, midCount = 0

        for y in 0..<h {
            let inTop = y >= topY0 && y < topY1
            let inBot = y >= botY0 && y < botY1
            let inMid = y >= midY0 && y < midY1
            if !inTop && !inBot && !inMid { continue }

            let rowOff = y * bytesPerRow
            for x in x0..<x1 {
                let p = rowOff + x * 4
                let r = Double(rgba[p])
                let g = Double(rgba[p + 1])
                let b = Double(rgba[p + 2])
                let bright = (r + g + b) / 3.0

                if inTop {
                    topSum += bright
                    topCount += 1
                }
                if inBot {
                    botSum += bright
                    if bright < 60.0 { botDark += 1 }
                    botCount += 1
                }
                if inMid {
                    midGBSum += (g - b)
                    midCount += 1
                }
            }
        }

        return RegionStats(
            topBright: topCount > 0 ? topSum / Double(topCount) : 0,
            botBright: botCount > 0 ? botSum / Double(botCount) : 0,
            botDarkFrac: botCount > 0 ? Double(botDark) / Double(botCount) : 0,
            midGreenMinusBlue: midCount > 0 ? midGBSum / Double(midCount) : 0
        )
    }

    // MARK: - Image Utilities

    private func cropVerticalSlice(_ image: UIImage, mapMode: Bool) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        let ch = floor(h * 0.62)
        let cy = floor(h * (mapMode ? 0.04 : 0.27))
        let rect = CGRect(x: 0, y: cy, width: w, height: min(ch, h - cy))
        guard let cropped = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: cropped)
    }

    private func stamp(image: UIImage, text: String) -> UIImage {
        let size = image.size
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: fmt)
        return renderer.image { _ in
            image.draw(at: .zero)
            let fontSize = max(11.0, size.width / 11.0)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: UIColor.yellow
            ]
            let textSize = (text as NSString).size(withAttributes: attrs)
            let pill = CGRect(x: 2, y: 2, width: textSize.width + 6, height: textSize.height + 2)
            UIColor.black.withAlphaComponent(0.82).setFill()
            UIRectFill(pill)
            (text as NSString).draw(at: CGPoint(x: 5, y: 3), withAttributes: attrs)
        }
    }

    private func makeGrid(tiles: [UIImage], columns: Int) -> UIImage {
        guard let first = tiles.first else { return UIImage() }
        let tileW = first.size.width
        let tileH = first.size.height
        let rows = (tiles.count + columns - 1) / columns
        let canvasSize = CGSize(width: CGFloat(columns) * tileW, height: CGFloat(rows) * tileH)

        // Force 1x pixel scale (prevents 3x Retina 38 MP grids that caused 10 MB JPEGs!)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: fmt)
        return renderer.image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: canvasSize))
            for (idx, tile) in tiles.enumerated() {
                let r = idx / columns
                let c = idx % columns
                let rect = CGRect(x: CGFloat(c) * tileW, y: CGFloat(r) * tileH, width: tileW, height: tileH)
                tile.draw(in: rect)
            }
        }
    }

    private func saveJPEG(_ image: UIImage, to url: URL, quality: CGFloat) throws {
        guard let data = image.jpegData(compressionQuality: quality) else {
            throw ProcessorError.failedToSaveImage
        }
        try data.write(to: url, options: .atomic)
    }

    private func linspace(start: Double, end: Double, count: Int) -> [Double] {
        guard count > 1 else { return [start] }
        let step = (end - start) / Double(count - 1)
        return (0..<count).map { start + Double($0) * step }
    }

    private func pickSubset(_ frames: [TimedFrame], targetCount: Int, duration: Double) -> [TimedFrame] {
        guard !frames.isEmpty else { return [] }
        let targets = linspace(start: 0, end: max(0.0, duration - 0.1), count: targetCount)
        return targets.compactMap { target in
            frames.min(by: { abs($0.time - target) < abs($1.time - target) })
        }
    }

    // MARK: - Lossless Multi-Game Video Splitting (#505)

    /// Trims a segment out of a multi-game recording using `AVAssetExportPresetPassthrough` (no re-encoding, super fast).
    func trimVideoLosslessly(
        sourceURL: URL,
        startTime: Double,
        endTime: Double,
        outputURL: URL
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw ProcessorError.noVideoTrack
        }
        let startCM = CMTime(seconds: max(0.0, startTime), preferredTimescale: 600)
        let endCM = CMTime(seconds: max(startTime + 0.5, endTime), preferredTimescale: 600)
        exporter.timeRange = CMTimeRange(start: startCM, end: endCM)
        exporter.outputURL = outputURL
        let ext = outputURL.pathExtension.lowercased()
        exporter.outputFileType = (ext == "mov") ? .mov : .mp4
        exporter.shouldOptimizeForNetworkUse = true

        await exporter.export()
        if exporter.status == .completed {
            return outputURL
        }
        throw exporter.error ?? ProcessorError.failedToSaveImage
    }
}
