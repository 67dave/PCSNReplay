import SwiftUI

/// Review & Confirm sheet shown after picking 1–20 videos from the Home screen.
/// Lets Dave verify detected opponent names, multi-game splits, and target games before anything is filed or synced!
struct ImportReviewSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @Binding var items: [StagedImportItem]
    let skippedDuplicates: [String]
    let onConfirm: ([StagedImportItem]) -> Void
    let onCancel: () -> Void

    @State private var previewingItem: StagedImportItem?

    private var activeGames: [CroquetGame] {
        store.games.filter { $0.isHistorical != true }
    }

    private var includedCount: Int {
        items.filter(\.isIncluded).count
    }

    private var splitCount: Int {
        items.filter(\.isSplitPart).count
    }

    var body: some View {
        NavigationStack {
            List {
                if !skippedDuplicates.isEmpty {
                    Section {
                        Label(
                            "Skipped \(skippedDuplicates.count) duplicate recording\(skippedDuplicates.count == 1 ? "" : "s"): \(skippedDuplicates.joined(separator: ", "))",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Check each replay's opponent & game below, then tap File & Process.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if splitCount > 0 {
                            Label("Multi-game recording detected — split into separate clips automatically.", systemImage: "scissors")
                                .font(.caption.bold())
                                .foregroundStyle(PCSNTheme.lime)
                        }
                    }
                }

                Section("Replays to File (\(includedCount) of \(items.count))") {
                    ForEach($items) { $item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Toggle("", isOn: $item.isIncluded)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)

                                Button {
                                    previewingItem = item
                                } label: {
                                    ZStack {
                                        if let img = item.thumbnailImage {
                                            Image(uiImage: img)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 44, height: 68)
                                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        } else {
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(PCSNTheme.navyDeep)
                                                .frame(width: 44, height: 68)
                                        }
                                        Image(systemName: "play.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(.white)
                                            .shadow(radius: 3)
                                    }
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displaySubtitle)
                                        .font(.caption.bold())
                                    if !item.allBalls.isEmpty {
                                        HStack(spacing: 4) {
                                            ForEach(item.allBalls, id: \.self) { col in
                                                Circle()
                                                    .fill(col.swiftUIColor)
                                                    .frame(width: 10, height: 10)
                                                    .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 0.7))
                                            }
                                            Text(item.allBalls.count == 4 ? "2-Ball" : "1v1")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text("Tap thumbnail to watch")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }

                            if item.isIncluded {
                                Picker("File Into", selection: $item.targetGameID) {
                                    Text(newGamePreviewLabel(for: item))
                                        .tag(UUID?.none)
                                    if !activeGames.isEmpty {
                                        Divider()
                                        ForEach(activeGames) { g in
                                            Text(g.title).tag(UUID?.some(g.id))
                                        }
                                    }
                                }
                                .font(.caption)

                                if item.targetGameID == nil {
                                    HStack(spacing: 6) {
                                        Text("Opponent:")
                                            .font(.caption2.bold())
                                            .foregroundStyle(item.detectedOpponent.trimmingCharacters(in: .whitespaces).isEmpty ? .orange : .secondary)
                                        TextField("Enter opponent name…", text: $item.detectedOpponent)
                                            .font(.caption)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                }

                                TextField("Optional: What to look for in this shot?", text: $item.lookForNote)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Review & File Replays")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("File & Process (\(includedCount))") {
                        let chosen = items.filter(\.isIncluded)
                        dismiss()
                        onConfirm(chosen)
                    }
                    .bold()
                    .disabled(includedCount == 0)
                }
            }
            .sheet(item: $previewingItem) { item in
                ClipVideoPreviewSheet(
                    url: item.sourceFileURL,
                    title: item.displaySubtitle,
                    startTime: item.startTime
                )
            }
        }
    }

    private func newGamePreviewLabel(for item: StagedImportItem) -> String {
        let opp = item.detectedOpponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let df = DateFormatter()
        df.dateFormat = "MMM d"
        let d = df.string(from: Date())
        if opp.isEmpty {
            return "New Game: \(d) · New Match"
        }
        return "New Game: \(d) · vs \(opp)"
    }
}
