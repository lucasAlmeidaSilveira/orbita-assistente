// Gera Resources/AppIcon.icns, o ícone do app: a marca do cabeçalho (`OrbitaGlyph`, em
// Sources/OrbitaDesign/Components/Spheres.swift) sobre o céu do app, no gabarito de ícone do
// macOS: tela de 1024, corpo de 824 com cantos contínuos de 185.4 e nada fora dele.
//
//   swift Scripts/make-icon.swift                    grava Resources/AppIcon.icns
//   swift Scripts/make-icon.swift --png <arquivo>    grava também a imagem de 1024, para conferir
//
// Cores e brilhos são os dos tokens (Sources/OrbitaDesign/Tokens.swift), copiados aqui porque o
// script roda sem o pacote: mudou um deles, rode de novo. O Scripts/build-app.sh só copia o .icns.
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Cor de um token, em hexadecimal.
private func hex(_ value: UInt32) -> Color {
    Color(
        .sRGB,
        red: Double((value >> 16) & 0xFF) / 255,
        green: Double((value >> 8) & 0xFF) / 255,
        blue: Double(value & 0xFF) / 255
    )
}

private enum Palette {
    static let bg = hex(0x04070C)  // Tokens.Colors.bg
    static let surfaceRaised = hex(0x0A1017)  // Tokens.Colors.surfaceRaised
    static let borderStrong = hex(0x2A3A4C)  // Tokens.Colors.borderStrong
    static let borderSubtle = hex(0x121B25)  // Tokens.Colors.borderSubtle
    static let accent = hex(0x5FD4E6)  // Tokens.Colors.accent
    static let starDust = hex(0x6B7B8E)  // Tokens.Colors.starDust
    static let lumeGlow = Color(.sRGB, red: 1, green: 190 / 255, blue: 90 / 255)  // Tokens.Colors.lumeGlow
    static let lumeGlowFar = Color(.sRGB, red: 1, green: 170 / 255, blue: 60 / 255)  // Tokens.Colors.lumeGlowFar
    static let star = [hex(0xFFF6DC), hex(0xFFD27A), hex(0xF29B38)]  // Tokens.Spheres.star
    static let cyan = [hex(0xDFFBFF), hex(0x5FD4E6), hex(0x0E5866)]  // Tokens.Spheres.cyan
}

struct AppIcon: View {
    /// Lado da imagem em pixels. Abaixo de 64, a poeira e a borda viram ruído e ficam de fora.
    let pixels: CGFloat

    static let canvas: CGFloat = 1024
    static let side: CGFloat = 824
    static let corner: CGFloat = 185.4
    /// A marca é desenhada num gabarito de 22; aqui cada unidade vale 30.
    static let unit: CGFloat = 30
    /// Poeira do céu (`OrbitLayout.starDust`, numa prancheta de 880 × 848) levada ao corpo do
    /// ícone, sem a que cai fora do canto e a que encosta no planeta. Raio 4× o do app, para
    /// aparecer no Dock.
    static let dust: [(x: CGFloat, y: CGFloat, radius: CGFloat)] = [
        (220, 30, 0.8), (470, 70, 1.2), (700, 40, 0.8), (850, 150, 1), (160, 250, 0.8),
        (860, 560, 1), (60, 640, 1), (250, 700, 0.8), (640, 690, 1.2), (30, 420, 0.8),
        (820, 420, 0.8), (380, 160, 0.8), (560, 620, 0.8),
    ]

    private var shape: some InsettableShape { RoundedRectangle(cornerRadius: Self.corner, style: .continuous) }
    private var detailed: Bool { pixels >= 64 }

