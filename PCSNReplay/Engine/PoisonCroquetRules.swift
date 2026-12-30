import Foundation

/// Deterministic Poison Croquet rules engine & shots-left validator.
/// Follows https://poisoncroquet.com/rules/ and Dave's Poison Croquet Replay Analysis guide.
enum PoisonCroquetRules {

    /// Runs the shots-left math across a sequence of shots in a clip.
    /// Flags any shot where the math hits 0 yet the same ball keeps shooting (or disagrees with reported count).
    static func validateAndAnnotate(_ shots: [ShotEntry], initialGame: CroquetGame? = nil) -> [ShotEntry] {
        guard !shots.isEmpty else { return [] }

        var result = shots
        var currentBall: BallColor?
        var shotsLeft = 1
        var deadBalls: Set<BallColor> = []
        var isPoison = false

        for i in result.indices {
            var shot = result[i]
            let upSummary = shot.actionSummary.uppercased()

            // Skip dual-pass [MAP PASS] events from rules math so replaying with the map open never double-counts shots
            if upSummary.contains("[MAP PASS]") {
                shot.isLastShot = false
                result[i] = shot
                continue
            }

            // Turn-start HUD markers ("Blue Turn", "Red Turn") establish who is shooting without consuming a stroke
            let isTurnMarker = upSummary.hasPrefix("\(shot.ballColor.rawValue.uppercased()) TURN")
            if isTurnMarker {
                currentBall = shot.ballColor
                shotsLeft = shot.shotsLeftAfter ?? 1
                shot.shotsLeftBefore = shotsLeft
                shot.shotsLeftAfter = shotsLeft
                shot.isLastShot = (shotsLeft == 1)
                if let p = initialGame?.player(for: shot.ballColor) {
                    deadBalls = Set(p.deadToColors)
                    isPoison = p.isPoison || shot.isPoisonBall
                } else {
                    deadBalls = []
                    isPoison = shot.isPoisonBall
                }
                result[i] = shot
                continue
            }

            // New turn starts when ball color changes
            if shot.ballColor != currentBall {
                currentBall = shot.ballColor
                shotsLeft = shot.shotsLeftBefore ?? 1
                if let p = initialGame?.player(for: shot.ballColor) {
                    deadBalls = Set(p.deadToColors)
                    isPoison = p.isPoison || shot.isPoisonBall
                } else {
                    deadBalls = []
                    isPoison = shot.isPoisonBall
                }
            } else if shotsLeft <= 0 {
                // Only flag a rules mismatch when the previous entry was a full stroke (not a HUD-only motion/chime marker)
                let prevSummary = i > 0 ? result[i - 1].actionSummary.uppercased() : ""
                let prevIsObservational = prevSummary.contains("SHOT / MOVE")
                    || prevSummary.contains("VISUAL SHOT")
                    || prevSummary.contains("CHIME (WICKET / STAKE)")
                    || prevSummary.contains("[MAP PASS]")
                if i > 0, !prevIsObservational, result[i - 1].confidence != .confirmed {
                    result[i - 1].confidence = .check
                    result[i - 1].checkReason = "Rules math reached 0 shots left, but \(shot.ballColor.displayName) kept shooting — check for missed hit or wicket."
                }
                shotsLeft = max(1, shot.shotsLeftBefore ?? 1)
            }

            let before = shotsLeft
            shot.shotsLeftBefore = before
            shot.isLastShot = (before == 1)

            // Consume 1 shot for the stroke
            var after = max(0, before - 1)

            if isPoison || shot.isPoisonBall {
                isPoison = true
                shot.isPoisonBall = true
                // Poison earns 1 shot per ball knocked out, never more than 1 saved
                if !shot.knockedOutBalls.isEmpty || !shot.hitBalls.isEmpty {
                    after = 1
                }
            } else {
                // Wicket, stake, or 195 Hz score CHIME wipes saved shots first, then awards +1 (or +2 for double wicket)
                let isChimeScore = upSummary.contains("CHIME (WICKET / STAKE)") || upSummary.contains("WICKET CLEARED")
                let isPlusOneCallout = upSummary.contains("+1 SHOT")
                let isPlusTwoCallout = upSummary.contains("+2 SHOT")

                if !shot.clearedWickets.isEmpty {
                    after = shot.clearedWickets.count
                    deadBalls.removeAll()
                } else if shot.hitTurnStake || shot.hitPoisonStake {
                    after = 1
                    if shot.hitPoisonStake {
                        isPoison = true
                        shot.isPoisonBall = true
                    }
                } else if isChimeScore || isPlusOneCallout {
                    after = 1
                } else if isPlusTwoCallout {
                    after += 2
                }

                // Live ball hits earn +2 each and stack (including with a wicket cleared on the same stroke)
                if !shot.hitBalls.isEmpty && !shot.hitDeadBall {
                    var earnedHits = 0
                    for target in shot.hitBalls {
                        if !deadBalls.contains(target) {
                            earnedHits += 1
                            deadBalls.insert(target)
                        }
                    }
                    if earnedHits > 0 {
                        after += earnedHits * 2
                    }
                }

                // Out of bounds costs 1 saved shot if you have one
                if shot.outOfBounds && after > 0 {
                    after -= 1
                }
            }

            // If this is a HUD-only observational event ("Shot / Move") and the HUD showed shotsLeftAfter, trust the HUD
            let isHUDMove = upSummary.contains("SHOT / MOVE") || upSummary.contains("VISUAL SHOT")
            if isHUDMove, let hudLeft = shot.shotsLeftAfter {
                after = hudLeft
            } else if let reported = shot.shotsLeftAfter, reported != after, shot.confidence != .confirmed {
                shot.confidence = .check
                shot.checkReason = "Reported \(reported) shot(s) left, but Poison Croquet rules compute \(after)."
            }

            shot.shotsLeftAfter = after
            shotsLeft = after
            result[i] = shot
        }

        return result
    }

