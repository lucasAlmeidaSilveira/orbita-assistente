import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OrbitaCore
import OrbitaDesign

/// Uma imagem anexada no campo, antes de enviar: já no formato do Órbita (`ImageNormalizer`), que é
/// o que vai ao Helper.
struct DraftImage: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let thumbnail: NSImage

    static func == (lhs: DraftImage, rhs: DraftImage) -> Bool { lhs.id == rhs.id }

    /// Reduz as imagens fora da tela. O que não abre como imagem fica de fora e volta no motivo.
    static func make(from sources: [Data]) async -> (images: [DraftImage], problem: String?) {
        let results = await Task.detached(priority: .userInitiated) {
            sources.map { data -> Result<NormalizedImage, ImageProblem> in
                do { return .success(try ImageNormalizer.normalize(data)) } catch let problem as ImageProblem {
                    return .failure(problem)
                } catch { return .failure(.unreadable) }
            }
        }.value
        var images: [DraftImage] = []
        var problem: String?
        for result in results {
            switch result {
            case .success(let normalized):
                if let thumbnail = NSImage(data: normalized.data) { images.append(DraftImage(data: normalized.data, thumbnail: thumbnail)) }
            case .failure(let failure):
                problem = failure.text
            }
        }
        return (images, problem)
    }

    /// Os bytes da imagem colada ou arrastada (não de um arquivo). No ator principal, onde a colagem
    /// e o arrasto entregam os itens (`NSItemProvider` não é `Sendable`).
    @MainActor
    static func imageData(from provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}

/// As imagens de uma mensagem na conversa. Os bytes vêm do Helper, pelo `CompanyModel`; o clique
/// abre a imagem grande.
struct MessageImages: View {
    let ids: [UUID]
    let model: CompanyModel
    @State private var opened: OpenedImage?

    var body: some View {
        FlowLayout(spacing: Tokens.Space.s8) {
            ForEach(ids, id: \.self) { id in
                MessageImageThumbnail(id: id, model: model) { image in opened = OpenedImage(image: image) }
            }
        }
        .sheet(item: $opened) { opened in ImageViewer(image: opened.image) }
    }

    struct OpenedImage: Identifiable {
        let id = UUID()
        let image: NSImage
    }
}

private struct MessageImageThumbnail: View {
    let id: UUID
    let model: CompanyModel
    let open: (NSImage) -> Void
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                let size = Self.fitted(image.size)
                Button { open(image) } label: {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
                        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                }
                .buttonStyle(.plain)
                .orbitaTip("Abrir a imagem")
                .accessibilityLabel("Imagem. Abrir")
            } else {
                RoundedRectangle(cornerRadius: Tokens.Radius.control)
                    .fill(Tokens.Colors.surfaceRaised)
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                    .overlay {
                        Text(failed ? "imagem apagada" : "imagem…")
                            .font(Tokens.Fonts.mono11)
                            .foregroundStyle(Tokens.Colors.textMuted)
                    }
                    .frame(width: 120, height: 80)
                    .accessibilityLabel(failed ? "Imagem que não existe mais" : "Imagem carregando")
            }
        }
        .task(id: id) {
            image = await model.image(id)
            failed = image == nil
        }
    }

    static let maxWidth: CGFloat = 240
    static let maxHeight: CGFloat = 180

    /// O tamanho da miniatura: a imagem inteira, sem passar de `maxWidth` × `maxHeight` nem crescer.
    static func fitted(_ size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: maxWidth, height: maxHeight) }
        let scale = min(1, maxWidth / size.width, maxHeight / size.height)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}

/// A imagem grande, numa folha por cima da janela. Esc fecha.
private struct ImageViewer: View {
    let image: NSImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: Tokens.Space.s12) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: min(image.size.width, 960), maxHeight: min(image.size.height, 720))
                .accessibilityLabel("Imagem")
            HStack {
                Spacer()
                Button("Fechar") { dismiss() }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Tokens.Space.s16)
        .background(Tokens.Colors.bg)
    }
}

struct ImageViews_Previews: PreviewProvider {
    private struct Strip: View {
        @State var attachments: DraftAttachments = {
            let data = DemoCompany.fichaPrint()
            let images = NSImage(data: data).map { thumbnail in
                [DraftImage(data: data, thumbnail: thumbnail), DraftImage(data: data, thumbnail: thumbnail)]
            } ?? []
            return DraftAttachments(images: images, files: [DraftFile(file: DemoCompany.planningFile)])
        }()

        var body: some View {
            DraftAttachmentsStrip(attachments: $attachments)
                .padding(Tokens.Space.s24)
                .frame(width: 480)
                .background(Tokens.Colors.bg)
        }
    }

    static var previews: some View {
        Strip()
        // A conversa com a Titã traz o "print" anexado; abra-a na demonstração para ver a fala com a imagem.
        let model = CompanyModel(client: DemoCompanyClient())
        MessageImages(ids: [UUID()], model: model)
            .padding(Tokens.Space.s24)
            .background(Tokens.Colors.bg)
            .task { model.start() }
    }
}
