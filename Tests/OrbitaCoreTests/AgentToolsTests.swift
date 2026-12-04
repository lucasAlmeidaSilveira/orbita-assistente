import Foundation
import Testing
@testable import OrbitaCore

/// Planeta com ferramentas: o bloco `tools` do manifesto, as permissões novas e o que a validação
/// recusa (`CONTRACTS.md`, seção 2).
@Suite("Planeta com ferramentas: contrato")
struct AgentToolsTests {
    private static let home = "/Users/teste"
    private let validator = ManifestValidator(home: AgentToolsTests.home)

    /// Um planeta agendado que lê o WhatsApp, com uma pasta de leitura e uma com escrita.
    private func toolsManifest(
        trigger: Trigger = .schedule(cron: "0 9 * * *"),
        permissions: Set<Permission> = [.readMessages, .createNotes, .useWeb, .readFiles, .writeFiles, .runCommands],
        tools: AgentTools? = AgentTools(folders: [
            FolderGrant(path: "\(AgentToolsTests.home)/Documentos/Notas"),
            FolderGrant(path: "\(AgentToolsTests.home)/Dev/site", canWrite: true),
        ], sites: ["exemplo.com", "*.apple.com"])
    ) -> AgentManifest {
        var manifest = Fixtures.manifest(id: "vega", planet: "Vega", trigger: trigger, permissions: permissions, outputs: [.summary])
        manifest.tools = tools
        return manifest
    }

    private func messages(_ manifest: AgentManifest) -> [String] {
        validator.validate(manifest, existing: []).map(\.message)
    }

    @Test("Planeta com ferramentas válido não gera problemas")
    func valid() {
        #expect(messages(toolsManifest()) == [])
    }

    @Test("O bloco fica fora do JSON sem ferramentas e volta igual com elas")
    func coding() throws {
        let plain = Fixtures.manifest()
        let text = String(decoding: try OrbitaJSON.encode(plain), as: UTF8.self)
        #expect(!text.contains("\"tools\""))
        #expect(try OrbitaJSON.decode(AgentManifest.self, from: OrbitaJSON.encode(plain)).tools == nil)

        let manifest = toolsManifest()
        let decoded = try OrbitaJSON.decode(AgentManifest.self, from: OrbitaJSON.encode(manifest))
        #expect(decoded == manifest)
        #expect(decoded.tools?.writableFolders.map(\.name) == ["site"])
    }

    @Test("Permissão de ferramenta sem o bloco é recusada", arguments: [Permission.useWeb, .readFiles, .writeFiles, .runCommands])
    func permissionWithoutTools(permission: Permission) {
        let manifest = toolsManifest(permissions: [.readMessages, .createNotes, permission], tools: nil)
        #expect(messages(manifest) == ["A permissão “\(permission.rawValue)” só vale para planeta com ferramentas."])
    }

    @Test("Não roda a cada mensagem nem por intervalo")
    func triggers() {
        #expect(messages(toolsManifest(trigger: .event(.message))).first?.contains("não roda a cada mensagem") == true)
        #expect(messages(toolsManifest(trigger: .continuous(everySeconds: 60))).first?.contains("não roda por intervalo") == true)
        #expect(messages(toolsManifest(trigger: .manual)) == [])
        #expect(messages(toolsManifest(trigger: .event(.task))) == [])
    }

    @Test("Roda só com modelo da Anthropic")
    func provider() {
        var manifest = toolsManifest()
        manifest.model = ModelRef(provider: .openai, model: "gpt")
        #expect(messages(manifest) == ["Planeta com ferramentas roda pelo Claude Code: escolha um modelo da Anthropic."])
    }

    @Test("Ler pede uma pasta; criar e rodar pedem uma pasta com escrita")
    func foldersRequired() {
        let empty = toolsManifest(tools: AgentTools())
        #expect(messages(empty).contains("Escolha pelo menos uma pasta para ele ler."))
        #expect(messages(empty).contains("Marque pelo menos uma pasta com escrita para ele criar arquivos ou rodar comandos."))

        let readOnly = toolsManifest(
            permissions: [.readMessages, .createNotes, .readFiles, .runCommands],
            tools: AgentTools(folders: [FolderGrant(path: "\(Self.home)/Documentos")])
        )
        #expect(messages(readOnly) == ["Marque pelo menos uma pasta com escrita para ele criar arquivos ou rodar comandos."])

        // Só pesquisar na web não precisa de pasta.
        #expect(messages(toolsManifest(permissions: [.readMessages, .createNotes, .useWeb], tools: AgentTools())) == [])
    }

