import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Shot Analysis Engine", selection: $store.aiProvider) {
                        ForEach(AIProvider.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }

                    if store.aiProvider == .gemini {
                        SecureField("Gemini API Key", text: $store.geminiAPIKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else if store.aiProvider == .claude {
                        SecureField("Anthropic API Key", text: $store.claudeAPIKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if store.aiProvider != .manualOnly {
                        Toggle("Auto-Analyze After On-Device Processing", isOn: $store.autoRunAIOnImport)
                    }
                } header: {
                    Text("Vision AI (Optional)")
                } footer: {
                    Text("Video decoding, strike/chime audio detection, map detection, and close-up sheets ALWAYS run 100% on your iPhone. Only the small JPEG contact sheets (~1–3 MB) are sent if you enable Vision AI.")
                }

                Section {
                    Picker("Max Size Per ZIP", selection: $store.maxZipPartMB) {
                        Text("100 MB").tag(100)
                        Text("250 MB").tag(250)
                        Text("400 MB (Default)").tag(400)
                        Text("500 MB").tag(500)
                        Text("1 GB").tag(1024)
                        Text("No Split (Single ZIP)").tag(0)
                    }
                } header: {
                    Text("ZIP Export")
                } footer: {
                    Text("When an export exceeds this limit, PCSN Studio splits it into standalone numbered ZIP files (part1ofN, part2ofN…).")
                }

                Section("PCSN Broadcast Defaults") {
                    LabeledContent("HeyGen Voice", value: PCSNPrepFormatter.heyGenVoiceName)
                    LabeledContent("Voice ID", value: String(PCSNPrepFormatter.heyGenVoiceID.prefix(12)) + "…")
                    LabeledContent("Target Length", value: "~30s (~80 words)")
                    LabeledContent("Outro", value: "3.8s Registered")
                }

                Section {
                    Text(PCSNTheme.trademarkLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
