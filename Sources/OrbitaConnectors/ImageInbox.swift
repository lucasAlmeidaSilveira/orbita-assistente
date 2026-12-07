import Foundation
import os
import OrbitaCore

/// As fotos das mensagens que passaram no filtro de escuta: baixa pelo bridge, reduz para o formato
/// do Órbita (`ImageNormalizer`) e apaga o arquivo baixado. O original só existe em disco durante
/// isso, numa pasta que só o usuário lê; o que fica é a imagem reduzida, sem metadados, que a
/// empresa grava junto com a mensagem.
public actor ImageInbox {
    public nonisolated let directory: URL

    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "imagem")

    public init(directory: URL = ImageInbox.defaultDirectory) {
        self.directory = directory
    }

    /// `~/Library/Application Support/Orbita/whatsapp-images`
    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Orbita", isDirectory: true)
            .appendingPathComponent("whatsapp-images", isDirectory: true)
    }

    /// Apaga o que sobrou de um download interrompido (o Helper caiu no meio).
    public func sweep() {
        let leftovers = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in leftovers { try? FileManager.default.removeItem(at: file) }
    }

    /// A foto da mensagem, reduzida, ou `nil` se não deu: o bridge não tem mais a imagem, ela é
    /// grande demais, não abre como imagem.
    public func image(chat: ContactID, id: String, using client: BridgeClient) async -> NormalizedImage? {
        let path: String
        do {
            path = try await client.image(chat: chat, id: id, directory: directory.path)
        } catch {
            // Nunca o conteúdo nem a conversa: só o tipo do erro.
            Self.log.info("Imagem não baixada: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        // O bridge grava dentro da pasta combinada. O que vier de outro lugar não é lido nem apagado.
        guard file.deletingLastPathComponent().path == directory.resolvingSymlinksInPath().path else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            // Fora do actor: reduzir uma foto grande leva dezenas de milissegundos.
            return try await Task.detached(priority: .utility) {
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                return try ImageNormalizer.normalize(data)
            }.value
        } catch {
            Self.log.info("Imagem não aberta: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }
}
