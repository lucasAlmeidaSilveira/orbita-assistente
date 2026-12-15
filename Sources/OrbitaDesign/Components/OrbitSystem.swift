import AppKit
import SwiftUI
import OrbitaCore

/// Onde fica cada astro do sistema desenhado de uma órbita, visto de lado: três anéis achatados em
/// volta da estrela. Função pura do tamanho e de quantos planetas são.
public struct OrbitSystemLayout: Equatable, Sendable {
    public struct Planet: Equatable, Sendable {
        public let center: CGPoint
        public let diameter: CGFloat
        /// Na metade de trás do anel: desenhado antes da estrela.
        public let isBehind: Bool
    }

    /// Quantos planetas cabem sem virar confusão; a conta certa está no texto do cartão.
    public static let maxPlanets = 9
    static let tilt = Angle.degrees(-12)
    static let flatness: CGFloat = 0.34
    static let radii: [CGFloat] = [0.19, 0.31, 0.43]
    /// O anel de cada planeta, na ordem de criação: os primeiros já ocupam os três.
    static let slots = [1, 0, 2, 2, 1, 0, 2, 1, 0]

    public let size: CGSize
    public init(size: CGSize) { self.size = size }

    public var center: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }

    /// O anel `index` deitado, com a origem no centro: quem desenha gira por `tilt`.
    public func ring(_ index: Int) -> CGRect {
        // O mais largo cabe também na altura.
        let widest = min(size.width, size.height * 2.1)
        let half = CGSize(width: widest * Self.radii[index], height: widest * Self.radii[index] * Self.flatness)
        return CGRect(x: -half.width, y: -half.height, width: half.width * 2, height: half.height * 2)
    }

    public func planets(_ count: Int) -> [Planet] {
        (0..<min(max(count, 0), Self.maxPlanets)).map { index in
            // O ângulo áureo espalha sem repetir direção, com qualquer quantidade.
            let angle = Double(index) * 2.399963 + 0.5
            let ring = ring(Self.slots[index])
            let flat = CGPoint(x: cos(angle) * ring.width / 2, y: sin(angle) * ring.height / 2)
            let turn = Self.tilt.radians
            return Planet(
                center: CGPoint(
                    x: center.x + flat.x * cos(turn) - flat.y * sin(turn), y: center.y + flat.x * sin(turn) + flat.y * cos(turn)
                ),
                // Na frente, um pouco maior; atrás, um pouco menor.
                diameter: Tokens.Size.orbitPlanet * (1 + 0.22 * sin(angle)), isBehind: sin(angle) < 0
            )
        }
    }
}

/// O sistema de uma órbita: a estrela na cor e com o símbolo dela, e um planeta por agente, na cor
/// da ficha de cada um. Parado: é um desenho só, refeito quando a equipe muda.
public struct OrbitSystem: View {
    private let color: PlanetColor
    private let symbol: OrbitSymbol
    private let planets: [PlanetColor]

    public init(color: PlanetColor, symbol: OrbitSymbol, planets: [PlanetColor]) {
        self.color = color
        self.symbol = symbol
        self.planets = planets
    }

    public var body: some View {
        Canvas { context, size in
            let layout = OrbitSystemLayout(size: size)
            let placed = layout.planets(planets.count)
            rings(context, layout, behind: true)
            for (index, planet) in placed.enumerated() where planet.isBehind {
                Self.sphere(context, at: planet.center, diameter: planet.diameter, colors: planets[index].sphereColors)
            }
            Self.sphere(context, at: layout.center, diameter: Tokens.Size.orbitStar, colors: color.sphereColors, glow: color.tint)
            if let glyph = context.resolveSymbol(id: 0) { context.draw(glyph, at: layout.center) }
            rings(context, layout, behind: false)
            for (index, planet) in placed.enumerated() where !planet.isBehind {
                Self.sphere(context, at: planet.center, diameter: planet.diameter, colors: planets[index].sphereColors)
            }
        } symbols: {
            OrbitGlyph(symbol: symbol, star: Tokens.Size.orbitStar).tag(0)
        }
        .background {
            EllipticalGradient(
                colors: [color.tint.opacity(Tokens.Opacity.orbitGlow), color.tint.opacity(0)], center: .center,
                startRadiusFraction: 0, endRadiusFraction: Tokens.Glow.orbitHalo
            )
        }
        .accessibilityHidden(true)
    }

