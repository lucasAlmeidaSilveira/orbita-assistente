import Foundation
import Testing
import OrbitaCore
@testable import Orbita

@Suite("Empresa: casca da janela")
struct CompanyShellTests {
    @Test("Sem --demo o app é a empresa de verdade; --demo abre a de mentira e a tela pedida")
    func launchOptions() {
        let real = LaunchOptions(arguments: [])
        #expect(real.demo == nil)
        #expect(real.route == .lume)

        let demo = LaunchOptions(arguments: ["--demo=empresa", "--screen=ficha:tita", "--scroll=fim", "--lume=Oi"])
        #expect(demo.demo == .team)
        #expect(demo.route == .agent(AgentID("tita"), .ficha))
        #expect(demo.scroll == "fim")
        #expect(demo.lume == ["Oi"])
        // `--demo` sozinho, ou com um nome que não existe, é a equipe do desenho.
        #expect(LaunchOptions(arguments: ["--demo"]).demo == .team)
        #expect(LaunchOptions(arguments: ["--demo=cheio"]).demo == .team)

        #expect(LaunchOptions(arguments: ["--demo=empresa-vazia", "--screen=ajustes"]).route == .settings)
        #expect(LaunchOptions(arguments: ["--demo=empresa-vazia"]).demo == .empty)
        #expect(LaunchOptions(arguments: ["--demo", "--screen=agente:io"]).route == .agent(AgentID("io"), .chat))

        #expect(LaunchOptions(arguments: ["--demo", "--screen=demandas"]).route == .demands)
        #expect(LaunchOptions(arguments: ["--demo", "--screen=propostas"]).route == .proposals)
        #expect(LaunchOptions(arguments: ["--demo", "--screen=nova-conversa"]).route == .newConversation)
        // A conversa é pedida pelo número: a tela abre quando o retrato a traz.
        let talk = LaunchOptions(arguments: ["--demo", "--screen=conversa:3"])
        #expect(talk.conversation == 3)
        #expect(talk.route == .lume)
        #expect(real.conversation == nil)
        // Uma tela que não existe mais cai no Lume.
        #expect(LaunchOptions(arguments: ["--demo", "--screen=modelos"]).route == .lume)
    }

    @Test("Cada conversa abre na tela dela: a do Lume, a direta na aba do agente, a de equipe")
    @MainActor
    func routeToConversation() {
        let team = Conversation(kind: .team(topic: "Ícone"))
        #expect(CompanyShell.route(to: Conversation(kind: .lume)) == .lume)
        #expect(CompanyShell.route(to: Conversation(kind: .direct(AgentID("io")))) == .agent(AgentID("io"), .chat))
        #expect(CompanyShell.route(to: team) == .conversation(team.id))
        #expect(CompanyRoute.conversation(team.id).agent == nil)
    }

    @Test("A ficha em edição segue o Helper sem edição, guarda a edição com ela e só aceita a memória que o agente reescreveu")
    func fichaDraft() {
        let saved = Agent(id: AgentID("tita"), planet: "Titã", role: "Prompts", context: "Você é a Titã.", memory: "a")
        var draft = FichaDraft(saved)
        #expect(draft.isDirty == false)

        // Sem edição: o que o Helper manda vale.
        var renamed = saved
        renamed.role = "Engenharia de prompt"
        renamed.version += 1
        draft.follow(renamed)
        #expect(draft.agent.role == "Engenharia de prompt")
        #expect(draft.isDirty == false)

        // Com edição: a memória nova do agente entra (a versão não subiu) e a edição fica.
        draft.agent.context = "Você é a Titã, engenheira de prompt."
        var remembered = renamed
        remembered.memory = "b"
        draft.follow(remembered)
        #expect(draft.agent.memory == "b")
        #expect(draft.agent.context == "Você é a Titã, engenheira de prompt.")
        #expect(draft.isDirty)
        #expect(draft.isStale(against: remembered) == false)

        // Se você mexeu na memória, a do agente não pisa na sua.
        draft.agent.memory = "minha"
        var again = remembered
        again.memory = "c"
        draft.follow(again)
        #expect(draft.agent.memory == "minha")

        // A ficha mudou por outro caminho (uma proposta aprovada): a edição fica e a tela avisa.
        var approved = again
        approved.role = "Revisão"
        approved.version += 1
        draft.follow(approved)
        #expect(draft.agent.role == "Engenharia de prompt")
        #expect(draft.isStale(against: approved))
    }
}
