import AppKit
import SwiftUI

/// Um desenho em SVG no meio de uma fala: a arte sobre um fundo que a deixa aparecer e, embaixo, o
/// "Copiar o SVG". O clique abre grande. O que o WebKit não desenha aparece como código.
struct MessageDrawing: View {
    private let drawing: SVGDrawing
    @State private var picture: SVGPicture?
    @State private var failed = false
    @State private var isOpen = false

    init(_ drawing: SVGDrawing) { self.drawing = drawing }

    private static let limit = CGSize(width: 480, height: 320)
    private static let smallest: CGFloat = 160

    private var name: String { drawing.title.map { "Desenho: \($0)" } ?? "Desenho" }

    var body: some View {
        if failed {
            Text(drawing.source)
                .font(Tokens.Fonts.mono12)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            // O lugar do desenho já nasce com o tamanho dele: a conversa não pula quando ele chega.
            let size = drawing.fitted(in: Self.limit, smallest: Self.smallest)
            VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                Button { isOpen = true } label: {
                    DrawingPlate(picture: picture, size: size)
                }
                .buttonStyle(.plain)
                .disabled(picture == nil)
                .orbitaTip("Abrir o desenho")
                .accessibilityLabel(picture == nil ? "\(name), carregando" : "\(name). Abrir")
                CopySVGButton(drawing: drawing)
            }
            .task(id: drawing) {
                picture = await SVGRenderer.shared.picture(of: drawing, size: size)
                failed = picture == nil && !Task.isCancelled
            }
            .sheet(isPresented: $isOpen) { DrawingViewer(drawing: drawing, name: name, small: picture) }
        }
    }
}

/// A arte sobre o fundo: branco, ou escuro quando a arte é clara.
private struct DrawingPlate: View {
    let picture: SVGPicture?
    let size: CGSize

    var body: some View {
        Group {
            if let picture {
                Image(nsImage: picture.image).resizable().interpolation(.high)
            } else {
                Color.clear.overlay {
                    Text("desenho…").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
                }
            }
        }
        .aspectRatio(size, contentMode: .fit)
        .frame(maxWidth: size.width, maxHeight: size.height)
        .padding(Tokens.Space.s16)
        .background(background, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
    }

    private var background: Color {
        guard let picture, !picture.isLight else { return Tokens.Colors.surfaceRaised }
        return .white
    }
}

private struct CopySVGButton: View {
    let drawing: SVGDrawing
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(drawing.source, forType: .string)
            copied = true
        } label: {
            Label(copied ? "SVG copiado" : "Copiar o SVG", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: copied) {
            guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            copied = false
        }
    }
}

/// O desenho grande, numa folha por cima da janela, refeito no tamanho dela. Esc fecha.
private struct DrawingViewer: View {
    let drawing: SVGDrawing
    let name: String
    let small: SVGPicture?
    @State private var large: SVGPicture?
    @Environment(\.dismiss) private var dismiss

    private static let limit = CGSize(width: 960, height: 640)

    var body: some View {
        let size = drawing.fitted(in: Self.limit, smallest: Self.limit.width)
        VStack(spacing: Tokens.Space.s12) {
            DrawingPlate(picture: large ?? small, size: size)
                .frame(width: size.width + 2 * Tokens.Space.s16, height: size.height + 2 * Tokens.Space.s16)
                .accessibilityElement()
                .accessibilityLabel(name)
            HStack {
                CopySVGButton(drawing: drawing)
                Spacer()
                Button("Fechar") { dismiss() }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                    .keyboardShortcut(.cancelAction)
            }
            .frame(minWidth: 280)
        }
        .padding(Tokens.Space.s16)
        .background(Tokens.Colors.bg)
        .task { large = await SVGRenderer.shared.picture(of: drawing, size: size) }
    }
}
