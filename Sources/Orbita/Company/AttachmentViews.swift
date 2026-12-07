import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OrbitaCore
import OrbitaDesign

/// Um arquivo `.md` anexado no campo, antes de enviar: já lido e conferido (`MessageFile.read`).
struct DraftFile: Identifiable, Equatable {
    let id = UUID()
    let file: MessageFile
}

/// O que está anexado no campo e ainda não foi enviado: até `OrbitaImage.perMessage` imagens e
/// `OrbitaFile.perMessage` arquivos `.md`.
struct DraftAttachments: Equatable {
    var images: [DraftImage] = []
    var files: [DraftFile] = []

    var isEmpty: Bool { images.isEmpty && files.isEmpty }
    /// Ainda cabe alguma coisa.
    var hasRoom: Bool { images.count < OrbitaImage.perMessage || files.count < OrbitaFile.perMessage }

    /// Tira o que foi enviado e deixa o que entrou no campo enquanto a mensagem ia.
    mutating func remove(_ sent: DraftAttachments) {
        images.removeAll { sent.images.contains($0) }
        files.removeAll { sent.files.contains($0) }
    }

    /// Os tipos que o campo aceita ao colar e ao arrastar.
    static let pasteTypes: [UTType] = [.image, .fileURL]

    /// O que foi colado, arrastado ou escolhido: as imagens ainda por reduzir, os arquivos já lidos e
    /// por que algo ficou de fora.
    struct Picked {
        var images: [Data] = []
        var files: [MessageFile] = []
        var problems: [String] = []
    }

    /// Lê os arquivos: imagem vai para reduzir, `.md` é lido e conferido, e o resto fica de fora com o motivo.
    static func pick(_ urls: [URL]) -> Picked {
        var picked = Picked()
        for url in urls {
            let name = url.lastPathComponent
            if OrbitaFile.accepts(name) {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                do {
                    guard size <= OrbitaFile.maxSourceBytes else { throw FileProblem.tooLarge }
                    picked.files.append(try MessageFile.read(name: name, data: Data(contentsOf: url)))
                } catch let problem as FileProblem {
                    picked.problems.append("\(name): \(problem.text)")
                } catch {
                    picked.problems.append("\(name): o arquivo não pôde ser lido.")
                }
            } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                if let data = try? Data(contentsOf: url, options: .mappedIfSafe) { picked.images.append(data) }
            } else {
                picked.problems.append("\(name): só entram imagens e arquivos .md.")
            }
        }
        return picked
    }

    /// O que foi colado ou arrastado: arquivos (imagem ou `.md`) e imagens soltas. No ator principal,
    /// onde a colagem e o arrasto entregam os itens (`NSItemProvider` não é `Sendable`).
    @MainActor
    static func load(_ providers: [NSItemProvider]) async -> Picked {
        var urls: [URL] = []
        var images: [Data] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let url = await fileURL(from: provider) { urls.append(url) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                      let data = await DraftImage.imageData(from: provider) {
                images.append(data)
            }
        }
        var picked = pick(urls)
        picked.images += images
        return picked
    }

    @MainActor
    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    /// O painel do macOS para escolher imagens e arquivos `.md`. `nil`: o usuário cancelou.
    @MainActor
    static func choose() -> Picked? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image] + OrbitaFile.extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Escolha até \(OrbitaImage.perMessage) imagens e \(OrbitaFile.perMessage) arquivos .md"
        panel.prompt = "Anexar"
        guard panel.runModal() == .OK else { return nil }
        return pick(panel.urls)
    }
}

/// O que está anexado no campo: as miniaturas das imagens e os arquivos, cada um com o ✕ que tira.
struct DraftAttachmentsStrip: View {
    @Binding var attachments: DraftAttachments

    var body: some View {
        FlowLayout(spacing: Tokens.Space.s8) {
            ForEach(attachments.images) { image in
                Image(nsImage: image.thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: Self.side, height: Self.side)
                    .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                    .overlay(alignment: .topTrailing) {
                        removeButton("Tirar a imagem") { attachments.images.removeAll { $0.id == image.id } }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Imagem anexada")
            }
            ForEach(attachments.files) { draft in
                FileChip(file: draft.file)
                    .frame(height: Self.side)
                    .overlay(alignment: .topTrailing) {
                        removeButton("Tirar o arquivo") { attachments.files.removeAll { $0.id == draft.id } }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Arquivo anexado: \(draft.file.name)")
            }
        }
        .padding(.top, Tokens.Space.s10)
        .padding(.trailing, Tokens.Space.s8)
    }

    private func removeButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(Tokens.Fonts.caption.weight(.semibold))
                .foregroundStyle(Tokens.Colors.textPrimary)
                .frame(width: 18, height: 18)
                .background(Tokens.Colors.surfaceRaised, in: Circle())
                .overlay(Circle().strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
        }
        .buttonStyle(.plain)
        .offset(x: 6, y: -6)
        .orbitaTip(label)
        .accessibilityLabel(label)
    }

    static let side: CGFloat = 56
}

/// Um arquivo como etiqueta: o ícone, o nome e o tamanho.
private struct FileChip: View {
    let file: MessageFile

    var body: some View {
        HStack(spacing: Tokens.Space.s8) {
            Image(systemName: "doc.text")
                .font(Tokens.Fonts.iconBar)
                .foregroundStyle(Tokens.Colors.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .font(Tokens.Fonts.captionMedium)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Self.size(of: file))
                    .font(Tokens.Fonts.mono11)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
        }
        .padding(.horizontal, Tokens.Space.s10)
        .padding(.vertical, Tokens.Space.s8)
        .frame(maxWidth: Self.maxWidth, alignment: .leading)
        .background(Tokens.Colors.promptBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
    }

    static let maxWidth: CGFloat = 240

    /// "Markdown · 1.234 caracteres".
    static func size(of file: MessageFile) -> String {
        let count = file.text.count
        return "Markdown · \(count.formatted(.number.locale(Locale(identifier: "pt_BR")))) \(count == 1 ? "caractere" : "caracteres")"
    }
}

/// Os arquivos de uma mensagem na conversa. O texto vem com a mensagem; o clique abre o arquivo.
struct MessageFiles: View {
    let files: [MessageFile]
    @State private var opened: OpenedFile?

    var body: some View {
        FlowLayout(spacing: Tokens.Space.s8) {
            ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                Button { opened = OpenedFile(file: file) } label: { FileChip(file: file) }
                    .buttonStyle(.plain)
                    .orbitaTip("Abrir o arquivo")
                    .accessibilityLabel("Arquivo \(file.name). Abrir")
            }
        }
        .sheet(item: $opened) { opened in FileViewer(file: opened.file) }
    }

    struct OpenedFile: Identifiable {
        let id = UUID()
        let file: MessageFile
    }
}

/// O texto do arquivo, numa folha por cima da janela, no editor de prompt só para ler: seleção e
/// busca vêm do sistema. Esc fecha.
private struct FileViewer: View {
    let file: MessageFile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HStack(spacing: Tokens.Space.s8) {
                Image(systemName: "doc.text").foregroundStyle(Tokens.Colors.accent).accessibilityHidden(true)
                Text(file.name)
                    .font(Tokens.Fonts.bodySemibold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(FileChip.size(of: file))
                    .font(Tokens.Fonts.mono11)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            PromptEditor(text: .constant(file.text), isEditable: false, label: "Texto de \(file.name)")
                .frame(width: 720, height: 520)
            HStack {
                Button("Copiar o texto") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(file.text, forType: .string)
                }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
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
