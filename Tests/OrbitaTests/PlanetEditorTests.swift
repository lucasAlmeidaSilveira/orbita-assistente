import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

private let ana: ContactID = "5511900000001@s.whatsapp.net"
private let hypatia = AgentID("hypatia")
private let galileo = AgentID("galileo")
private let haiku = ModelRef(provider: .anthropic, model: "claude-haiku-5-5")

/// Fase 9, etapa 5: o editor edita o manifesto inteiro de qualquer planeta, predefinido também.
@MainActor
@Suite("Editor do planeta · manifesto inteiro")
struct PlanetEditorTests {
    private func editor(_ id: AgentID, _ sample: DemoSystem = .design, before: (AgentConfigModel) -> Void = { _ in })
        async throws -> (AgentConfigModel, StagedClient)
    {
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let agent = try #require(sample.agents.first { $0.id == id })
        let model = AgentConfigModel(agent: agent, client: client, previewDelay: .milliseconds(10), dismissals: .inMemory())
        before(model)
        await model.load()
        return (model, client)
    }

    @Test("Sem WhatsApp, o editor carrega o original e mais nada: nem conexão, nem conversas, nem prévia")
    func keplerLoads() async throws {
        let (model, client) = try await editor(kepler)
        #expect(!model.hasWhatsApp)
        #expect(AgentConfigScreen.Anchor.visible(hasWhatsApp: model.hasWhatsApp) == [.planeta, .ferramentas, .funcao])
        let original = try #require(model.original)
        #expect(original.contains("Kepler"))
        #expect(model.instructionsText == original)
        #expect(!model.hasOwnInstructions)
        #expect(model.status.state == .disconnected && model.chats.isEmpty && model.projects.isEmpty)
        #expect(client.previewRefreshes.isEmpty)
        // A forma do manifesto liga uma regra do código, e o cartão diz qual.
        #expect(model.instructionNotes.count == 1)
        #expect(model.instructionNotes.first?.contains("tarefas abertas com id e projeto") == true)
        #expect(model.currentLinks == ["Proxima → Kepler · tarefa", "Kepler → Galileo · tarefa"])
        #expect(!model.hasChanges && model.changeLines.isEmpty && model.linkLines.isEmpty && model.problems.isEmpty)
        #expect(model.modelChoices.map(\.model.model).contains("claude-haiku-5-5"))
    }

    @Test("As abas: as do WhatsApp só com a fonte; --scroll=regras, o nome de antes, leva à Função")
    func anchors() {
        #expect(AgentConfigScreen.Anchor.visible(hasWhatsApp: true) == [.planeta, .ferramentas, .conexao, .quem, .projetos, .funcao, .privacidade])
        #expect(AgentConfigScreen.Anchor.visible(hasWhatsApp: false).map(\.title) == ["Planeta", "Ferramentas", "Função"])
        #expect(AgentConfigScreen.Anchor(launchName: "regras") == .funcao)
        #expect(AgentConfigScreen.Anchor(launchName: "quem") == .quem)
        #expect(AgentConfigScreen.Anchor(launchName: "fim") == nil)
    }

    @Test("Renomear muda só o nome: o id fica, a página que confirmava o nome sai e o original segue o nome novo")
    func renames() async throws {
        var sample = DemoSystem.design
        let index = try #require(sample.agents.firstIndex { $0.id == kepler })
        sample.agents[index].planetSource = URL(string: "https://pt.wikipedia.org/wiki/Kepler")
        let (model, client) = try await editor(kepler, sample)

        model.planet = "Vesta"
        #expect(model.draft.id == kepler)
        #expect(model.draft.planetSource == nil)
        #expect(model.changeLines == ["Nome: Kepler → Vesta"])
        // Voltar ao nome gravado devolve a página também.
        model.planet = "Kepler"
        #expect(model.draft.planetSource == sample.agents[index].planetSource)
        #expect(!model.hasChanges)

        model.planet = "Vesta"
        await model.save()
        #expect(client.sentManifests.last?.id == kepler)
        #expect(client.sentManifests.last?.planet == "Vesta")
        #expect(model.saved.planet == "Vesta" && !model.hasChanges && model.notice == nil)
        await eventually { model.original?.contains("Vesta") == true }
        #expect(model.original?.contains("Vesta") == true)
        // O original seguiu o nome, mas as instruções continuam sendo o original: nada a salvar.
        #expect(model.draft.instructions == nil && !model.hasChanges)
    }