    @Test("Pastas protegidas e a pasta pessoal inteira são recusadas", arguments: [
        "/", "/Users", AgentToolsTests.home, "\(AgentToolsTests.home)/Library", "\(AgentToolsTests.home)/Library/Application Support/Orbita",
        "\(AgentToolsTests.home)/.ssh", "\(AgentToolsTests.home)/.claude", "/System", "/etc", "/Applications/Orbita.app",
    ])
    func protectedFolders(path: String) {
        let manifest = toolsManifest(tools: AgentTools(folders: [FolderGrant(path: path, canWrite: true)]))
        #expect(validator.validate(manifest, existing: []).map(\.field).contains("tools"))
    }

    @Test("Caminho relativo, com “..” ou barra no fim é recusado", arguments: ["Documentos", "~/Documentos", "/Users/teste/Dev/../Library", "/Users/teste/Dev/"])
    func malformedFolders(path: String) {
        let manifest = toolsManifest(tools: AgentTools(folders: [FolderGrant(path: path, canWrite: true)]))
        #expect(messages(manifest).contains { $0.contains("caminho completo") })
    }

    @Test("Pasta repetida é recusada")
    func duplicateFolder() {
        let folder = FolderGrant(path: "\(Self.home)/Dev/site", canWrite: true)
        #expect(messages(toolsManifest(tools: AgentTools(folders: [folder, folder]))) == ["A pasta “site” aparece duas vezes."])
    }

    @Test("Site é só o domínio", arguments: ["https://exemplo.com", "exemplo.com/caminho", "Exemplo.com", "localhost", "exemplo", "*.com", "a b.com"])
    func invalidSites(site: String) {
        let manifest = toolsManifest(tools: AgentTools(folders: [FolderGrant(path: "\(Self.home)/Dev/site", canWrite: true)], sites: [site]))
        #expect(messages(manifest).contains { $0.contains("não é um site") })
    }

    @Test("Tempo de execução de 1 a 30 minutos", arguments: [0, 31])
    func minutes(value: Int) {
        let manifest = toolsManifest(tools: AgentTools(folders: [FolderGrant(path: "\(Self.home)/Dev/site", canWrite: true)], maxMinutes: value))
        #expect(messages(manifest) == ["O tempo de cada execução vai de 1 a 30 minutos."])
    }

    @Test("Ação não entra nas saídas do manifesto")
    func actionIsNotOutput() {
        var manifest = toolsManifest()
        manifest.outputs = [.summary, .action]
        #expect(messages(manifest) == ["Ação não é saída: ela é executada pelo Órbita, não vai a outro agente."])
    }

    @Test("A ação e o pedido do “Rodar agora” atravessam o JSON")
    func eventCoding() throws {
        let action = AgentAction(kind: .runCommand, folder: "\(Self.home)/Dev/site", command: "npm test")
        let event = OrbitEvent(emitter: .agent(AgentID("vega")), payload: .action(action), createdAt: Fixtures.date)
        let decoded = try OrbitaJSON.decode(OrbitEvent.self, from: OrbitaJSON.encode(event))
        #expect(decoded == event)
        #expect(decoded.kind == .action)

        let tick = ScheduledTick(firedAt: Fixtures.date, label: "Rodar agora", request: "Veja os preços de hoje")
        #expect(try OrbitaJSON.decode(ScheduledTick.self, from: OrbitaJSON.encode(tick)) == tick)
        // O tique gravado antes do campo existir continua valendo.
        let old = try OrbitaJSON.decode(ScheduledTick.self, from: Data(#"{"firedAt":"2026-12-02T12:00:00Z","label":"agenda"}"#.utf8))
        #expect(old.request == nil)
    }

    @Test("O schema do planeta com ferramentas aceita a ação e o veredito “acted”")
    func toolsSchema() throws {
        let schema = try #require(JSONSerialization.jsonObject(with: Data(AgentOutput.toolsJSONSchema.utf8)) as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let verdicts = try #require((properties["verdict"] as? [String: Any])?["enum"] as? [String])
        #expect(verdicts.contains("acted"))
        let variants = try #require(((properties["outputs"] as? [String: Any])?["items"] as? [String: Any])?["anyOf"] as? [[String: Any]])
        let kinds = variants.compactMap { (($0["properties"] as? [String: Any])?["kind"] as? [String: Any])?["const"] as? String }
        #expect(kinds == ["task", "alert", "summary", "metric", "codePrompt", "action"])
        // O de sempre não muda.
        #expect(!AgentOutput.jsonSchema.contains("acted"))

        let output = try OrbitaJSON.decode(AgentOutput.self, from: Data("""
        {"verdict":"acted","confidence":"high","summary":"Propôs rodar os testes","steps":[],"rulesApplied":[],
         "outputs":[{"kind":"action","action":{"kind":"runCommand","folder":"/Users/teste/Dev/site","path":"","content":"","command":"npm test"}}]}
        """.utf8))
        #expect(output.outputs == [.action(AgentAction(kind: .runCommand, folder: "/Users/teste/Dev/site", command: "npm test"))])
    }
}
