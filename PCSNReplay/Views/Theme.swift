import SwiftUI

/// Official PCSN (Poison Croquet® Sports Network) visual identity & sports-broadcast design system.
enum PCSNTheme {
    static let navy = Color(red: 0x06 / 255.0, green: 0x12 / 255.0, blue: 0x27 / 255.0)       // #061227
    static let navyDeep = Color(red: 0x03 / 255.0, green: 0x0A / 255.0, blue: 0x17 / 255.0)
    static let panel = Color(red: 0x11 / 255.0, green: 0x2A / 255.0, blue: 0x48 / 255.0)      // #112A48
    static let panelElevated = Color(red: 0x18 / 255.0, green: 0x38 / 255.0, blue: 0x5E / 255.0)
    static let lime = Color(red: 0xB6 / 255.0, green: 0xFF / 255.0, blue: 0x30 / 255.0)       // #B6FF30
    static let gold = Color(red: 0xFF / 255.0, green: 0xBC / 255.0, blue: 0x3D / 255.0)       // #FFBC3D
    static let ice = Color(red: 0xC3 / 255.0, green: 0xD6 / 255.0, blue: 0xEA / 255.0)        // #C3D6EA
    static let white = Color(red: 0xF5 / 255.0, green: 0xFA / 255.0, blue: 0xFF / 255.0)      // #F5FAFF
    static let danger = Color(red: 0xFF / 255.0, green: 0x5B / 255.0, blue: 0x5B / 255.0)

    static let chromeGradient = LinearGradient(
        colors: [
            Color(red: 1.0, green: 1.0, blue: 1.0),
            Color(red: 0.78, green: 0.86, blue: 0.94),
            Color(red: 0.96, green: 0.98, blue: 1.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    static let limeGlowGradient = LinearGradient(
        colors: [lime, Color(red: 0.56, green: 0.92, blue: 0.14)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cardGradient = LinearGradient(
        colors: [panel.opacity(0.95), Color(red: 0x0B / 255.0, green: 0x1E / 255.0, blue: 0x38 / 255.0).opacity(0.96)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let trademarkLine = "Poison Croquet® is a registered trademark of VR Pro Video LLC. Used with permission."

    static var appVersionShort: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
        return "v\(ver)"
    }

    static var appVersionFull: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "2"
        return "v\(ver) (b\(build))"
    }
}

enum StudioNetwork: String, CaseIterable, Identifiable {
    case pcsn = "PCSN"
    case bnsn = "BNSN"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .pcsn: return "POISON CROQUET® SPORTS NETWORK"
        case .bnsn: return "BASH NATION SPORTS NETWORK"
        }
    }

    var accentColor: Color {
        switch self {
        case .pcsn: return PCSNTheme.lime
        case .bnsn: return PCSNTheme.gold
        }
    }
}

struct PCSNCardModifier: ViewModifier {
    var borderColor: Color = PCSNTheme.ice.opacity(0.20)
    var accentStripe: Color? = nil

    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(PCSNTheme.cardGradient)
                    if let stripe = accentStripe {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(stripe)
                            .frame(width: 4)
                            .padding(.vertical, 10)
                            .padding(.leading, 2)
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(borderColor, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.28), radius: 10, x: 0, y: 5)
    }
}

extension View {
    func pcsnCard(borderColor: Color = PCSNTheme.ice.opacity(0.20), accentStripe: Color? = nil) -> some View {
        modifier(PCSNCardModifier(borderColor: borderColor, accentStripe: accentStripe))
    }
}