    @Test("Instruções: editar grava as suas; voltar ao texto do original vale como original; em branco é problema; restaurar")
    func instructions() async throws {
        let (model, client) = try await editor(kepler)
        let original = try #require(model.original)

        model.setInstructions(original + "\nResponda sempre em português.")
        #expect(model.hasOwnInstructions)
        #expect(model.changeLines == ["Instruções: suas, no lugar do original"])
        model.setInstructions(original)
        #expect(model.draft.instructions == nil && !model.hasChanges)

        model.setInstructions("   ")
        #expect(model.problems == ["Escreva as instruções ou restaure o original."])
        #expect(!model.canSave)
        model.restoreInstructions()
        #expect(model.draft.instructions == nil && model.problems.isEmpty)

        model.setInstructions("Organize as tarefas por cliente.")
        #expect(model.instructionsCount == "32 de 4.000 caracteres")
        await model.save()
        #expect(client.sentManifests.last?.instructions == "Organize as tarefas por cliente.")
        #expect(model.saved.instructions == "Organize as tarefas por cliente.")

        model.restoreInstructions()
        #expect(model.changeLines == ["Instruções: voltam ao original"])
        await model.save()
        #expect(client.sentManifests.count == 2)
        #expect(client.sentManifests.last?.instructions == nil)
        #expect(model.instructionsText == model.original)
    }

    @Test("Tirar a saída Tarefa do Kepler tira a permissão, avisa que sai a ligação para o Galileo e salvar a tira")
    func outputRemovesLink() async throws {
        let (model, client) = try await editor(kepler)
        model.setOutput(.task, false)
        #expect(!model.hasPermission(.createTasks))
        // A permissão que acompanha a saída não conta de novo.
        #expect(model.changeLines == ["Saídas: − tarefa"])
        #expect(model.linkLines == ["Sai a ligação Kepler → Galileo · tarefa"])
        #expect(model.problems.isEmpty)
        #expect(client.sentManifests.isEmpty)

        await model.save()
        #expect(client.sentManifests.last?.outputs == [])
        #expect(!model.trajectories.contains { $0.from == .agent(kepler) })
        #expect(model.currentLinks == ["Proxima → Kepler · tarefa"])
        #expect(model.linkLines.isEmpty && !model.hasChanges)

        // Pôr de volta liga a permissão de novo; a ligação volta pelo Sistema (ou pelo ⌘K), não sozinha.
        model.setOutput(.task, true)
        #expect(model.hasPermission(.createTasks))
        #expect(model.linkLines.isEmpty)
    }

    @Test("Ligar o WhatsApp prende Ler mensagens, traz as seções e pede uma conversa; com ela, entra a ligação")
    func whatsappSource() async throws {
        let (model, client) = try await editor(kepler)
        model.setSource(.whatsapp, true)
        #expect(model.hasWhatsApp)
        #expect(model.hasPermission(.readMessages) && model.isLocked(.readMessages))
        model.setPermission(.readMessages, false)
        #expect(model.hasPermission(.readMessages))
        #expect(model.problems == ["A fonte WhatsApp exige pelo menos uma conversa escutada."])
        #expect(!model.canSave)

        // As seções do WhatsApp carregam ao ligar a fonte.
        await eventually { model.status.state == .connected && !model.chats.isEmpty }
        model.setListening(ana, true)
        #expect(model.problems.isEmpty)
        #expect(model.changeLines == ["Fontes: + WhatsApp", "Quem escutar: 1 mudança"])
        #expect(model.linkLines == ["Entra a ligação WhatsApp → Kepler · mensagem"])
        // A prévia de quem escuta só confere o que já está pronto: o modelo não é chamado.
        #expect(!client.previewRefreshes.contains(true))

        await model.save()
        #expect(model.trajectories.contains { $0.from == .source(.whatsapp) && $0.to == kepler && $0.carries == [.message] })

        // Desligar a fonte solta a leitura e leva a ligação.
        model.setSource(.whatsapp, false)
        #expect(!model.isLocked(.readMessages))
        #expect(model.linkLines == ["Sai a ligação WhatsApp → Kepler · mensagem"])
    }

