import Foundation
import Testing
import OrbitaCore
@testable import OrbitaRuntime

/// O `PermissionGuard` com as ações do planeta com ferramentas: o código recusa o que o manifesto
/// não permite, mesmo que o modelo peça.
@Suite("PermissionGuard: ações")
struct ActionGuardTests {
    private let guardian = PermissionGuard()
    private static let site = "/Users/teste/Dev/site"
    private static let notes = "/Users/teste/Documentos/Notas"

    private func manifest(permissions: Set<Permission> = [.writeFiles, .runCommands], tools: AgentTools? = AgentTools(folders: [
        FolderGrant(path: ActionGuardTests.notes), FolderGrant(path: ActionGuardTests.site, canWrite: true),
    ])) -> AgentManifest {
        var manifest = makeManifest("vega", trigger: .manual, permissions: permissions.union([.createNotes]), outputs: [.summary])
        manifest.tools = tools
        return manifest
    }

    private func reason(_ action: AgentAction, in manifest: AgentManifest) -> String? {
        let event = OrbitEvent(emitter: .agent(AgentID("vega")), payload: .action(action), createdAt: testDate)
        return guardian.check([event], manifest: manifest).blocked.first?.reason
    }

    @Test("Libera criar arquivo e rodar comando numa pasta com escrita")
    func allows() {
        let manifest = manifest()
        #expect(reason(AgentAction(kind: .writeFile, folder: Self.site, path: "notas/hoje.md", content: "oi"), in: manifest) == nil)
        #expect(reason(AgentAction(kind: .runCommand, folder: Self.site, command: "npm test"), in: manifest) == nil)
    }

    @Test("Ação não precisa estar nas saídas do manifesto, mas precisa das ferramentas")
    func needsTools() {
        let action = AgentAction(kind: .runCommand, folder: Self.site, command: "ls")
        #expect(reason(action, in: manifest(tools: nil)) == "Rodar comando bloqueado: Vega não tem ferramentas.")
    }

    @Test("Cada tipo pede a sua permissão")
    func permissions() {
        let write = AgentAction(kind: .writeFile, folder: Self.site, path: "a.md", content: "a")
        let run = AgentAction(kind: .runCommand, folder: Self.site, command: "ls")
        #expect(reason(write, in: manifest(permissions: [.runCommands])) == "Criar arquivo bloqueado: falta a permissão “writeFiles”.")
        #expect(reason(run, in: manifest(permissions: [.writeFiles])) == "Rodar comando bloqueado: falta a permissão “runCommands”.")
    }

    @Test("Só numa pasta com escrita do manifesto", arguments: [ActionGuardTests.notes, "/Users/teste/Dev", "/tmp"])
    func folder(path: String) {
        let action = AgentAction(kind: .runCommand, folder: path, command: "ls")
        #expect(reason(action, in: manifest())?.contains("não é uma pasta com escrita") == true)
    }

    @Test("O arquivo não sai da pasta", arguments: ["", "/etc/hosts", "~/x", "../fora.md", "a/../../fora.md", "a/../b.md"])
    func path(value: String) {
        let action = AgentAction(kind: .writeFile, folder: Self.site, path: value, content: "x")
        #expect(reason(action, in: manifest())?.contains("sai da pasta") == true)
    }

    @Test("Comando vazio ou longo demais é recusado")
    func command() {
        #expect(reason(AgentAction(kind: .runCommand, folder: Self.site, command: "  \n"), in: manifest()) == "Rodar comando bloqueado: o comando veio vazio.")
        let long = String(repeating: "a", count: PermissionGuard.maxCommandLength + 1)
        #expect(reason(AgentAction(kind: .runCommand, folder: Self.site, command: long), in: manifest())?.contains("passa de") == true)
    }
}
