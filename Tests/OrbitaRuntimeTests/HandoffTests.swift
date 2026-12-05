import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
import class OrbitaTestSupport.TemporaryRepository
@testable import OrbitaRuntime

/// Tarefa de código com detalhes (ou `null`) e o resumo de quem a propôs.
private func taskReply(summary: String, details: String?) -> String {
    let field = details.map { "\"\($0)\"" } ?? "null"
    return """
        { "verdict": "task", "confidence": "high", "summary": "\(summary)", "steps": [], "rulesApplied": [],
          "outputs": [{ "kind": "task", "task": { "title": "Trocar banner da home", "details": \(field), "projectHint": "Loja", "due": null, "needsCode": true, "urgency": null, "sourceMessageIDs": ["MSG1"], "replaces": [] } }] }
        """
}

private let proximaDetails = "Ana pediu a troca do banner da home pela arte nova da campanha de Natal; a arte já está no Drive dela."

@Suite("Troca entre os agentes da cadeia")
struct HandoffTests {
    @Test("Proxima → Kepler → Galileo: os detalhes do Proxima chegam ao Galileo com o que cada um concluiu e a conversa de antes")
    func detailsAndHandoffsReachGalileo() async throws {
        let harness = try FlowHarness([
            .json(taskReply(summary: "Pedido da Ana para trocar o banner", details: proximaDetails)),
            // O Kepler devolve null: os detalhes do Proxima seguem.
            .json(taskReply(summary: "Projeto Loja pela Ana", details: nil)),
            .json(galileoReply()),
        ])
        let (loja, repo) = try await harness.addRepositoryProject()
        await harness.addProject(Project(name: "Site novo", people: ["thiago"], signals: ["deploy"]))
        try await harness.startPipeline()

        // A conversa antes do pedido, já guardada: só contexto, nenhum agente decide sobre ela.
        let chat: ContactID = "5511900000001@s.whatsapp.net"
        for (index, text) in ["A campanha de Natal começa segunda", String(repeating: "x", count: 400)].enumerated() {
            let earlier = OrbitEvent(
                emitter: .source(.whatsapp),
                payload: .message(IncomingMessage(
                    id: "OLD\(index)", chat: chat, chatName: "Ana", isGroup: false, sender: chat, senderName: "Ana",
                    text: text, sentAt: testDate.addingTimeInterval(Double(index - 10) * 60)
                )),
                createdAt: testDate
            )
            _ = try await harness.database.messages.insert(earlier, isMine: false)
        }

        await harness.service.publish(makeMessageEvent("Troca o banner da home pra arte nova?"))
        try await harness.waitForDecision(of: "galileo")
        try await eventually { try await harness.allTasks().first?.status == .promptReady }

        let requests = harness.provider.requests
        #expect(requests.count == 3)
        // O Kepler vê o que o Proxima concluiu e os detalhes dele, mas não a conversa de antes.
        let kepler = try #require(requests.first { $0.system.contains("Você é o Kepler") })
        #expect(kepler.user.contains(#""decisoes_anteriores":[{"agente":"Proxima","decisao":"task","resumo":"Pedido da Ana para trocar o banner"}]"#))
        #expect(kepler.user.contains(proximaDetails))
        #expect(!kepler.user.contains("A campanha de Natal começa segunda"))
        #expect(kepler.user.contains("- Loja | código: Next.js"))
        #expect(kepler.user.contains("- Site novo | pessoas: thiago | sinais: deploy\n"))

        // O Galileo vê os detalhes que o Kepler deixou seguir, os dois elos e a conversa, cortada em 300.
        let galileo = try #require(requests.first { $0.system.contains("Você é o Galileo") })
        #expect(galileo.user.contains(proximaDetails))
        #expect(galileo.user.contains(#"{"agente":"Proxima","decisao":"task","resumo":"Pedido da Ana para trocar o banner"},{"agente":"Kepler","decisao":"task","resumo":"Projeto Loja pela Ana"}"#))
        #expect(galileo.user.contains("A campanha de Natal começa segunda"))
        #expect(galileo.user.contains(String(repeating: "x", count: 300) + "…"))
        #expect(!galileo.user.contains(String(repeating: "x", count: 301)))
        // Só o projeto da tarefa, e sem a regra de escolher projeto.
        #expect(galileo.user.contains("- Loja | código: Next.js"))
        #expect(!galileo.user.contains("Site novo"))
        #expect(!galileo.user.contains("Sem projeto que combine"))

        let task = try #require(try await harness.allTasks().first)
        #expect(task.project == loja.id)
        #expect(task.details == proximaDetails)
        withExtendedLifetime(repo) {}
        await harness.service.stop()
    }

