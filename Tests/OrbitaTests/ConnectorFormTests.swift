import Foundation
import Testing
import OrbitaCore
@testable import Orbita

@Suite("Conectores: o formulário dos Ajustes")
struct ConnectorFormTests {
    @Test("O do Supabase já vem com só leitura e login, e o endereço sai das escolhas")
    func supabase() {
        var form = ConnectorForm()
        #expect(form.draft == ConnectorDraft(name: "supabase", url: "https://mcp.supabase.com/mcp?read_only=true", auth: .login, key: ""))
        #expect(form.isComplete(taken: []))
        form.project = "abc&read_only=false"
        #expect(!form.isComplete(taken: []) && form.problem(taken: [])?.contains("código do projeto") == true)
    }

    @Test("Um conector novo não toma o lugar de outro com o mesmo nome; editar o que existe pode")
    func names() {
        #expect(ConnectorForm(taken: ["supabase"]).name == "supabase-2" && ConnectorForm(taken: ["supabase", "supabase-2"]).name == "supabase-3")
        var form = ConnectorForm(kind: .other)
        form.name = " Agenda "
        form.url = "https://a.com/mcp"
        #expect(form.isComplete(taken: ["supabase"]) && !form.isComplete(taken: ["agenda"]))
        #expect(ConnectorForm(Connector(name: "agenda", url: "https://a.com/mcp")).isComplete(taken: ["agenda"]))
    }

    @Test("Editar o do Supabase volta às escolhas; com outra consulta no endereço, abre pelo endereço inteiro")
    func edit() {
        let form = ConnectorForm(Connector(name: "loja", url: SupabaseConnector.address(project: "abc", readOnly: false)))
        #expect(form.kind == .supabase && form.project == "abc" && !form.readOnly && !form.isNew)
        let address = "https://mcp.supabase.com/mcp?project_ref=abc&features=database"
        let other = ConnectorForm(Connector(name: "loja", url: address, auth: .key))
        #expect(other.kind == .other && other.draft.url == address)
        // A chave guardada vale: o campo vazio a mantém.
        #expect(other.isComplete(taken: ["loja"]) && other.draft.normalized.key == nil)
    }
}
