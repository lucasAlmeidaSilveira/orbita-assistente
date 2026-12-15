import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Conectores: textos da tela")
struct ConnectorPresentationTests {
    @Test("A linha do conector diz como entra, se está conectado e quantas ferramentas só leem")
    func details() {
        var connector = Connector(
            name: "supabase", url: "https://mcp.supabase.com/mcp", isConnected: true,
            tools: [ConnectorTool(name: "list_tables", isRead: true), ConnectorTool(name: "apply_migration")]
        )
        #expect(CompanyPresentation.connectorDetail(connector) == "com a sua conta · conectado · 2 ferramentas, 1 só de leitura")
        #expect(CompanyPresentation.connectorDetail(connector, isWaiting: true) == "com a sua conta · esperando você entrar no navegador")
        connector.auth = .key
        connector.isConnected = false
        #expect(CompanyPresentation.connectorDetail(connector) == "com chave · não conectado")
        #expect(CompanyPresentation.connectorUsers([]) == "Nenhum agente usa ainda.")
        #expect(CompanyPresentation.connectorUsers(["Io", "Ceres"]) == "Usado por Io, Ceres.")
    }

    @Test("O formulário do Supabase avisa quando alcança a conta toda e quando o SQL pode apagar")
    func supabase() {
        #expect(CompanyPresentation.supabaseHint(project: " ", readOnly: true).contains("todos os projetos da conta"))
        #expect(CompanyPresentation.supabaseHint(project: "abc", readOnly: true).contains("só este projeto"))
        #expect(CompanyPresentation.supabaseHint(project: "abc", readOnly: false).contains("até apagar tabela"))
    }
}