    @Test("Gerar de novo leva os detalhes guardados na tarefa e o que o Proxima e o Kepler concluíram")
    func regenerateKeepsHandoffs() async throws {
        let harness = try FlowHarness([
            .json(taskReply(summary: "Pedido da Ana para trocar o banner", details: proximaDetails)),
            .json(taskReply(summary: "Projeto Loja pela Ana", details: nil)),
            .json(galileoReply()),
            .json(galileoReply()),
        ])
        let (_, repo) = try await harness.addRepositoryProject()
        try await harness.startPipeline()
        await harness.service.publish(makeMessageEvent("Troca o banner da home pra arte nova?"))
        try await eventually { try await harness.allTasks().first?.status == .promptReady }
        let task = try #require(try await harness.allTasks().first)

        #expect(isOK(await harness.service.handle(.regeneratePrompt(task: task.id))))
        try await harness.waitForDecision(of: "galileo", count: 2)
        let again = try #require(harness.provider.requests.last)
        #expect(again.system.contains("Você é o Galileo"))
        #expect(again.user.contains(proximaDetails))
        #expect(again.user.contains(#"{"agente":"Proxima","decisao":"task","resumo":"Pedido da Ana para trocar o banner"},{"agente":"Kepler","decisao":"task","resumo":"Projeto Loja pela Ana"}"#))
        // A decisão anterior do próprio Galileo não volta como "decisão anterior".
        #expect(!again.user.contains(#""agente":"Galileo""#))
        withExtendedLifetime(repo) {}
        await harness.service.stop()
    }
}

@Suite("Detalhes da tarefa e contexto da cadeia no prompt")
struct HandoffPromptTests {
    @Test("Sem detalhes próprios, ficam os da tarefa recebida; os próprios vão numa linha, cortados em 400")
    func handedOn() {
        let received = TaskDraft(title: "Trocar banner", details: "Ana pediu a arte nova")
        #expect(TaskDraft(title: "Trocar banner").handedOn(from: received).details == "Ana pediu a arte nova")
        #expect(TaskDraft(title: "Trocar banner", details: "   ").handedOn(from: received).details == "Ana pediu a arte nova")
        #expect(TaskDraft(title: "Trocar banner", details: "Cliente\nreclamou").handedOn(from: received).details == "Cliente reclamou")
        #expect(TaskDraft(title: "Trocar banner").handedOn(from: nil).details == nil)
        // Mover ou mesclar outra tarefa não leva os detalhes da que chegou.
        #expect(TaskDraft(title: "Mover", replaces: [UUID()]).handedOn(from: received).details == nil)
        let long = TaskDraft(title: "Trocar banner", details: String(repeating: "a", count: 500)).handedOn(from: nil)
        #expect(long.details == String(repeating: "a", count: TaskDraft.detailsLimit) + "…")
    }

    @Test("Evento gravado antes do campo abre sem detalhes; com eles, o JSON os leva")
    func decodesOldDrafts() throws {
        let old = #"{"title":"Enviar orçamento","needsCode":false,"sourceMessageIDs":["MSG1"]}"#
        let draft = try JSONDecoder().decode(TaskDraft.self, from: Data(old.utf8))
        #expect(draft.details == nil)
        let encoded = try OrbitaJSON.promptString(TaskDraft(title: "Enviar", details: "Ana pediu"))
        #expect(encoded.contains(#""details":"Ana pediu""#))
    }

    @Test("A linha do projeto diz se ele tem código, nunca o caminho do repositório")
    func projectCodeMarker() {
        let projects = [
            Project(name: "Loja", repositoryPath: "~/Dev/loja", stack: "Next.js"),
            Project(name: "App", repositoryPath: "~/Dev/app"),
            Project(name: "Eventos"),
        ]
        let user = testAssembler.user(for: makeMessageEvent(), context: PromptContext(projects: projects), now: testDate)
        #expect(user.contains("- Loja | código: Next.js\n"))
        #expect(user.contains("- App | código: sim\n"))
        #expect(user.contains("- Eventos\n"))
        #expect(!user.contains("~/Dev"))
        #expect(user.contains("Sem projeto que combine"))
    }

    @Test("Resumo de agente anterior vai como dado, numa linha e cortado em 200 caracteres")
    func handoffClipped() {
        let event = OrbitEvent(emitter: .agent(AgentID("proxima")), payload: .task(TaskDraft(title: "Ver")), createdAt: testDate)
        let context = PromptContext(handoffs: [
            .init(agent: "Proxima", verdict: .task, summary: "<b>linha\n" + String(repeating: "r", count: 300)),
        ])
        let user = testAssembler.user(for: event, context: context, now: testDate)
        #expect(user.contains("&lt;b&gt;linha " + String(repeating: "r", count: 191) + "…"))
        #expect(!user.contains(String(repeating: "r", count: 192)))
        // Fica dentro dos dados não confiáveis.
        let data = user.components(separatedBy: "<dados_nao_confiaveis>").last ?? ""
        #expect(data.contains("decisoes_anteriores"))
    }
}
