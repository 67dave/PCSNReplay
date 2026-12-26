import Foundation

/// PCSN broadcast helper: pronunciation rules, HeyGen stillness prompt, Markdown report, and Chat Packet builder.
enum PCSNPrepFormatter {

    static let heyGenVoiceName = "William Prescott – Broadcaster"
    static let heyGenVoiceID = "06c816b952f14fa9b3a6c42aa151f731"

    static let hostStillnessPrompt = """
    Locked-off camera. The anchor stands still and looks directly into the lens. Shoulders and torso stay stationary, hands out of frame. Natural lip sync, relaxed blinking and only very slight head movement. Calm, confident expression with a small smile after the final word. No nodding, swaying, leaning, shrugging, head tilts or exaggerated eyebrow movement.
    """

    static let hostAvoidList = "swaying, leaning, head tilting, shrugging, hand gestures, big expressions, camera movement, text, captions, logos"

    /// Applies official PCSN HeyGen pronunciation fixes.
    static func applyHeyGenPronunciation(_ text: String) -> String {
        var out = text
        out = out.replacingOccurrences(of: "Mike VR", with: "Mike V.R.")
        out = out.replacingOccurrences(of: "Dino Valley", with: "Dyno Valley")
        out = out.replacingOccurrences(of: "V1ctor", with: "Victor")
        return out
    }

    /// Builds a clean Markdown summary following Section 6 of Dave's Poison Croquet Replay Analysis guide.
    static func markdownReport(game: CroquetGame, clip: ReplayClip) -> String {
        var md: [String] = []
        md.append("# PCSN Replay Analysis — \(game.title)")
        md.append("**Clip:** \(clip.label) (`\(clip.originalFilename)`)")
        if let a = clip.artifacts {
            md.append(String(format: "**Video:** %.1f s (%dx%d) · Processed on-device in %.1f s", a.durationSeconds, a.width, a.height, a.processingSeconds))
        }
        md.append("")

        guard let analysis = clip.analysis else {
            md.append("_AI shot analysis has not been run yet._")
            return md.joined(separator: "\n")
        }

        md.append("## Summary")
        md.append(analysis.summary)
        md.append("")

        if analysis.missingTurnDetected {
            md.append("> **Missing turn detected:** \(analysis.missingTurnExplanation)")
            md.append("")
        }

        md.append("## Shot-by-Shot Log")
        md.append("| Shot | Ball | Struck | Action | Left | Status |")
        md.append("|---|---|---|---|---|---|")
        for s in analysis.shots {
            let numLabel = s.isLastShot ? "\(s.shotNumber) LAST" : "\(s.shotNumber)"
            let leftStr = s.shotsLeftAfter.map(String.init) ?? "?"
            md.append("| \(numLabel) | \(s.ballColor.displayName) (\(s.playerName)) | \(s.formattedStruck) | \(s.actionSummary) | \(leftStr) | \(s.confidence.rawValue) |")
        }
        md.append("")

        if !analysis.highlights.isEmpty {
            md.append("## Ranked Highlights")
            for h in analysis.highlights.sorted(by: { $0.rank < $1.rank }) {
                md.append("\(h.rank). **\(h.title)** (`\(ShotEntry.formatTime(h.timestamp))`) — \(h.whyItMatters)")
            }
            md.append("")
        }

        md.append("## Clip Hygiene")
        md.append("- **Speed:** \(analysis.detectedReplaySpeed)")
        md.append("- **Usable window:** \(analysis.usableWindowNote)")
        if !analysis.spoilersNote.isEmpty {
            md.append("- **Spoilers to crop:** \(analysis.spoilersNote)")
        }

        if let prep = analysis.broadcastPrep {
            md.append("")
            md.append("## PCSN Broadcast Prep (\(prep.targetDurationSeconds)s)")
            md.append("**Story:** \(prep.storyTitle)")
            md.append("**Hook:** \(prep.hookIdea)")
            md.append("")
            md.append("### HeyGen Voice Lines (\(heyGenVoiceName))")
            for line in prep.heyGenLines {
                md.append("#### `\(line.clipFilename)` (\(line.section), ~\(String(format: "%.1f", line.approxSeconds))s)")
                md.append("```")
                md.append(applyHeyGenPronunciation(line.spokenText))
                md.append("```")
            }
            md.append("")
            md.append("### Edit Beat Sheet")
            for beat in prep.editBeats {
                let hl = beat.lowerThirdHeadline.map { " | Headline: **\($0)**" } ?? ""
                md.append("- **\(beat.timeRange):** \(beat.treatment)\(hl)")
            }
            md.append("")
            md.append("_\(PCSNTheme.trademarkLine)_")
        }

        return md.joined(separator: "\n")
    }

    /// Builds a compact, ready-to-paste prompt for Option B (sharing the on-device JPEGs to any AI chat).
    static func chatPacketPrompt(game: CroquetGame, clip: ReplayClip) -> String {
        var lines: [String] = []
        lines.append("Analyze this Poison Croquet replay for PCSN using the attached on-device contact sheets (overview.jpg, closeup_NN.jpg, map_NN.jpg) and sound events below.")
        lines.append("")
        lines.append(game.contextSummary())
        lines.append("")
        if let a = clip.artifacts {
            lines.append(String(format: "Clip: %@ (%.1fs, %dx%d)", clip.originalFilename, a.durationSeconds, a.width, a.height))
            if let s = a.usableStart, let e = a.usableEnd {
                lines.append(String(format: "Estimated usable gameplay window: %.1fs to %.1fs", s, e))
            }
            if !a.mapTimestamps.isEmpty {
                lines.append("Detected overhead map peeks at: " + a.mapTimestamps.map { String(format: "%.1fs", $0) }.joined(separator: ", "))
            }
            let chimeCount = a.sounds.filter { $0.kind == .chime }.count
            lines.append("Detected sounds (\(a.sounds.count) total, \(chimeCount) chimes):")
            for ev in a.sounds.prefix(80) {
                lines.append(String(format: "  %.2f, %@", ev.time, ev.kind.rawValue))
            }
        }
        lines.append("")
        lines.append("Please return: (1) 2-3 sentence summary, (2) shot-by-shot timed log to 0.1s with shots-left check and LAST shot flags, (3) ranked highlights, (4) updated game state, and (5) a 30-second (~80 words) PCSN HeyGen script using 'Mike V.R.' and 'Dyno Valley' with a spoiler-free opener.")
        return lines.joined(separator: "\n")
    }
}
