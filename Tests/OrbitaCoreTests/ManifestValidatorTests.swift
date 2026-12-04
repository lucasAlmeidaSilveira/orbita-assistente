import Foundation
import Testing
@testable import OrbitaCore

@Suite("ManifestValidator")
struct ManifestValidatorTests {
    private let validator = ManifestValidator()

    private func fields(_ manifest: AgentManifest, existing: [AgentManifest] = [], mode: ManifestValidator.Mode = .update) -> [String] {
        validator.validate(manifest, existing: existing, mode: mode).map(\.field)
    }

    @Test("Manifesto válido não gera problemas")
    func valid() {
        #expect(validator.validate(Fixtures.manifest(), existing: []) == [])
    }

    @Test("Id fora do padrão é recusado", arguments: ["Proxima", "p", "1proxima", "pro xima", "próxima", String(repeating: "a", count: 33)])
    func invalidID(id: String) {
        #expect(fields(Fixtures.manifest(id: id)) == ["id"])
    }

    @Test("Id no limite do padrão é aceito", arguments: ["pr", "proxima-b", "k2-18b", String(repeating: "a", count: 32)])
    func validID(id: String) {
        #expect(fields(Fixtures.manifest(id: id)) == [])
    }

    @Test("Id repetido é recusado ao criar e aceito ao atualizar o mesmo agente")
    func duplicateID() {
        let existing = [Fixtures.manifest()]
        #expect(fields(Fixtures.manifest(), existing: existing, mode: .create) == ["id"])
        #expect(fields(Fixtures.manifest(), existing: existing, mode: .update) == [])
    }

    @Test("Nome de planeta repetido é recusado sem acento e sem diferenciar maiúsculas")
    func duplicatePlanet() {
        let existing = [Fixtures.manifest(id: "mercurio", planet: "Mercúrio")]
        #expect(fields(Fixtures.manifest(id: "outro", planet: "MERCURIO"), existing: existing) == ["planet"])
        #expect(fields(Fixtures.manifest(id: "outro", planet: "Vênus"), existing: existing) == [])
    }

    @Test("editSystem só no manifesto do Lume")
    func editSystem() {
        let permissions: Set<Permission> = [.readMessages, .createTasks, .editSystem]
        #expect(fields(Fixtures.manifest(permissions: permissions)) == ["permissions"])
        #expect(fields(Fixtures.manifest(id: "lume", planet: "Lume", permissions: permissions)) == [])
    }

    @Test("Cada saída exige a sua permissão", arguments: [
        (PayloadKind.task, Permission.createTasks),
        (.alert, .notify),
        (.summary, .createNotes),
        (.codePrompt, .createCodePrompt),
    ])
    func outputsNeedPermissions(output: PayloadKind, permission: Permission) {
        let without = Fixtures.manifest(permissions: [.readMessages], outputs: [output])
        let issues = validator.validate(without, existing: [])
        #expect(issues.map(\.field) == ["outputs"])
        #expect(issues.first?.message.contains(permission.rawValue) == true)

        let with = Fixtures.manifest(permissions: [.readMessages, permission], outputs: [output])
        #expect(validator.validate(with, existing: []) == [])
    }

    @Test("Fonte WhatsApp exige readMessages")
    func whatsappNeedsReadMessages() {
        #expect(fields(Fixtures.manifest(permissions: [.createTasks])) == ["permissions"])
    }

    @Test("Fonte WhatsApp exige pelo menos uma conversa escutada")
    func whatsappNeedsChatFilter() {
        #expect(fields(Fixtures.manifest(filters: [])) == ["filters"])
        #expect(fields(Fixtures.manifest(filters: [.keyword("orçamento"), .never("x@s.whatsapp.net")])) == ["filters"])
        // Sem a fonte WhatsApp a regra não se aplica.
        #expect(fields(Fixtures.manifest(sources: [], filters: [])) == [])
    }

    @Test("A fonte Sistema saiu com o Janssen: as fontes são o WhatsApp e o Claude Code")
    func systemSourceIsGone() {
        let issues = ManifestValidator().validate(Fixtures.manifest(sources: [SourceRef(source: .system)], filters: []), existing: [])
        #expect(issues == [ManifestIssue(field: "sources", message: "A fonte “Sistema” não existe nesta versão. Hoje há o WhatsApp e o Claude Code.")])
    }

    @Test("Fonte Claude Code: vale com o gatilho de métrica, sem conversa nem readMessages; com outro gatilho, não")
    func claudeCodeSource() {
        let vigia = Fixtures.manifest(
            id: "vigia", planet: "Vigia", trigger: .event(.metric), sources: [SourceRef(source: .claudeCode)], filters: [],
            permissions: [.notify], outputs: [.alert]
        )
        #expect(validator.validate(vigia, existing: [], mode: .create).isEmpty)
        var wrong = vigia
        wrong.trigger = .event(.message)
        #expect(validator.validate(wrong, existing: []) == [ManifestIssue(field: "trigger", message: "A fonte Claude Code exige o gatilho “Nova métrica”.")])
    }

    @Test("Cron inválido é recusado", arguments: ["", "0 18 * *", "60 18 * * 5", "0 18 * * 8", "a b c d e", "0 18 * * 5 2026"])
    func invalidCron(cron: String) {
        #expect(fields(Fixtures.manifest(trigger: .schedule(cron: cron))) == ["trigger"])
    }

    @Test("Cron válido é aceito", arguments: ["0 18 * * 5", "*/15 9-18 * * 1-5", "0 0 1,15 * *", "30 7 * * 7"])
    func validCron(cron: String) {
        #expect(fields(Fixtures.manifest(trigger: .schedule(cron: cron))) == [])
    }

    @Test("Intervalo contínuo abaixo de 10 segundos é recusado")
    func continuousTooFast() {
        #expect(fields(Fixtures.manifest(trigger: .continuous(everySeconds: 9))) == ["trigger"])
        #expect(fields(Fixtures.manifest(trigger: .continuous(everySeconds: 10))) == [])
    }

    @Test("Criar um agente com o id do Lume é recusado")
    func lumeIDOnCreate() {
        #expect(fields(Fixtures.manifest(id: "lume", planet: "Lume"), mode: .create) == ["id"])
    }

    @Test("Os tamanhos do schema do rascunho valem para todo manifesto")
    func lengths() {
        var manifest = Fixtures.manifest(planet: "P")
        #expect(fields(manifest) == ["planet"])
        manifest = Fixtures.manifest(planet: String(repeating: "a", count: 25))
        #expect(fields(manifest) == ["planet"])
        manifest = Fixtures.manifest(planet: String(repeating: "a", count: 24))
        #expect(fields(manifest) == [])

        manifest = Fixtures.manifest()
        manifest.planetMeaning = String(repeating: "a", count: 161)
        manifest.role = String(repeating: "a", count: 41)
        manifest.summary = String(repeating: "a", count: 201)
        manifest.rules = [Rule(kind: .create, text: String(repeating: "a", count: 201))]
        #expect(fields(manifest) == ["planetMeaning", "role", "summary", "rules"])

        manifest = Fixtures.manifest()
        manifest.role = "  "
        #expect(fields(manifest) == ["role"])
    }

    @Test("Vários problemas voltam juntos")
    func multipleIssues() {
        let manifest = Fixtures.manifest(
            id: "X", trigger: .continuous(everySeconds: 1), filters: [],
            permissions: [], outputs: [.task, .alert]
        )
        #expect(Set(fields(manifest)) == ["id", "outputs", "permissions", "filters", "trigger"])
        #expect(fields(manifest).filter { $0 == "outputs" }.count == 2)
    }
}