    /// Metade de cada anel: a de trás passa por baixo da estrela; a da frente, por cima.
    private func rings(_ context: GraphicsContext, _ layout: OrbitSystemLayout, behind: Bool) {
        var tilted = context
        tilted.translateBy(x: layout.center.x, y: layout.center.y)
        tilted.rotate(by: OrbitSystemLayout.tilt)
        let half = CGRect(x: -layout.size.width, y: behind ? -layout.size.height : 0, width: layout.size.width * 2, height: layout.size.height)
        tilted.clip(to: Path(half))
        for index in OrbitSystemLayout.radii.indices {
            tilted.stroke(
                Path(ellipseIn: layout.ring(index)), with: .color(color.tint.opacity(Tokens.Opacity.orbitRing)), lineWidth: Tokens.Stroke.hairline
            )
        }
    }

    static func sphere(_ context: GraphicsContext, at center: CGPoint, diameter: CGFloat, colors: [Color], glow: Color? = nil) {
        let rect = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        var context = context
        if let glow { context.addFilter(.shadow(color: glow.opacity(Tokens.Glow.lumeSmall.opacity), radius: Tokens.Glow.lumeNear.radius)) }
        context.fill(Path(ellipseIn: rect), with: .radialGradient(
            Gradient(stops: [.init(color: colors[0], location: 0), .init(color: colors[1], location: 0.45), .init(color: colors[2], location: 1)]),
            center: CGPoint(x: rect.minX + diameter * 0.35, y: rect.minY + diameter * 0.30), startRadius: 0, endRadius: diameter * 0.955
        ))
    }
}

/// O símbolo da órbita, escuro sobre a estrela.
private struct OrbitGlyph: View {
    let symbol: OrbitSymbol
    let star: CGFloat

    var body: some View {
        Image(systemName: symbol.systemName)
            .font(Tokens.Fonts.orbitSymbol(star: star))
            .foregroundStyle(Tokens.Colors.onAccent)
    }
}

/// A órbita em miniatura, para o seletor e os menus: a estrela dela com o símbolo e um anel.
public struct OrbitEmblem: View {
    private let color: PlanetColor
    private let symbol: OrbitSymbol
    private let size: CGFloat

    public init(color: PlanetColor, symbol: OrbitSymbol, size: CGFloat = Tokens.Size.orbitEmblem) {
        self.color = color
        self.symbol = symbol
        self.size = size
    }

    /// Quanto do emblema a estrela ocupa: o anel passa por fora dela.
    private static var starRatio: CGFloat { 0.72 }

    public var body: some View {
        let star = size * Self.starRatio
        Canvas { context, canvas in
            let center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            ring(context, center: center, canvas: canvas, behind: true)
            OrbitSystem.sphere(context, at: center, diameter: star, colors: color.sphereColors)
            if let glyph = context.resolveSymbol(id: 0) { context.draw(glyph, at: center) }
            ring(context, center: center, canvas: canvas, behind: false)
        } symbols: {
            OrbitGlyph(symbol: symbol, star: star).tag(0)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func ring(_ context: GraphicsContext, center: CGPoint, canvas: CGSize, behind: Bool) {
        var tilted = context
        tilted.translateBy(x: center.x, y: center.y)
        tilted.rotate(by: OrbitSystemLayout.tilt * 2)
        let width = canvas.width - Tokens.Stroke.beam
        let ring = CGRect(x: -width / 2, y: -width * 0.17, width: width, height: width * 0.34)
        // A metade da frente só aparece dos lados da estrela: por cima, riscaria o símbolo.
        let edge = canvas.width * Self.starRatio / 2
        if behind {
            tilted.clip(to: Path(CGRect(x: -canvas.width, y: -canvas.height, width: canvas.width * 2, height: canvas.height)))
        } else {
            var sides = Path(CGRect(x: -canvas.width, y: 0, width: canvas.width - edge * 0.8, height: canvas.height))
            sides.addRect(CGRect(x: edge * 0.8, y: 0, width: canvas.width, height: canvas.height))
            tilted.clip(to: sides)
        }
        tilted.stroke(Path(ellipseIn: ring), with: .color(color.tint), lineWidth: Tokens.Stroke.menuBarCorona)
    }
}

#if DEBUG
struct OrbitSystem_Previews: PreviewProvider {
    static var previews: some View {
        VStack(spacing: Tokens.Space.s24) {
            HStack {
                OrbitSystem(color: .cyan, symbol: .work, planets: [.amber, .violet, .cyan, .green])
                OrbitSystem(color: .violet, symbol: .home, planets: [.green])
                OrbitSystem(color: .amber, symbol: .study, planets: [])
            }
            .frame(height: Tokens.Size.orbitMiniature)
            HStack { ForEach(OrbitSymbol.allCases, id: \.self) { OrbitEmblem(color: .green, symbol: $0) } }
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.orbitColumn)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Órbitas · sistemas e emblemas")
    }
}
#endif