    /// Applies validated shot outcomes onto a CroquetGame to update next wickets, dead balls, poison, eliminations, and turn order.
    static func apply(shots: [ShotEntry], to game: CroquetGame) -> CroquetGame {
        var updated = game
        guard !shots.isEmpty else { return updated }

        for shot in shots {
            guard let idx = updated.players.firstIndex(where: { $0.ballColor == shot.ballColor }) else { continue }

            if let maxWicket = shot.clearedWickets.max() {
                updated.players[idx].nextWicket = max(updated.players[idx].nextWicket, maxWicket + 1)
                updated.players[idx].deadToColors.removeAll()
            }
            if shot.hitPoisonStake {
                // Only mark a ball poison if it has reached wicket 14+ (or is starting from unknown W1 in a mid-game clip)
                let currentWk = updated.players[idx].nextWicket
                let cleared14 = shot.clearedWickets.contains(14)
                if currentWk >= 14 || currentWk == 1 || cleared14 || updated.players[idx].isPoison {
                    updated.players[idx].isPoison = true
                    updated.players[idx].nextWicket = 16
                }
            }
            for target in shot.hitBalls where !shot.hitDeadBall {
                if !updated.players[idx].deadToColors.contains(target) {
                    updated.players[idx].deadToColors.append(target)
                }
            }
            for koColor in shot.knockedOutBalls {
                if let koIdx = updated.players.firstIndex(where: { $0.ballColor == koColor }) {
                    updated.players[koIdx].isEliminated = true
                    let remainingAlive = updated.players.filter { !$0.isEliminated }.count
                    updated.players[koIdx].finishPlace = remainingAlive + 1
                }
            }
        }

        // Advance turn order if the final shot ended with 0 shots left
        if let lastShot = shots.last {
            if (lastShot.shotsLeftAfter ?? 0) == 0 {
                updated.currentTurnColor = nextActiveColor(after: lastShot.ballColor, in: updated)
            } else {
                updated.currentTurnColor = lastShot.ballColor
            }
        }

        // Check if only 1 ball remains alive in FFA
        let alive = updated.activePlayers
        if updated.players.count > 1 && alive.count == 1 {
            if let winnerIdx = updated.players.firstIndex(where: { $0.id == alive[0].id }) {
                updated.players[winnerIdx].finishPlace = 1
            }
            updated.status = .finished
        }

        updated.updatedAt = Date()
        return updated
    }

    static func nextActiveColor(after color: BallColor, in game: CroquetGame) -> BallColor? {
        let active = game.activePlayers
        guard !active.isEmpty else { return nil }
        if let next = active.first(where: { $0.ballColor.orderIndex > color.orderIndex }) {
            return next.ballColor
        }
        return active.first?.ballColor
    }
}
