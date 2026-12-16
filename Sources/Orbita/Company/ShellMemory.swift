import Foundation
import Observation
import OrbitaCore

/// Onde a janela está numa órbita e o que ficou por enviar ou por salvar nela. Trocar de órbita
/// troca a casca inteira; isto fica, e voltar encontra tudo no lugar.
@Observable
@MainActor
final class ShellMemory {
    enum DraftKey: Hashable {
        case lume
        case agent(AgentID)
        case conversation(UUID)
    }

    var route: CompanyRoute
    /// O que está escrito e não enviado em cada conversa, e as imagens e os arquivos anexados.
    var messageDrafts: [DraftKey: String] = [:]
    var attachmentDrafts: [DraftKey: DraftAttachments] = [:]
    /// As fichas em edição.
    var fichas: [AgentID: FichaDraft] = [:]
    var manualDraft: String?

    init(route: CompanyRoute = .lume) { self.route = route }
}
