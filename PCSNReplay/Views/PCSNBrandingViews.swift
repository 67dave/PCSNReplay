import AVKit
import SwiftUI
import UIKit

/// Floodlit nighttime croquet stadium background with subtle diagonal broadcast accent.
struct PCSNStudioBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0x0B / 255.0, green: 0x1E / 255.0, blue: 0x3B / 255.0),
                    PCSNTheme.navy,
                    PCSNTheme.navyDeep
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            // Stadium floodlight glow from upper right
            RadialGradient(
                colors: [PCSNTheme.lime.opacity(0.11), .clear],
                center: UnitPoint(x: 0.85, y: 0.04),
                startRadius: 10,
                endRadius: 340
            )
            .ignoresSafeArea()

            // Subtle gold rim glow from lower left
            RadialGradient(
                colors: [PCSNTheme.gold.opacity(0.06), .clear],
                center: UnitPoint(x: 0.1, y: 0.92),
                startRadius: 10,
                endRadius: 300
            )
            .ignoresSafeArea()
        }
    }
}

/// Custom vector PCSN wicket + chrome wordmark emblem.
struct PCSNLogoMark: View {
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 8 : 11) {
            // Glowing mini wicket + 2 balls icon
            ZStack {
                RoundedRectangle(cornerRadius: compact ? 8 : 11, style: .continuous)
                    .fill(PCSNTheme.navyDeep)
                    .overlay(
                        RoundedRectangle(cornerRadius: compact ? 8 : 11, style: .continuous)
                            .stroke(PCSNTheme.lime.opacity(0.65), lineWidth: 1.5)
                    )
                    .shadow(color: PCSNTheme.lime.opacity(0.35), radius: 8)

                VStack(spacing: 0) {
                    // Wicket arch
                    WicketArchShape()
                        .stroke(PCSNTheme.lime, style: StrokeStyle(lineWidth: compact ? 2.4 : 3.2, lineCap: .round))
                        .frame(width: compact ? 18 : 24, height: compact ? 16 : 22)
                        .shadow(color: PCSNTheme.lime.opacity(0.8), radius: 4)
                    HStack(spacing: compact ? 4 : 6) {
                        Circle()
                            .fill(Color(red: 0.12, green: 0.14, blue: 0.2))
                            .overlay(Circle().stroke(PCSNTheme.ice.opacity(0.8), lineWidth: 0.8))
                            .frame(width: compact ? 6 : 8, height: compact ? 6 : 8)
                        Circle()
                            .fill(PCSNTheme.gold)
                            .frame(width: compact ? 6 : 8, height: compact ? 6 : 8)
                    }
                    .offset(y: compact ? -3 : -4)
                }
            }
            .frame(width: compact ? 32 : 44, height: compact ? 32 : 44)

            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("PCSN")
                        .font(.system(size: compact ? 22 : 30, weight: .black, design: .default))
                        .italic()
                        .tracking(1.0)
                        .foregroundStyle(PCSNTheme.chromeGradient)
                        .shadow(color: .black.opacity(0.55), radius: 4, y: 2)

                    Text("STUDIO")
                        .font(.system(size: compact ? 9 : 11, weight: .heavy))
                        .tracking(1.6)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(PCSNTheme.lime)
                        .foregroundStyle(PCSNTheme.navy)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }

                if !compact {
                    Text("POISON CROQUET® SPORTS NETWORK")
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(1.4)
                        .foregroundStyle(PCSNTheme.ice.opacity(0.85))
                }
            }
        }
    }
}

struct WicketArchShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = rect.width / 2
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(
            center: CGPoint(x: rect.midX, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(0),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return p
    }
}