    @Test("Ligar o Claude Code põe o gatilho em Nova métrica e o prende; as ligações acompanham")
    func claudeCodeSource() async throws {
        let (model, _) = try await editor(kepler)
        model.setSource(.claudeCode, true)
        #expect(model.draft.trigger == .event(.metric))
        #expect(model.isTriggerLocked)
        #expect(model.changeLines == ["Gatilho: Nova tarefa → Nova métrica", "Fontes: + Claude Code"])
        #expect(model.linkLines == ["Sai a ligação Proxima → Kepler · tarefa", "Entra a ligação Claude Code → Kepler · métrica"])
        #expect(model.problems.isEmpty)
    }

    @Test("Quando age: o cron inválido e o intervalo curto viram problemas; voltar ao jeito gravado volta ao gatilho gravado")
    func triggers() async throws {
        let (model, _) = try await editor(kepler)
        model.triggerKind = .schedule
        #expect(model.draft.trigger == .schedule(cron: "0 9 * * *"))
        model.cron = "0 18 * *"
        #expect(model.problems.contains("O cron “0 18 * *” é inválido: use 5 campos."))
        model.cron = "0 18 * * 5"
        #expect(model.problems.isEmpty)
        #expect(model.changeLines == ["Gatilho: Nova tarefa → Sexta 18:00"])
        // Sem tarefa no gatilho, o Kepler deixa de receber a do Proxima.
        #expect(model.linkLines == ["Sai a ligação Proxima → Kepler · tarefa"])
        #expect(model.instructionNotes.isEmpty)

        model.triggerKind = .interval
        #expect(model.draft.trigger == .continuous(everySeconds: 60))
        model.intervalSeconds = 5
        #expect(model.problems.contains("O intervalo contínuo mínimo é de 10 segundos."))

        model.triggerKind = .manual
        #expect(model.draft.trigger == .manual)
        model.triggerKind = .event
        #expect(model.draft.trigger == .event(.task))
        #expect(!model.hasChanges)
    }

