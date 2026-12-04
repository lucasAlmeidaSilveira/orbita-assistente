import Foundation
import Testing
import OrbitaCore
@testable import Orbita

/// A demonstração responde como o Helper nos pedidos em que a tela depende da recusa ou do efeito:
/// quem testa a tela com `--demo` vê o que veria com o Helper de verdade.
@MainActor
@Suite("Demonstração responde como o Helper")
struct DemoParityTests {
    private func message(_ response: RuntimeResponse) -> String? {
        if case .failure(let message) = response { return message }
        return nil
    }

    private func isOK(_ response: RuntimeResponse) -> Bool {
        if case .ok = response { return true }
        return false
    }

    private func tasks(_ client: DemoRuntimeClient) async -> [TaskItem] {
        guard case .tasks(let list) = await client.send(.tasks(TaskQuery())) else { return [] }
        return list
    }

    private func versions(_ client: DemoRuntimeClient, _ task: UUID) async -> [Int] {
        guard case .promptVersions(let list) = await client.send(.promptVersions(task: task)) else { return [] }
        return list.map(\.version)
    }

    private func log(_ client: DemoRuntimeClient) async -> [DecisionEntry] {
        guard case .decisionLog(let list) = await client.send(.decisionLog(DecisionQuery(limit: 500))) else { return [] }
        return list
    }

    private func mode(_ client: DemoRuntimeClient, _ id: UUID) async -> CorrectionMode? {
        guard case .decisionDetail(let detail) = await client.send(.decisionDetail(id)) else { return nil }
        return detail.mode
    }

    @Test("Restaurar traz o texto da versão pedida, guarda o rascunho e recusa como o Helper")
    func restoresTheText() async throws {
        let client = DemoRuntimeClient()
        let found = await tasks(client).first { $0.prompt?.version == 2 }
        let task = try #require(found)
        let original = try #require(task.prompt?.markdown)
        #expect(await versions(client, task.id) == [2, 1])

        var edited = task
        edited.prompt?.markdown = original + "\nLinha nova."
        #expect(isOK(await client.send(.updateTask(edited))))
        #expect(await versions(client, task.id) == [3, 2, 1])

        #expect(message(await client.send(.restorePrompt(task: task.id, version: 3))) == "A versão 3 já é a atual.")
        #expect(message(await client.send(.restorePrompt(task: task.id, version: 9)))
            == "A versão 9 não está mais guardada: ficam as 10 últimas.")

        // De volta à v2, com um rascunho no editor: o rascunho é a v4 e o texto antigo, a v5.
        let draft = original + "\nRascunho sem gravar."
        #expect(isOK(await client.send(.restorePrompt(task: task.id, version: 2, draft: draft))))
        var now = try #require(await tasks(client).first { $0.id == task.id }?.prompt)
        #expect(now.version == 5)
        #expect(now.markdown == original)
        #expect(await versions(client, task.id) == [5, 4, 3, 2, 1])
        #expect(isOK(await client.send(.restorePrompt(task: task.id, version: 4))))
        now = try #require(await tasks(client).first { $0.id == task.id }?.prompt)
        #expect(now.markdown == draft)

