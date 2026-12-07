import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Rotas de API: textos da tela")
struct ApiPresentationTests {
    @Test("A linha da API nos Ajustes e o chip dela na ficha")
    func details() {
        let service = ApiService(name: "painel", url: "https://painel.exemplo.com/api", hasKey: true, notes: "POST /tasks cria.")
        #expect(CompanyPresentation.apiDetail(service) == "chave no Keychain · com notas")
        #expect(CompanyPresentation.apiDetail(ApiService(name: "x", url: "https://x.com")) == "sem chave guardada · sem notas")
        #expect(CompanyPresentation.apiDetail(ApiService(name: "x", url: "https://x.com", keyHeader: "")) == "sem chave · sem notas")
        #expect(CompanyPresentation.apiHost(service) == "painel.exemplo.com/api")
        #expect(CompanyPresentation.apiUsers([]) == "Nenhum agente chama ainda.")
        #expect(CompanyPresentation.apiUsers(["Io", "Saturno"]) == "Chamada por Io, Saturno.")
    }
}
