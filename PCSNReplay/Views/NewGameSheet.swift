import SwiftUI

struct NewGameSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var format: GameFormat = .freeForAllOneBall
    @State private var courseName: String = "Dino Valley"
    @State private var isRated: Bool = false
    @State private var players: [PlayerBall] = [
        PlayerBall(playerName: "Dave", ballColor: .blue),
        PlayerBall(playerName: "Mike VR", ballColor: .red)
    ]

    private let knownCourses = ["Dino Valley", "Episode 4 Lawn", "Custom Course"]
    private let quickNames = ["Dave", "Mike VR", "V1ctor", "First Poison", "Frances", "Mary", "Bob", "Pete"]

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
                    Text("Colors change every game—set them from this match's scoreboard. \"YOU\" on screen is Dave.")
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
            .navigationTitle("New Game")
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
                    .disabled(players.isEmpty)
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
        let autoTitle = players.map(\.playerName).filter { !$0.isEmpty }.prefix(3).joined(separator: " vs ")
        let finalTitle = trimmedTitle.isEmpty ? (autoTitle.isEmpty ? "Poison Croquet Match" : autoTitle) : trimmedTitle
        let cleanedPlayers = players.map { p -> PlayerBall in
            var copy = p
            if copy.playerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                copy.playerName = copy.ballColor.displayName
            }
            return copy
        }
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
        dismiss()
    }
}
