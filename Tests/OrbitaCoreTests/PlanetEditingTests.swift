import Foundation
import Testing
@testable import OrbitaCore

private let toProxima = Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.message])
private let proximaToKepler = Trajectory(from: .agent(AgentID("proxima")), to: AgentID("kepler"), carries: [.task])
private let keplerToGalileo = Trajectory(from: .agent(AgentID("kepler")), to: AgentID("galileo"), carries: [.task])

@Suite("Planetas: instruções e ligações que acompanham o manifesto (fase 9)")
struct PlanetEditingTests {
    private let proxima = Fixtures.manifest()
    private let kepler = Fixtures.manifest(
        id: "kepler", planet: "Kepler", trigger: .event(.task), sources: [], filters: [],
        permissions: [.readMessages, .createTasks]
    )
    private let galileo = Fixtures.manifest(
        id: "galileo", planet: "Galileo", trigger: .event(.task), sources: [], filters: [],
        permissions: [.readMessages, .readRepository, .createCodePrompt], outputs: [.codePrompt]
    )
    private let seeded = [toProxima, proximaToKepler, keplerToGalileo]

    private var agents: [AgentManifest] { [proxima, kepler, galileo] }

    /// As regras com `changed` no lugar do manifesto de mesmo id.
    private func rules(with changed: AgentManifest) -> TrajectoryRules {
        TrajectoryRules(agents: agents.map { $0.id == changed.id ? changed : $0 })
    }

    /// As ligações depois de trocar o manifesto de `changed.id` por `changed`.
    private func reconcile(_ changed: AgentManifest, in list: [Trajectory]? = nil) throws -> [Trajectory] {
        let old = try #require(agents.first { $0.id == changed.id })
        return rules(with: changed).reconcile(list ?? seeded, changing: old)
    }

    @Test("As instruções vão no JSON só com texto, e o JSON de antes decodifica sem elas")
    func instructionsInJSON() throws {
        var manifest = kepler
        let plain = try OrbitaJSON.encodeString(manifest)
        #expect(!plain.contains("instructions"))
        #expect(try OrbitaJSON.decode(AgentManifest.self, from: plain).instructions == nil)

        manifest.instructions = "Você é o Vesta. Resuma o dia em três linhas."
        let encoded = try OrbitaJSON.encodeString(manifest)
        #expect(encoded.contains(#""instructions":"Você é o Vesta. Resuma o dia em três linhas.""#))
        #expect(try OrbitaJSON.decode(AgentManifest.self, from: encoded) == manifest)
    }

    @Test("Instruções em branco ou acima de 4.000 caracteres são recusadas")
    func instructionsValidation() {
        let validator = ManifestValidator()
        var manifest = kepler
        manifest.instructions = "  \n "
        #expect(validator.validate(manifest, existing: agents).map(\.message) == ["Escreva as instruções ou restaure o original."])
        manifest.instructions = String(repeating: "a", count: 4_001)
        #expect(validator.validate(manifest, existing: agents).map(\.message) == ["As instruções podem ter no máximo 4.000 caracteres."])
        #expect(validator.validate(manifest, existing: agents).map(\.field) == ["instructions"])
        manifest.instructions = String(repeating: "a", count: 4_000)
        #expect(validator.validate(manifest, existing: agents).isEmpty)
        manifest.instructions = nil
        #expect(validator.validate(manifest, existing: agents).isEmpty)
    }

    @Test("Tirar a saída tarefa do Kepler tira a ligação Kepler → Galileo, e o aviso diz qual")
    func removingOutputDropsLink() throws {
        var changed = kepler
        changed.outputs = []
        changed.permissions = [.readMessages]
        let next = try reconcile(changed)
        #expect(next == [toProxima, proximaToKepler])

        let changes = TrajectoryRules.changes(from: seeded, to: next)
        #expect(changes == [.removed(keplerToGalileo)])
        #expect(changes.map(rules(with: changed).text(for:)) == ["Sai a ligação Kepler → Galileo · tarefa"])
        #expect(rules(with: changed).refusal(for: next, current: seeded) == nil)
    }

    @Test("Trocar o gatilho tira a ligação do tipo que o agente deixou de receber")
    func triggerChangeDropsIncoming() throws {
        var changed = kepler
        changed.trigger = .schedule(cron: "0 9 * * 1")
        #expect(try reconcile(changed) == [toProxima, keplerToGalileo])
        // Outro cron: o que ele recebe não muda, e nada mexe.
        var weekly = changed
        weekly.trigger = .schedule(cron: "0 18 * * 5")
        #expect(rules(with: weekly).reconcile(seeded, changing: changed) == seeded)
    }

