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

    /// Os tipos que o campo aceita ao arrastar.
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

    /// O que um ⌘V no campo anexa, em vez de colar como texto: os arquivos copiados no Finder (imagem
    /// ou `.md`; o resto fica de fora com o motivo, como no arrasto) ou a imagem copiada (captura de
    /// tela, Pré-Visualização, "Copiar imagem" do navegador). `nil`: o campo cola como sempre. Imagem
    /// que vem com texto (células de uma planilha, um trecho do Pages) cola como texto, a não ser que o
    /// texto seja só um endereço web, o da própria imagem.
    static func pasted(from pasteboard: NSPasteboard) -> Picked? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return pick(urls) }
        // O TIFF, sem compressão, só quando não vem outro formato.
        let imageTypes = (pasteboard.types ?? []).filter { UTType($0.rawValue)?.conforms(to: .image) == true }
        guard let type = imageTypes.first(where: { $0 != .tiff }) ?? imageTypes.first,
              let data = pasteboard.data(forType: type) else { return nil }
        let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard text.isEmpty || isWebAddress(text) else { return nil }
        return Picked(images: [data])
    }

    private static func isWebAddress(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace), let scheme = URL(string: text)?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// O que foi arrastado: arquivos (imagem ou `.md`) e imagens soltas. No ator principal,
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

/// O ⌘V que anexa no campo da conversa. O `TextField` do SwiftUI entrega a colagem ao editor de
/// texto dele, que só lê texto: com uma imagem copiada, o Colar nem acende, e um `onPasteCommand` no
/// campo não chega a ser chamado com ele em foco. Por isso um monitor de teclas do app vê o ⌘V antes:
/// com o campo de uma conversa em foco na janela da tecla e algo para anexar
/// (`DraftAttachments.pasted`), anexa ali e a tecla para; texto segue para o campo como sempre. O
/// Colar do menu Editar e o do botão direito continuam só com texto.
@MainActor
enum AttachmentPaste {
    /// De onde o ⌘V lê. A captura de tela (`--colar`) põe a imagem numa área de transferência só
    /// dela, para não mexer na do usuário.
    static var pasteboard = NSPasteboard.general
    private static let targets = NSHashTable<Target>.weakObjects()
    private static var monitor: Any?

    /// Um campo que aceita a colagem: a vista dá a janela dele, e o campo diz se está em foco.
    @MainActor
    final class Target {
        let view = Anchor()
        var isActive = false
        var attach: (DraftAttachments.Picked) -> Void = { _ in }
    }

    /// Fica atrás do campo só para saber a janela: não desenha nem recebe clique.
    final class Anchor: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// Um monitor só, para todos os campos, enquanto houver algum.
    static func register(_ target: Target) {
        targets.add(target)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let isConsumed = MainActor.assumeIsolated { handle(event) }
            return isConsumed ? nil : event
        }
    }

    static func unregister(_ target: Target) {
        targets.remove(target)
        guard targets.allObjects.isEmpty, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    /// Anexa no campo em foco o que o ⌘V trouxe. `false`: não é ⌘V, nenhum campo de conversa está
    /// em foco na janela da tecla, ou é texto; a tecla segue o caminho de sempre.
    static func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !event.isARepeat,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "v",
              let window = event.window,
              let target = targets.allObjects.first(where: { $0.isActive && $0.view.window === window }),
              let picked = DraftAttachments.pasted(from: pasteboard) else { return false }
        target.attach(picked)
        return true
    }
}

/// Liga um campo ao ⌘V que anexa (`AttachmentPaste`). Vai atrás do campo, na mesma janela.
struct AttachmentPasteTarget: NSViewRepresentable {
    var isActive: Bool
    var attach: (DraftAttachments.Picked) -> Void

    func makeCoordinator() -> AttachmentPaste.Target { AttachmentPaste.Target() }

    func makeNSView(context: Context) -> AttachmentPaste.Anchor {
        AttachmentPaste.register(context.coordinator)
        return context.coordinator.view
    }

    func updateNSView(_ view: AttachmentPaste.Anchor, context: Context) {
        context.coordinator.isActive = isActive
        context.coordinator.attach = attach
    }

    static func dismantleNSView(_ view: AttachmentPaste.Anchor, coordinator: AttachmentPaste.Target) {
        AttachmentPaste.unregister(coordinator)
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
