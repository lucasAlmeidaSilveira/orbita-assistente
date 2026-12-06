import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Rotas de API: textos da tela")
struct ApiPresentationTests {
    @Test("As rotas escritas uma por linha: método, caminho e, depois do traço, para que serve; volta igual ao texto")
    func routesText() throws {
        let text = """
            GET /api/tasks — Lista as tasks
              patch /api/tasks/{id} - Muda o estado

            DELETE /api/tasks/{id}
            """
        let routes = try CompanyPresentation.apiRoutes(from: text).get()
        #expect(routes == [
            ApiRoute(method: .get, path: "/api/tasks", summary: "Lista as tasks"),
            ApiRoute(method: .patch, path: "/api/tasks/{id}", summary: "Muda o estado"),
            ApiRoute(method: .delete, path: "/api/tasks/{id}"),
        ])
        #expect(try CompanyPresentation.apiRoutes(from: CompanyPresentation.apiRoutesText(routes)).get() == routes)

        guard case .failure(let problem) = CompanyPresentation.apiRoutes(from: "GET /a\nBUSCAR /b — x") else {
            Issue.record("aceitou um método que não existe")
            return
        }
        #expect(problem.message == "Linha 2: comece pelo método (GET, POST, PUT, PATCH ou DELETE) e o caminho.")
    }

    @Test("A linha da API e o selo da rota na ficha")
    func details() {
        let service = ApiService(name: "painel", url: "https://a.com", hasKey: true, routes: [ApiRoute(method: .get, path: "/x")])
        #expect(CompanyPresentation.apiDetail(service) == "1 rota · chave no Keychain")
        #expect(CompanyPresentation.apiUsers([]) == "Nenhum agente chama ainda.")
        #expect(CompanyPresentation.apiUsers(["Io", "Saturno"]) == "Chamada por Io, Saturno.")
        #expect(CompanyPresentation.apiRouteBadge(ApiRoute(method: .get, path: "/x")) == "só lê")
        #expect(CompanyPresentation.apiRouteBadge(ApiRoute(method: .post, path: "/x")) == "muda dados")
        #expect(CompanyPresentation.apiRouteBadge(ApiRoute(method: .delete, path: "/x")) == "apaga")
    }
}