    @Test("Ligar a fonte WhatsApp cria a ligação WhatsApp → planeta; tirar a fonte tira a ligação")
    func whatsappSourceFollows() throws {
        var listening = kepler
        listening.sources = [SourceRef(source: .whatsapp)]
        listening.filters = [.chat("5511900000001@s.whatsapp.net")]
        let next = try reconcile(listening)
        #expect(Array(next.prefix(3)) == seeded)
        let added = try #require(next.last)
        #expect(next.count == 4)
        #expect(added.from == .source(.whatsapp) && added.to == kepler.id && added.carries == [.message])
        #expect(TrajectoryRules.changes(from: seeded, to: next).map(rules(with: listening).text(for:))
            == ["Entra a ligação WhatsApp → Kepler · mensagem"])
        #expect(rules(with: listening).refusal(for: next, current: seeded) == nil)

        // De volta, sem a fonte: a ligação sai.
        #expect(TrajectoryRules(agents: agents).reconcile(next, changing: listening) == seeded)

        // O Proxima sem a fonte perde a ligação dela, mesmo continuando com o gatilho de mensagem.
        var deaf = proxima
        deaf.sources = []
        deaf.filters = []
        #expect(try reconcile(deaf) == [proximaToKepler, keplerToGalileo])
    }

    @Test("Uma fonte que já tem ligação não ganha outra")
    func existingSourceLinkStays() throws {
        var listening = kepler
        listening.sources = [SourceRef(source: .whatsapp)]
        listening.filters = [.chat("5511900000001@s.whatsapp.net")]
        let manual = Trajectory(from: .source(.whatsapp), to: kepler.id, carries: [.message], delivery: .batched(everySeconds: 300))
        // Uma ligação criada antes, no Sistema, com o gatilho de mensagem: fica como está.
        #expect(try reconcile(listening, in: seeded + [manual]) == seeded + [manual])
    }

    @Test("Ligar a fonte Claude Code cria a ligação já com “Só quando passar de 90%”")
    func claudeCodeSourceGetsThreshold() throws {
        var watcher = kepler
        watcher.trigger = .event(.metric)
        watcher.sources = [SourceRef(source: .claudeCode)]
        watcher.outputs = [.alert]
        watcher.permissions = [.notify]
        #expect(ManifestValidator().validate(watcher, existing: agents).isEmpty)
        let next = try reconcile(watcher)
        // Ele não recebe nem produz mais tarefa: as duas ligações saem, e entra a do Claude Code.
        #expect(next.count == 2)
        #expect(next.first == toProxima)
        let added = try #require(next.last)
        #expect(added.from == .source(.claudeCode) && added.carries == [.metric])
        #expect(TrajectoryRules.threshold(of: added) == .above90)
        #expect(rules(with: watcher).refusal(for: next, current: seeded) == nil)
    }

    @Test("Trocar o modelo ou o nome não mexe nas ligações, nem numa gravada antes das regras")
    func unrelatedChangeKeepsLinks() throws {
        // O Proxima não recebe tarefa: esta ligação não seria aceita hoje.
        let legacy = Trajectory(from: .agent(kepler.id), to: proxima.id, carries: [.task])
        var changed = kepler
        changed.model = ModelRef(provider: .anthropic, model: "claude-haiku-5-5")
        changed.planet = "Vesta"
        changed.instructions = "Você é o Vesta."
        #expect(try reconcile(changed, in: seeded + [legacy]) == seeded + [legacy])
    }

    @Test("Renomear não muda o id: as ligações continuam e o aviso usa o nome novo")
    func renameKeepsIdentity() throws {
        var renamed = kepler
        renamed.planet = "Vesta"
        renamed.outputs = []
        renamed.permissions = [.readMessages]
        let next = try reconcile(renamed)
        #expect(next.contains(proximaToKepler))
        #expect(TrajectoryRules.changes(from: seeded, to: next).map(rules(with: renamed).text(for:))
            == ["Sai a ligação Vesta → Galileo · tarefa"])
    }

    @Test("A ligação que perde um tipo continua com os outros, e o aviso diz o que ela deixa de levar")
    func narrowedLink() {
        let both = Trajectory(from: .agent(kepler.id), to: galileo.id, carries: [.task, .alert])
        var narrowed = both
        narrowed.carries = [.task]
        let changes = TrajectoryRules.changes(from: [both], to: [narrowed])
        #expect(changes == [.narrowed(narrowed, dropped: [.alert])])
        #expect(changes.map(TrajectoryRules(agents: agents).text(for:)) == ["A ligação Kepler → Galileo deixa de levar alerta"])
        #expect(TrajectoryRules.changes(from: seeded, to: seeded).isEmpty)
    }
}
