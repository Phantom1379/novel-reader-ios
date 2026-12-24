import SwiftUI

enum AnimeTheme {
    // Core palette: midnight ink, slate-indigo surfaces, sakura & violet accents
    static let canvasTop = Color(red: 0.055, green: 0.063, blue: 0.110)     // #0E101C
    static let canvasBottom = Color(red: 0.090, green: 0.082, blue: 0.165)  // #17152A
    static let surface = Color(red: 0.118, green: 0.133, blue: 0.212)       // #1E2236
    static let surfaceElevated = Color(red: 0.165, green: 0.180, blue: 0.285)

    static let sakura = Color(red: 1.00, green: 0.42, blue: 0.62)           // #FF6B9E
    static let violet = Color(red: 0.56, green: 0.38, blue: 0.98)           // #8F61FA
    static let cyanGlow = Color(red: 0.36, green: 0.84, blue: 0.98)         // #5CD6FA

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
}

struct AnimeBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        ZStack {
            AnimeTheme.backgroundGradient.ignoresSafeArea()
            RadialGradient(
                colors: [AnimeTheme.violet.opacity(0.20), .clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 340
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
                    .fill(AnimeTheme.surface.opacity(0.88))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.14), AnimeTheme.sakura.opacity(0.22)],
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
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
            .padding(4)
        }
        .frame(width: 58, height: 80)
        .shadow(color: AnimeTheme.sakura.opacity(0.28), radius: 10, y: 4)
    }
}