/// Pulsing live studio pill indicator.
struct PCSNOnAirPill: View {
    var label: String = "ON-DEVICE ENGINE"
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(PCSNTheme.lime)
                .frame(width: 7, height: 7)
                .scaleEffect(pulse ? 1.25 : 0.85)
                .opacity(pulse ? 1.0 : 0.55)
                .shadow(color: PCSNTheme.lime, radius: 4)
            Text(label)
                .font(.system(size: 10, weight: .heavy))
                .tracking(1.1)
                .foregroundStyle(PCSNTheme.lime)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(PCSNTheme.lime.opacity(0.12))
        .overlay(Capsule().stroke(PCSNTheme.lime.opacity(0.35), lineWidth: 1))
        .clipShape(Capsule())
        .onAppear {
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

/// Prominent app version badge shown on the title masthead and splash screen.
struct AppVersionPill: View {
    var accent: Color = PCSNTheme.lime

    var body: some View {
        Text(PCSNTheme.appVersionFull)
            .font(.system(size: 11, weight: .black, design: .monospaced))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(PCSNTheme.navyDeep.opacity(0.9))
            .foregroundStyle(accent)
            .overlay(Capsule().stroke(accent.opacity(0.55), lineWidth: 1.2))
            .clipShape(Capsule())
    }
}

/// Top-of-page network switcher allowing instant toggle between PCSN (Poison Croquet) and BNSN (Clash of Clans).
struct NetworkSwitcherBar: View {
    @Binding var selected: StudioNetwork

    var body: some View {
        HStack(spacing: 6) {
            ForEach(StudioNetwork.allCases) { net in
                let isSelected = (selected == net)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selected = net
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: net == .pcsn ? "sportscourt.fill" : "shield.lefthalf.filled")
                            .font(.caption.bold())
                        Text(net.rawValue)
                            .font(.system(size: 13, weight: .black))
                            .italic()
                            .tracking(1.0)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(isSelected ? net.accentColor : Color.clear)
                    .foregroundStyle(isSelected ? PCSNTheme.navy : PCSNTheme.ice.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(PCSNTheme.panel.opacity(0.9))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(selected.accentColor.opacity(0.4), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

/// Quick 2-mode sync toggle: Out & About (On-Device) vs At Laptop (Auto-Sync + Video).
struct SyncWorkflowModeBar: View {
    @Binding var mode: SyncWorkflowMode

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                ForEach(SyncWorkflowMode.allCases) { option in
                    let isSelected = (mode == option)
                    let accent = option == .atLaptop ? PCSNTheme.lime : PCSNTheme.ice
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            mode = option
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: option.iconName)
                                .font(.caption.bold())
                            VStack(alignment: .leading, spacing: 0) {
                                Text(option.rawValue)
                                    .font(.system(size: 11.5, weight: .black))
                                Text(option.subtitle.uppercased())
                                    .font(.system(size: 8.5, weight: .bold))
                                    .tracking(0.6)
                                    .opacity(0.85)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 8)
                        .background(isSelected ? accent.opacity(0.22) : Color.clear)
                        .foregroundStyle(isSelected ? accent : PCSNTheme.ice.opacity(0.7))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(isSelected ? accent.opacity(0.65) : Color.clear, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(PCSNTheme.navyDeep.opacity(0.75))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(PCSNTheme.ice.opacity(0.18), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

            Text(mode == .atLaptop
                 ? "At Laptop: New replays auto-upload scan + video to PCSN Cloud right after scanning."
                 : "Out & About: Replays stay on your phone until you tap Sync.")
                .font(.system(size: 10))
                .foregroundStyle(PCSNTheme.ice.opacity(0.75))
        }
    }
}

/// Broadcast-grade hero masthead for the home screen.
struct PCSNHeroMasthead: View {
    let gameCount: Int
    let clipCount: Int
    let readyCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                PCSNLogoMark(compact: false)
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    AppVersionPill(accent: PCSNTheme.lime)
                    PCSNOnAirPill(label: "LIVE")
                }
            }

            // Diagonal sports broadcast divider bar
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(PCSNTheme.ice.opacity(0.14))
                    .frame(height: 2)
                Rectangle()
                    .fill(PCSNTheme.limeGlowGradient)
                    .frame(width: 110, height: 2.5)
                    .shadow(color: PCSNTheme.lime.opacity(0.7), radius: 4)
            }

            // 3 Telemetry stat tiles
            HStack(spacing: 10) {
                statTile(value: "\(gameCount)", label: "GAMES", accent: PCSNTheme.white)
                statTile(value: "\(clipCount)", label: "REPLAYS", accent: PCSNTheme.lime)
                statTile(value: "\(readyCount)", label: "ANALYZED", accent: PCSNTheme.gold)
            }

            HStack {
                Text("WHO'S OUT NEXT?")
                    .font(.system(size: 11, weight: .black))
                    .italic()
                    .tracking(1.6)
                    .foregroundStyle(PCSNTheme.gold)
                Spacer()
                Text("100% ON-DEVICE VIDEO ENGINE")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(PCSNTheme.ice.opacity(0.75))
            }
        }
        .padding(16)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [PCSNTheme.panelElevated, PCSNTheme.panel, PCSNTheme.navy],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                // Subtle diagonal broadcast sheen
                GeometryReader { geo in
                    Path { p in
                        p.move(to: CGPoint(x: geo.size.width * 0.62, y: 0))
                        p.addLine(to: CGPoint(x: geo.size.width, y: 0))
                        p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                        p.addLine(to: CGPoint(x: geo.size.width * 0.44, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(PCSNTheme.lime.opacity(0.04))
                }
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [PCSNTheme.lime.opacity(0.5), PCSNTheme.ice.opacity(0.18)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.2
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }

    private func statTile(value: String, label: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 22, weight: .black, design: .rounded))
                .foregroundStyle(accent)
            Text(label)
                .font(.system(size: 9.5, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(PCSNTheme.ice.opacity(0.8))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(PCSNTheme.navyDeep.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(PCSNTheme.ice.opacity(0.12), lineWidth: 1)
        )
    }
}

/// 3D glossy croquet ball with specular highlight and rim lighting.
struct CroquetBallSphere: View {
    let color: BallColor
    var size: CGFloat = 14
    var isPoison: Bool = false

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            color.swiftUIColor.opacity(0.95),
                            color.swiftUIColor,
                            Color.black.opacity(0.8)
                        ],
                        center: UnitPoint(x: 0.32, y: 0.28),
                        startRadius: size * 0.08,
                        endRadius: size * 0.72
                    )
                )
                .frame(width: size, height: size)
                .overlay(
                    Circle()
                        .fill(Color.white.opacity(0.55))
                        .frame(width: size * 0.32, height: size * 0.24)
                        .offset(x: -size * 0.16, y: -size * 0.20)
                )
                .overlay(
                    Circle()
                        .stroke(isPoison ? PCSNTheme.gold : Color.white.opacity(0.65), lineWidth: isPoison ? 1.8 : 0.9)
                )
                .shadow(color: isPoison ? PCSNTheme.gold.opacity(0.7) : .black.opacity(0.5), radius: isPoison ? 4 : 2, y: 1)
        }
    }
}

/// Sports-broadcast slanted section header with lime accent bar.
struct BroadcastSectionHeader: View {
    let title: String
    var trailingText: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(PCSNTheme.lime)
                .frame(width: 4, height: 14)
                .rotationEffect(.degrees(12))
            Text(title.uppercased())
                .font(.system(size: 12, weight: .black))
                .italic()
                .tracking(1.3)
                .foregroundStyle(PCSNTheme.white)
            Spacer()
            if let trailingText {
                Text(trailingText)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(PCSNTheme.ice.opacity(0.8))
            }
        }
    }
}

/// Native iOS Share Sheet for exporting `.zip` packages to AirDrop, Files, Messages, etc.
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// Reusable in-app video player sheet for watching any local replay clip or multi-game split segment.
struct ClipVideoPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    let title: String
    var startTime: Double = 0

    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    ProgressView().tint(PCSNTheme.lime)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        player?.pause()
                        dismiss()
                    }
                    .bold()
                }
            }
            .onAppear {
                let p = AVPlayer(url: url)
                if startTime > 0.1 {
                    let cm = CMTime(seconds: startTime, preferredTimescale: 600)
                    p.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                self.player = p
                p.play()
            }
            .onDisappear {
                player?.pause()
                player = nil
            }
        }
    }
}
