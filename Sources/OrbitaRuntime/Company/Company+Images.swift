import Foundation
import OrbitaCore
import OrbitaProviders

/// As imagens das mensagens: as que o usuário anexa e as fotos do WhatsApp das conversas escutadas.
/// Ficam em arquivos (`ImageStore`), no formato do Órbita, e a mensagem cita cada uma pelo id. No
/// turno, as mais recentes das mensagens que ele mostra vão ao modelo depois do texto, cada uma com
/// a legenda escrita em código; a do WhatsApp vai como dado não confiável.
extension Company {
    /// Reduz e grava as imagens que o usuário anexou. Elas ficam em trânsito até a mensagem que as
    /// cita ser gravada (`settle`); se algo falha antes, quem chamou as descarta.
    func saveUserImages(_ uploads: [Data]) async throws -> [UUID] {
        let normalized = try await Self.normalize(uploads)
        var saved: [UUID] = []
        do {
            for image in normalized { saved.append(try database.images.save(image)) }
        } catch {
            database.images.discard(saved)
            throw error
        }
        return saved
    }

    /// Fora do actor: reduzir uma foto grande leva dezenas de milissegundos.
    static func normalize(_ uploads: [Data]) async throws -> [NormalizedImage] {
        try await Task.detached(priority: .userInitiated) {
            try uploads.map { try ImageNormalizer.normalize($0) }
        }.value
    }

    /// As imagens do turno como vão ao modelo. A que saiu do disco no meio-tempo (retenção, "Nunca
    /// ler") fica de fora: a referência continua no texto, sem a imagem.
    func promptImages(_ images: [TurnAssembler.TurnImage]) -> [PromptImage] {
        images.compactMap { image in
            database.images.data(image.id).map { PromptImage(caption: image.caption, data: $0) }
        }
    }

    /// A imagem que a tela pediu, pelo id.
    func imageResponse(_ id: UUID) -> CompanyResponse {
        guard let data = database.images.data(id) else { return .failure(message: "Essa imagem não existe mais.") }
        return .image(data)
    }

    /// Apaga as imagens que nenhuma mensagem cita mais. Roda depois de cada limpeza de mensagens.
    func sweepImages() async {
        do {
            try await database.images.sweep()
        } catch {
            Self.log.error("Imagens não puderam ser conferidas: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
