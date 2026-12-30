import SwiftUI

struct NewGameSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    var editingGame: CroquetGame? = nil

    @State private var title: String = ""
    @State private var format: GameFormat = .freeForAllOneBall
    @State private var courseName: String = "Auto-Detect"
    @State private var isRated: Bool = false
    @State private var players: [PlayerBall] = []

    private let knownCourses = ["Auto-Detect", "Dino Valley", "Episode 4 Lawn", "Custom Course"]
    private let quickNames = ["Dave", "Mike VR", "V1ctor", "First Poison", "Frances", "Mary", "Bob", "Pete"]

    init(editingGame: CroquetGame? = nil) {
        self.editingGame = editingGame
        if let game = editingGame {
            _title = State(initialValue: game.title == "New Match (Auto-Detect)" ? "" : game.title)
            _format = State(initialValue: game.format)
            _courseName = State(initialValue: game.courseName.isEmpty ? "Auto-Detect" : game.courseName)
            _isRated = State(initialValue: game.isRated)
            _players = State(initialValue: game.orderedPlayers)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Game Details") {
                    TextField("Game Title (e.g. Friday Night 2v2)", text: $title)
                    Picker("Format", selection: $format) {
                        ForEach(GameFormat.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    Picker("Course", selection: $courseName) {
                        ForEach(knownCourses, id: \.self) { c in
                            Text(c).tag(c)
                        }
                    }
                    Toggle("Rated Match", isOn: $isRated)
                }

                Section {
                    ForEach($players) { $player in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Menu {
                                    ForEach(BallColor.allCases) { color in
                                        Button(color.displayName) {
                                            player.ballColor = color
                                        }
                                    }
                                } label: {
                                    Circle()
                                        .fill(player.ballColor.swiftUIColor)
                                        .frame(width: 24, height: 24)
                                        .overlay(Circle().stroke(Color.white.opacity(0.7), lineWidth: 1.5))
                                }

                                TextField("Player Name", text: $player.playerName)

                                if format == .teamsTwoVsTwo {
                                    Menu(player.teamName ?? "Team") {
                                        Button("Team 1") { player.teamName = "Team 1" }
                                        Button("Team 2") { player.teamName = "Team 2" }
                                    }
                                    .font(.caption.bold())
                                    .foregroundStyle(PCSNTheme.gold)
                                }
                            }

                            if editingGame != nil {
                                HStack(spacing: 12) {
                                    Toggle(isOn: Binding(
                                        get: { player.isPoison },
                                        set: { newVal in
                                            player.isPoison = newVal
                                            if newVal {
                                                player.nextWicket = 16
                                            } else if player.nextWicket > 14 {
                                                player.nextWicket = 14
                                            }
                                        }
                                    )) {
                                        Text("Poison")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(player.isPoison ? PCSNTheme.danger : .secondary)
                                    }
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .fixedSize()

                                    if !player.isPoison {
                                        Stepper("W\(player.nextWicket)", value: $player.nextWicket, in: 1...15)
                                            .font(.caption.weight(.semibold))
                                    }
                                }
                                .padding(.leading, 34)
                            }
                        }
                    }
                    .onDelete { offsets in
                        players.remove(atOffsets: offsets)
                    }

                    Button {
                        addNextPlayer()
                    } label: {
                        Label("Add Player", systemImage: "person.badge.plus")
                    }
                    .disabled(players.count >= 6)
                } header: {
                    Text("Players & Ball Colors")
                } footer: {
                    Text("Leave empty to auto-detect players and ball colors from your first analyzed clip. \"YOU\" on screen is Dave.")
                }

                Section("Quick Add Regulars") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quickNames, id: \.self) { name in
                                Button(name) {
                                    addQuickPlayer(name)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle(editingGame == nil ? "New Game" : "Edit Game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveGame()
                    }
                    .bold()
                }
            }
        }
    }

    private func nextUnusedColor() -> BallColor {
        let used = Set(players.map(\.ballColor))
        return BallColor.allCases.first(where: { !used.contains($0) }) ?? .orange
    }

    private func addNextPlayer() {
        let color = nextUnusedColor()
        let team = format == .teamsTwoVsTwo ? (players.count % 2 == 0 ? "Team 1" : "Team 2") : nil
        players.append(PlayerBall(playerName: "", ballColor: color, teamName: team))
    }

    private func addQuickPlayer(_ name: String) {
        guard players.count < 6 else { return }
        if players.contains(where: { $0.playerName.caseInsensitiveCompare(name) == .orderedSame }) { return }
        let color = nextUnusedColor()
        let team = format == .teamsTwoVsTwo ? (players.count % 2 == 0 ? "Team 1" : "Team 2") : nil
        players.append(PlayerBall(playerName: name, ballColor: color, teamName: team))
    }

    private func saveGame() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let autoTitle = players.map(\.playerName).filter { !$0.isEmpty }.prefix(4).joined(separator: " vs ")
        let defaultTitle = players.isEmpty ? "New Match (Auto-Detect)" : autoTitle
        let finalTitle = trimmedTitle.isEmpty ? (defaultTitle.isEmpty ? "Poison Croquet Match" : defaultTitle) : trimmedTitle
        let cleanedPlayers = players.map { p -> PlayerBall in
            var copy = p
            if copy.playerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                copy.playerName = copy.ballColor.displayName
            }
            return copy
        }

        if var existing = editingGame {
            let playersChanged = existing.players != cleanedPlayers
            existing.title = finalTitle
            existing.format = format
            existing.courseName = courseName
            existing.isRated = isRated
            existing.players = cleanedPlayers
            if playersChanged {
                existing.playersLockedByUser = true
                existing.playersHandSetAt = Date()
            }
            if existing.currentTurnColor == nil || !cleanedPlayers.contains(where: { $0.ballColor == existing.currentTurnColor }) {
                existing.currentTurnColor = cleanedPlayers.sorted { $0.ballColor.orderIndex < $1.ballColor.orderIndex }.first?.ballColor
            }
            store.updateGame(existing)
        } else {
            let game = CroquetGame(
                title: finalTitle,
                format: format,
                courseName: courseName,
                isRated: isRated,
                status: .ongoing,
                players: cleanedPlayers,
                currentTurnColor: cleanedPlayers.sorted { $0.ballColor.orderIndex < $1.ballColor.orderIndex }.first?.ballColor
            )
            store.addGame(game)
        }
        dismiss()
    }
}
