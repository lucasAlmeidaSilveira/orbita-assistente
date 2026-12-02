import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

private let production = "120363000000000001@g.us"

private func draugr() -> AgentManifest {
    AgentManifest(
        id: AgentID("draugr"), planet: "Draugr", planetMeaning: "Orbita um pulsar", role: "Radar de urgências",
        summary: "Avisa atrasos.", orbit: .comunicacao, trigger: .event(.message),
        sources: [SourceRef(source: .whatsapp)], filters: [.chat(production), .keyword("atraso")],
        sensitivity: .conservative, model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), autonomy: .observe,
        permissions: [.readMessages, .notify, .createTasks], outputs: [.alert, .task],
        createdAt: .distantPast, updatedAt: .distantPast
    )
}

private let kepler = AgentManifest(
    id: AgentID("kepler"), planet: "Kepler", planetMeaning: "", role: "Organizador", summary: "", orbit: .projetos,
    trigger: .event(.task), model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"),
    permissions: [.createTasks], outputs: [.task], createdAt: .distantPast, updatedAt: .distantPast
)

@Suite("Lançar · textos")
struct LaunchPresentationTests {
    private let presentation = LaunchPresentation(
        chats: [ChatSummary(id: production, name: "Produção", isGroup: true)], agents: [kepler]
    )

    @Test("As linhas do manifesto com os textos do design")
    func rows() {
        let manifest = draugr()
        let toKepler = [Trajectory(from: .agent(manifest.id), to: kepler.id, carries: [.task])]
        #expect(presentation.value(of: .source, in: manifest) == "WhatsApp · Grupo Produção")
        #expect(presentation.value(of: .trigger, in: manifest) == "Cada nova mensagem")
        #expect(presentation.value(of: .model, in: manifest) == "Claude Haiku")
        #expect(presentation.value(of: .output, in: manifest, connections: toKepler) == "Notificação + tarefa → Kepler")
        #expect(presentation.value(of: .autonomy, in: manifest) == "Observar (só leitura)")
        #expect(presentation.value(of: .filter, in: manifest) == "Sensibilidade · Conservador · “atraso”")
        #expect(!presentation.isPending(.source, in: manifest))

        var unknown = manifest
        unknown.filters = []
        #expect(LaunchPresentation.asked(.filter, "Sensibilidade · Equilibrado") == "Sensibilidade · ?")
        #expect(LaunchPresentation.asked(.output, "Notificação") == "Notificação · ?")
        #expect(LaunchPresentation.asked(.source, "WhatsApp · ?") == "WhatsApp · ?")
        let named = LaunchPresentation(chats: [ChatSummary(id: "1@g.us", name: "Grupo Produção", isGroup: true)], agents: [])
        #expect(named.chatTitle("1@g.us") == "Grupo Produção")
        #expect(presentation.value(of: .source, in: unknown) == "WhatsApp · ?")
        #expect(presentation.isPending(.source, in: unknown))
    }

    @Test("Estado da linha: problema, pergunta, deduzindo, deduzido e definido; corrigido à mão não volta a deduzido")
    func states() {
        func state(_ field: ManifestField, hasDraft: Bool = true, thinking: Bool = false, issues: [ManifestIssue] = [],
                   userDefined: Set<ManifestField> = []) -> ManifestFieldRow.State {
            LaunchPresentation.state(
                of: field, hasDraft: hasDraft, isThinking: thinking, inferred: [.name, .model], asking: [.source],
                userDefined: userDefined, issues: issues
            )
        }
        #expect(state(.role, issues: [ManifestIssue(field: "summary", message: "Longo")]) == .problem("Longo"))
        #expect(state(.source) == .answer)
        #expect(state(.role, hasDraft: false, thinking: true) == .inferring)
        #expect(state(.name) == .inferred)
        #expect(state(.name, userDefined: [.name]) == .defined)
        #expect(state(.role) == .defined)
    }

    @Test("Permissões em frases, sempre com o que não pode")
    func permissions() {
        #expect(presentation.allowed(draugr()) == ["Ler mensagens do grupo Produção", "Criar tarefas e notificações"])
        #expect(LaunchPresentation.denied == ["Enviar mensagens ou ler outras conversas"])
        #expect(LaunchPresentation.howItWorks(draugr()) == nil)
        #expect(LaunchPresentation.howItWorks(kepler)?.hasPrefix("Organiza tarefas") == true)
    }

    @Test("O teste vira widget: lista com etiqueta pela urgência, quem, quando e o que virou")
    func testWidget() throws {
        let zone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let tuesday = Date(timeIntervalSince1970: 1_796_051_520) // terça, 1º/12/2026 15:12 em São Paulo
        let message = IncomingMessage(
            id: "1", chat: production, chatName: "Produção", isGroup: true, sender: "x", senderName: "Thiago",
            text: "A impressora 2 parou de novo", sentAt: tuesday
        )
        let previews = [
            PreviewItem(message: message, verdict: .alert, detail: "Impressora parada", urgency: .urgent),
            PreviewItem(message: message, verdict: .ignored, detail: "Não é urgência"),
        ]
        let items = presentation.testItems(previews, timeZone: zone)
        #expect(items.map(\.tag) == ["URGENTE", "IGNORADA"])
        #expect(items[0].title == "“A impressora 2 parou de novo”")
        #expect(items[0].detail?.hasPrefix("Thiago · ") == true)
        #expect(items[0].detail?.hasSuffix(" · virou aviso") == true)
        #expect(items[1].detail?.hasSuffix(" · não é urgência") == true)
        #expect(WidgetText.isMuted(tag: items[1].tag))
        #expect(!WidgetText.isMuted(tag: items[0].tag))

        let widget = presentation.testWidget(draugr(), items: previews, days: 7, timeZone: zone)
        #expect(widget == .stack([.list(title: "Draugr · Grupo Produção · TESTE · 7 DIAS", items: items)]))
        #expect(presentation.testWidget(draugr(), items: [], days: 7) == .stack([.list(title: "Draugr · Grupo Produção · TESTE · 7 DIAS", items: [])]))

        // Quem recebe tarefas: o título da tarefa; quem e quando vêm da origem, se ela veio.
        let replayed = presentation.testItems([
            PreviewItem(message: nil, task: TaskDraft(title: "Ligar para o Carlos", projectHint: "Loja"), verdict: .task, detail: "Loja"),
            PreviewItem(message: message, task: TaskDraft(title: "Trocar a impressora"), verdict: .task, detail: "Loja"),
        ], timeZone: zone)
        #expect(replayed[0] == ListItem(title: "“Ligar para o Carlos”", detail: "Loja · virou tarefa", tag: "TAREFA"))
        #expect(replayed[1].title == "“Trocar a impressora”")
        #expect(replayed[1].detail?.hasPrefix("Thiago · ") == true)
        var organizer = draugr()
        organizer.trigger = .event(.task)
        #expect(presentation.testTitle(organizer) == "Draugr · Tarefas dos agentes")
        #expect(presentation.emptyTestText(organizer, days: 7) == "Nenhuma tarefa publicada pelos agentes nos últimos 7 dias: o teste conta como feito.")
        #expect(LaunchPresentation.moment(tuesday, timeZone: zone).range(of: #"^[a-zçáéíóú]{3} \d{2}:\d{2}$"#, options: .regularExpression) != nil)
        #expect(presentation.testTitle(draugr()) == "Draugr · Grupo Produção")
        #expect(presentation.emptyTestText(draugr(), days: 7) == "Nenhuma mensagem nos últimos 7 dias em Grupo Produção.")
    }
}
