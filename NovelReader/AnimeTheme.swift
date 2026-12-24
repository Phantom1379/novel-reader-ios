import SwiftUI

enum ReaderTheme: String, CaseIterable, Identifiable, Codable {
    case midnight = "Midnight"
    case sakuraPaper = "Sakura"
    case parchment = "Parchment"

    var id: String { rawValue }
}

enum AnimeTheme {
    static let canvasTop = Color(red: 0.043, green: 0.051, blue: 0.090)     // #0B0D17
    static let canvasBottom = Color(red: 0.075, green: 0.071, blue: 0.145)  // #131225
    static let surface = Color(red: 0.098, green: 0.114, blue: 0.188)       // #191D30
    static let surfaceElevated = Color(red: 0.145, green: 0.165, blue: 0.265)

    static let sakura = Color(red: 1.00, green: 0.42, blue: 0.62)           // #FF6B9E
    static let violet = Color(red: 0.56, green: 0.38, blue: 0.98)           // #8F61FA
    static let cyanGlow = Color(red: 0.36, green: 0.84, blue: 0.98)         // #5CD6FA
    static let mint = Color(red: 0.28, green: 0.88, blue: 0.68)

    static let accentGradient = LinearGradient(
        colors: [sakura, violet],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let backgroundGradient = LinearGradient(
        colors: [canvasTop, canvasBottom],
        startPoint: .top,
        endPoint: .bottom
    )

    static func paperBackground(for theme: ReaderTheme) -> Color {
        switch theme {
        case .midnight: return Color(red: 0.051, green: 0.059, blue: 0.106)
        case .sakuraPaper: return Color(red: 0.985, green: 0.949, blue: 0.961)
        case .parchment: return Color(red: 0.957, green: 0.925, blue: 0.863)
        }
    }

    static func paperText(for theme: ReaderTheme) -> Color {
        switch theme {
        case .midnight: return Color.white.opacity(0.92)
        case .sakuraPaper: return Color(red: 0.18, green: 0.14, blue: 0.20)
        case .parchment: return Color(red: 0.22, green: 0.17, blue: 0.12)
        }
    }
}

struct AnimeBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        ZStack {
            AnimeTheme.backgroundGradient.ignoresSafeArea()
            RadialGradient(
                colors: [AnimeTheme.violet.opacity(0.22), .clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 360
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [AnimeTheme.sakura.opacity(0.11), .clear],
                center: .bottomLeading,
                startRadius: 10,
                endRadius: 300
            )
            .ignoresSafeArea()
            content
        }
    }
}

extension View {
    func animeBackground() -> some View {
        modifier(AnimeBackgroundModifier())
    }
}

struct AnimeCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(AnimeTheme.surface.opacity(0.90))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.15), AnimeTheme.sakura.opacity(0.24)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1
                            )
                    )
            )
    }
}

extension View {
    func animeCard() -> some View {
        modifier(AnimeCardModifier())
    }
}

struct AnimeCoverBadge: View {
    let title: String
    let source: String

    private var glyph: String {
        String(title.prefix(1)).uppercased()
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AnimeTheme.accentGradient)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.white.opacity(0.08))
                )
            VStack(spacing: 2) {
                Text(glyph)
                    .font(.system(size: 24, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                Text(source.uppercased())
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .padding(4)
        }
        .frame(width: 58, height: 80)
        .shadow(color: AnimeTheme.sakura.opacity(0.28), radius: 10, y: 4)
    }
}
