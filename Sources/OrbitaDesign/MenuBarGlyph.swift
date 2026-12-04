import AppKit

/// O ícone do Órbita na barra de menus, como imagem de modelo: uma cor só, que o sistema pinta
/// conforme a barra. Sem leitura do Claude Code, a estrela do Lume (o disco e a coroa fina em
/// volta); com leitura (fase 7), o disco menor e o anel de uso no lugar da coroa, enchendo do
/// topo no sentido horário. O anel só muda quando a leitura muda: nada roda entre uma e outra.
public enum MenuBarGlyph {
    /// A estrela de sempre: desconectado, carregando ou com o Helper fora do ar.
    public static let star: NSImage = template { center, side in
        NSColor.black.setFill()
        disc(center, side * Tokens.Size.menuBarDiscRatio).fill()
        NSColor.black.withAlphaComponent(Tokens.Opacity.menuBarCorona).setStroke()
        let corona = disc(center, side * Tokens.Size.menuBarCoronaRatio)
        corona.lineWidth = Tokens.Stroke.menuBarCorona
        corona.stroke()
    }

    /// O anel com `fraction` (de 0 a 1) aceso sobre o trilho fraco.
    public static func ring(_ fraction: Double) -> NSImage {
        let fraction = min(max(fraction, 0), 1)
        return template { center, side in
            NSColor.black.setFill()
            disc(center, side * Tokens.Size.menuBarRingDiscRatio).fill()
            let radius = side * Tokens.Size.menuBarRingRatio
            let track = disc(center, radius)
            track.lineWidth = Tokens.Stroke.menuBarRing
            NSColor.black.withAlphaComponent(Tokens.Opacity.menuBarRingTrack).setStroke()
            track.stroke()
            guard fraction > 0 else { return }
            let arc = NSBezierPath()
            // Sem inverter o eixo, 90° é o topo; decrescer o ângulo anda no sentido horário.
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
            arc.lineWidth = Tokens.Stroke.menuBarRing
            arc.lineCapStyle = .round
            NSColor.black.setStroke()
            arc.stroke()
        }
    }

    private static func template(_ draw: @escaping @Sendable (CGPoint, CGFloat) -> Void) -> NSImage {
        let side = Tokens.Size.menuBarIcon
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            draw(CGPoint(x: rect.midX, y: rect.midY), side)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func disc(_ center: CGPoint, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}