    var body: some View {
        let unit = Self.unit
        let sun = 8 * unit
        let planet = 3.2 * unit
        ZStack {
            shape.fill(LinearGradient(colors: [Palette.surfaceRaised, Palette.bg], startPoint: .top, endPoint: .bottom))
            if detailed {
                Canvas { context, size in
                    for star in Self.dust {
                        let radius = star.radius * 4
                        let center = CGPoint(x: star.x / 880 * size.width, y: star.y / 848 * size.height)
                        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                        context.fill(Path(ellipseIn: rect), with: .color(Palette.starDust))
                    }
                }
            }
            // Brilho do Lume: as duas sombras do `LumeStar`, na escala deste sol, atrás do anel.
            Circle()
                .fill(Palette.star[1])
                .frame(width: sun, height: sun)
                .shadow(color: Palette.lumeGlow.opacity(0.7), radius: 12 * sun / 48)
                .shadow(color: Palette.lumeGlowFar.opacity(0.35), radius: 30 * sun / 48)
            // A marca: anel de 20 × 9 inclinado -20°, sol de raio 4 e planeta de raio 1.6 em (19.5, 7.6).
            Ellipse()
                .stroke(Palette.accent, lineWidth: max(1.2 * unit, Self.canvas / pixels))
                .frame(width: 20 * unit, height: 9 * unit)
                .rotationEffect(.degrees(-20))
            Circle()
                .fill(RadialGradient(
                    stops: [
                        .init(color: Palette.star[0], location: 0), .init(color: Palette.star[1], location: 0.38),
                        .init(color: Palette.star[2], location: 1),
                    ],
                    center: UnitPoint(x: 0.40, y: 0.35), startRadius: 0, endRadius: sun * 0.885
                ))
                .frame(width: sun, height: sun)
            Circle()
                .fill(RadialGradient(
                    stops: [
                        .init(color: Palette.cyan[0], location: 0), .init(color: Palette.cyan[1], location: 0.45),
                        .init(color: Palette.cyan[2], location: 1),
                    ],
                    center: UnitPoint(x: 0.35, y: 0.30), startRadius: 0, endRadius: planet * 0.955
                ))
                .frame(width: planet, height: planet)
                .shadow(color: Palette.accent.opacity(0.45), radius: 8 * planet / 28)
                .offset(x: 8.5 * unit, y: -3.4 * unit)
            if detailed {
                shape.strokeBorder(
                    LinearGradient(colors: [Palette.borderStrong, Palette.borderSubtle], startPoint: .top, endPoint: .bottom),
                    lineWidth: 4
                )
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
        .frame(width: Self.canvas, height: Self.canvas)
    }
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("make-icon: \(message)\n".utf8))
    exit(1)
}

@MainActor
private func render(pixels: Int) -> CGImage {
    let renderer = ImageRenderer(content: AppIcon(pixels: CGFloat(pixels)))
    renderer.scale = CGFloat(pixels) / AppIcon.canvas
    guard let image = renderer.cgImage, image.width == pixels else { fail("o SwiftUI não desenhou o ícone de \(pixels) px") }
    return image
}

private func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fail("não consegui criar \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("não consegui gravar \(url.path)") }
}

MainActor.assumeIsolated {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let output = root.appendingPathComponent("Resources/AppIcon.icns")
    let arguments = CommandLine.arguments
    let preview = arguments.firstIndex(of: "--png").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }

    let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
    do {
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    } catch {
        fail("não consegui criar \(iconset.path): \(error.localizedDescription)")
    }
    defer { try? FileManager.default.removeItem(at: iconset) }

    // Os tamanhos que o iconutil espera: 16, 32, 128, 256 e 512 pt, em 1x e 2x.
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
            writePNG(render(pixels: points * scale), to: iconset.appendingPathComponent(name))
        }
    }
    if let preview {
        writePNG(render(pixels: Int(AppIcon.canvas)), to: URL(fileURLWithPath: preview))
    }

    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
    do {
        try iconutil.run()
    } catch {
        fail("não consegui rodar o iconutil: \(error.localizedDescription)")
    }
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else { fail("o iconutil saiu com \(iconutil.terminationStatus)") }
    print("Ícone gravado em \(output.path)")
}
