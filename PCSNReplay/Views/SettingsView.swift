import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var isTestingCloud = false
    @State private var cloudTestMessage: String?
    @State private var cloudTestSuccess = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server URL", text: $store.bnsnBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    SecureField("BNSN App API Key (same as Mac app)", text: $store.bnsnAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        testBNSNConnection()
                    } label: {
                        HStack {
                            if isTestingCloud {
                                ProgressView()
                            } else {
                                Image(systemName: "network")
                            }
                            Text(isTestingCloud ? "Testing Connection…" : "Test bnsn.online Connection")
                        }
                    }
                    .disabled(isTestingCloud || store.bnsnAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let msg = cloudTestMessage {
                        Label(msg, systemImage: cloudTestSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(cloudTestSuccess ? .green : .orange)
                    }

                    if store.hasBNSNConnection {
                        Toggle("Auto-Sync New Clips After Scan", isOn: $store.autoSyncToBNSN)
                        if store.autoSyncToBNSN {
                            Toggle("Include Raw Video on Auto-Sync", isOn: $store.autoSyncIncludeVideo)
                        }
                    }
                } header: {
                    Text("BNSN Cloud (bnsn.online)")
                } footer: {
                    Text("Connects to the same bnsn.online cloud files and PCSN broadcasts as BNSN Studio on your Mac. Sync is incremental—only new or changed clips upload.")
                }

                Section {
                    Picker("Shot Analysis Engine", selection: $store.aiProvider) {
                        ForEach(AIProvider.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }

                    if store.aiProvider == .onDeviceHUD {
                        Text("Uses the native Swift port of croquet_scan.py (Apple Vision OCR + 195 Hz chime detector + starburst/turn HUD reader). Zero AI API calls, works offline, and handles muted clips.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if store.aiProvider == .gemini {
                        SecureField("Gemini API Key", text: $store.geminiAPIKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else if store.aiProvider == .claude {
                        SecureField("Anthropic API Key", text: $store.claudeAPIKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else if store.aiProvider == .bnsnServer {
                        Text("bnsn.online server-side replay analysis is being wired up with Core & Website. Until that endpoint is live, use On-Device Only or Gemini/Claude, or send scans to a PCSN Broadcast.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if store.aiProvider == .gemini || store.aiProvider == .claude {
                        Toggle("Auto-Analyze After On-Device Processing", isOn: $store.autoRunAIOnImport)
                    }
                } header: {
                    Text("Shot Analysis")
                } footer: {
                    Text("Video decoding, strike/chime audio detection, map detection, and close-up sheets ALWAYS run 100% on your iPhone.")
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

                Section("About") {
                    LabeledContent("App Version", value: PCSNTheme.appVersionFull)
                    LabeledContent("Scanner", value: "iOS-1.1.1 (Zero AI)")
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

    private func testBNSNConnection() {
        isTestingCloud = true
        cloudTestMessage = nil
        Task {
            await store.refreshPCSNBroadcasts()
            if let err = store.cloudError {
                cloudTestSuccess = false
                cloudTestMessage = err
            } else {
                cloudTestSuccess = true
                cloudTestMessage = "Connected! Found \(store.pcsnBroadcasts.count) PCSN broadcast(s)."
            }
            isTestingCloud = false
        }
    }
}
