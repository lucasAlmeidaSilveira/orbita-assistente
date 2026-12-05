import Foundation
import Testing
import OrbitaCore
@testable import Orbita

@Suite("Empresa: casca da janela")
struct CompanyShellTests {
    @Test("Sem --demo o app é a empresa; --demo=empresa abre a de mentira e a tela pedida; --demo sozinho segue na casca antiga")
    func launchOptions() {
        let real = LaunchOptions(arguments: [])
        #expect(real.usesLegacyShell == false)
        #expect(real.companyDemo == nil)
        #expect(real.companyRoute == .lume)

        let demo = LaunchOptions(arguments: ["--demo=empresa", "--screen=ficha:tita", "--scroll=fim", "--lume=Oi"])
        #expect(demo.usesLegacyShell == false)
        #expect(demo.companyDemo == .team)
        #expect(demo.companyRoute == .agent(AgentID("tita"), .ficha))
        #expect(demo.scroll == "fim")
        #expect(demo.lume == ["Oi"])

        #expect(LaunchOptions(arguments: ["--demo=empresa-vazia", "--screen=ajustes"]).companyRoute == .settings)
        #expect(LaunchOptions(arguments: ["--demo=empresa-vazia"]).companyDemo == .empty)
        #expect(LaunchOptions(arguments: ["--demo=empresa", "--screen=agente:io"]).companyRoute == .agent(AgentID("io"), .chat))

        #expect(LaunchOptions(arguments: ["--demo=empresa", "--screen=demandas"]).companyRoute == .demands)
        #expect(LaunchOptions(arguments: ["--demo=empresa", "--screen=propostas"]).companyRoute == .proposals)
        #expect(LaunchOptions(arguments: ["--demo=empresa", "--screen=nova-conversa"]).companyRoute == .newConversation)
        // A conversa é pedida pelo número: a tela abre quando o retrato a traz.
        let talk = LaunchOptions(arguments: ["--demo=empresa", "--screen=conversa:3"])
        #expect(talk.companyConversation == 3)
        #expect(talk.companyRoute == .lume)
        #expect(real.companyConversation == nil)

        let legacy = LaunchOptions(arguments: ["--demo=cheio", "--screen=modelos"])
        #expect(legacy.usesLegacyShell)
        #expect(legacy.companyDemo == nil)
        #expect(legacy.route == .modelos)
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