        // Só as 10 últimas ficam.
        for index in 1...6 {
            var again = try #require(await tasks(client).first { $0.id == task.id })
            again.prompt?.markdown += "\nMais \(index)."
            #expect(isOK(await client.send(.updateTask(again))))
        }
        #expect(await versions(client, task.id) == Array((3...12).reversed()))
        #expect(message(await client.send(.restorePrompt(task: task.id, version: 2)))
            == "A versão 2 não está mais guardada: ficam as 10 últimas.")

        var done = try #require(await tasks(client).first { $0.id == task.id })
        done.status = .done
        #expect(isOK(await client.send(.updateTask(done))))
        #expect(message(await client.send(.restorePrompt(task: task.id, version: 5)))
            == "Tarefa concluída não muda de prompt. Reabra a tarefa para restaurar.")
        #expect(message(await client.send(.restorePrompt(task: UUID(), version: 1))) == "Essa tarefa não tem prompt.")
    }

    @Test("Projeto errado: recusa o projeto em que a tarefa já está e o que não existe; a regra é sempre condição")
    func wrongProjectRefusals() async throws {
        let client = DemoRuntimeClient(sample: .organizing)
        let found = await log(client).first { $0.decision.agent == kepler && $0.decision.verdict == .reclassified }
        let entry = try #require(found)
        #expect(await mode(client, entry.id) == .project)
        let task = try #require(await tasks(client).first { $0.id == entry.decision.input })
        func move(to project: String?) -> Correction {
            Correction(decision: entry.id, expected: .reclassified, taskOverride: TaskDraft(title: task.title, projectHint: project))
        }

        #expect(message(await client.send(.correct(move(to: "Loja"), rule: nil))) == "A tarefa já está em “Loja”.")
        #expect(message(await client.send(.correct(move(to: "Projeto que não existe"), rule: nil)))
            == "Esse projeto não existe mais. Escolha outro.")
        #expect(message(await client.send(.correct(Correction(decision: entry.id, expected: .ignored), rule: nil)))
            == "Para esta decisão a correção é “Projeto errado”: escolha o projeto certo.")
        #expect(message(await client.send(.proposeRule(Correction(decision: entry.id, expected: .ignored))))
            == "Para esta decisão a correção é “Projeto errado”: escolha o projeto certo.")
        #expect(message(await client.send(.proposeRule(Correction(decision: entry.id, expected: .reclassified))))
            == "Sem correção não há regra a propor.")
        // Nada foi gravado pelas recusas.
        #expect(await log(client).first { $0.id == entry.id }?.correction == nil)

        let rule = Rule(kind: .create, text: "Orçamento de site é do Site novo")
        #expect(isOK(await client.send(.correct(move(to: "Site novo"), rule: rule))))
        guard case .snapshot(let snapshot) = await client.send(.snapshot) else { Issue.record("sem agentes"); return }
        #expect(snapshot.agents.first { $0.id == kepler }?.rules.last?.kind == .condition)
        #expect(message(await client.send(.correct(move(to: nil), rule: nil))) == "Essa decisão já foi corrigida.")
    }

    @Test("Não era duplicata traz a tarefa de volta com o id do pedido, uma vez só")
    func notADuplicateRestores() async throws {
        let client = DemoRuntimeClient(sample: .organizing)
        let found = await log(client).first { $0.decision.agent == kepler && $0.decision.verdict == .ignored }
        let entry = try #require(found)
        #expect(await mode(client, entry.id) == .duplicate)
        #expect(await tasks(client).contains { $0.id == entry.decision.input } == false)

        #expect(message(await client.send(.correct(Correction(decision: entry.id, expected: .needsApproval), rule: nil)))
            == "Para esta decisão a correção é “Não era duplicata”.")
        #expect(isOK(await client.send(.correct(Correction(decision: entry.id, expected: .task), rule: nil))))
        let back = try #require(await tasks(client).first { $0.id == entry.decision.input })
        #expect(back.title == "Revisar layout da página de produto")
        #expect(back.correlationID == entry.decision.correlationID)
        guard case .projects(let projects) = await client.send(.projects) else { Issue.record("sem projetos"); return }
        #expect(back.project == projects.first { $0.name == "Site novo" }?.id)
    }

    @Test("Decisão que só aceita “Estava certo” recusa correção e proposta de regra")
    func confirmOnlyRefuses() async throws {
        let client = DemoRuntimeClient(sample: .organizing)
        let found = await log(client).first { $0.decision.agent == kepler && $0.decision.verdict == .needsApproval }
        let entry = try #require(found)
        #expect(await mode(client, entry.id) == .confirmOnly)
        let refusal = "Esta decisão só aceita “Estava certo”. Prompt se refaz pelo “Gerar de novo” da tarefa; mover ou mesclar tarefas se decide em “Aguardando você”."
        #expect(message(await client.send(.proposeRule(Correction(decision: entry.id, expected: .task)))) == refusal)
        #expect(message(await client.send(.correct(Correction(decision: entry.id, expected: .task), rule: nil))) == refusal)
        #expect(isOK(await client.send(.correct(Correction(decision: entry.id, expected: .needsApproval), rule: nil))))
    }

    @Test("Lançar um agente com a fonte Claude Code cria a ligação com “Só quando passar de 90%”, como o Helper")
    func launchLinksClaudeCode() async throws {
        let client = DemoRuntimeClient()
        let now = Date()
        let vigia = AgentManifest(
            id: AgentID("vigia"), planet: "Vigia", planetMeaning: "Fica de olho nos limites.", role: "Vigia dos limites",
            summary: "Avisa quando um limite passa de 90%.", orbit: .maquina, trigger: .event(.metric),
            sources: [SourceRef(source: .claudeCode)], model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"),
            autonomy: .suggest, permissions: [.notify], outputs: [.alert], createdAt: now, updatedAt: now
        )
        #expect(isOK(await client.send(.launch(vigia, trajectories: []))))
        guard case .snapshot(let snapshot) = await client.send(.snapshot) else { Issue.record("sem snapshot"); return }
        let links = snapshot.trajectories.filter { $0.to == vigia.id }
        #expect(links.map(\.from) == [.source(.claudeCode)])
        #expect(links.first?.carries == [.metric])
        #expect(links.first.flatMap(TrajectoryRules.threshold(of:)) == .above90)
    }
}