    @Test("Identidade: os problemas dizem o campo; com problema, o Salvar não manda nada")
    func identityProblems() async throws {
        let (model, client) = try await editor(kepler)
        model.planet = "K"
        model.role = " "
        model.summary = String(repeating: "a", count: 201)
        #expect(model.problems == [
            "O nome precisa ter de 2 a 24 caracteres.",
            "Resumo: use no máximo 200 caracteres.",
            "Diga a função do agente.",
        ])
        #expect(!model.canSave)
        await model.save()
        #expect(client.sentManifests.isEmpty)
        #expect(model.notice?.hasPrefix("O nome precisa ter de 2 a 24 caracteres.") == true)

        model.planet = "Proxima"
        #expect(model.problems.contains("Já existe um agente chamado “Proxima”."))

        // O que vai ao Helper vai sem espaço nas pontas.
        model.discard()
        model.planet = "  Vesta "
        model.role = "organizador "
        #expect(model.problems.isEmpty)
        await model.save()
        #expect(client.sentManifests.last?.planet == "Vesta")
        #expect(client.sentManifests.last?.role == "organizador")
    }

    @Test("Modelo e esforço vão para o rascunho e só valem ao salvar")
    func modelAndEffort() async throws {
        let (model, client) = try await editor(kepler)
        model.setModel(haiku)
        model.setEffort(.high)
        #expect(model.draft.model.isSameModel(as: haiku) && model.draft.model.effort == .high)
        #expect(model.saved.model.model == "claude-sonnet-5-5")
        #expect(model.changeLines == ["Modelo: Claude Sonnet → Claude Haiku", "Esforço: baixo (padrão) → alto"])
        #expect(client.sentManifests.isEmpty)

        await model.save()
        #expect(client.sentManifests.last?.model.model == "claude-haiku-5-5")
        #expect(client.sentManifests.last?.model.effort == .high)
        #expect(!model.hasChanges)

        // Voltar ao padrão do agente.
        model.setEffort(nil)
        #expect(model.changeLines == ["Esforço: alto → baixo (padrão)"])
    }

    @Test("Galileo: ler o repositório é uma escolha; o cartão lembra a regra das seções do prompt")
    func galileoEditor() async throws {
        let (model, _) = try await editor(galileo)
        #expect(model.instructionNotes.count == 1)
        #expect(model.instructionNotes.first?.contains("cinco seções #") == true)
        model.setPermission(.readRepository, false)
        #expect(model.changeLines == ["Permissões: − ler o repositório"])
        #expect(model.linkLines.isEmpty)
        model.setOutput(.codePrompt, false)
        #expect(!model.hasPermission(.createCodePrompt))
        #expect(model.instructionNotes.count == 0)
        model.discard()
        #expect(model.draft == model.saved && !model.hasChanges)
    }

    @Test("Nada chama o modelo sozinho: editar um planeta sem WhatsApp não pede prévia nenhuma")
    func noModelCalls() async throws {
        let (model, client) = try await editor(kepler)
        model.planet = "Vesta"
        model.role = "arquivista"
        model.setOutput(.alert, true)
        model.setInstructions("Arquive as tarefas antigas.")
        // O original é pedido de novo com o nome novo, depois da mesma espera da prévia: chegado
        // ele, uma prévia também já teria saído. Ler o original não chama o modelo.
        await eventually { model.original?.contains("Vesta") == true }
        #expect(model.original?.contains("Vesta") == true)
        #expect(client.previewRefreshes.isEmpty)
    }

    @Test("Mudança de fora junta campo a campo: o que o rascunho mexeu fica, o resto vem do Helper")
    func mergesFieldByField() throws {
        let saved = try #require(DemoSystem.design.agents.first { $0.id == kepler })
        var draft = saved
        draft.planet = "Vesta"
        draft.instructions = "Organize."
        draft.model = ModelRef(provider: .anthropic, model: "claude-fable-5-2")
        var fresh = saved
        fresh.autonomy = .act
        fresh.model.effort = .high
        fresh.rules.append(Rule(kind: .ignore, text: "Tarefas de teste"))
        fresh.version += 1

        let merged = AgentConfigModel.merge(fresh: fresh, saved: saved, draft: draft)
        #expect(merged.planet == "Vesta")
        #expect(merged.instructions == "Organize.")
        #expect(merged.model.model == "claude-fable-5-2")
        #expect(merged.model.effort == .high)
        #expect(merged.autonomy == .act)
        #expect(merged.rules == fresh.rules)
        #expect(merged.version == fresh.version)

        // Com regras mexidas no rascunho, a regra que chegou de fora entra também.
        var ruled = saved
        ruled.rules.append(Rule(kind: .create, text: "Minha regra"))
        let both = AgentConfigModel.merge(fresh: fresh, saved: saved, draft: ruled)
        #expect(both.rules.map(\.text) == saved.rules.map(\.text) + ["Minha regra", "Tarefas de teste"])
    }

    @Test("Ao abrir com o manifesto velho, o que o Helper gravou entra e o que já se mexeu fica")
    func absorbsOnLoad() async throws {
        var sample = DemoSystem.design
        let index = try #require(sample.agents.firstIndex { $0.id == kepler })
        sample.agents[index].autonomy = .act
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        var stale = sample.agents[index]
        stale.autonomy = .observe
        let model = AgentConfigModel(agent: stale, client: client, previewDelay: .milliseconds(10), dismissals: .inMemory())
        model.planet = "Vesta"
        await model.load()
        #expect(model.saved.autonomy == .act)
        #expect(model.draft.autonomy == .act)
        #expect(model.draft.planet == "Vesta")
        #expect(model.changeLines == ["Nome: Kepler → Vesta"])
    }
}
