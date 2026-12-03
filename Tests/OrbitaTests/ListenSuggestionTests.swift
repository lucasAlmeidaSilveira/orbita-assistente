import Foundation
import Testing
import OrbitaCore
@testable import Orbita

private let carlos: ContactID = "5511900000004@s.whatsapp.net"
private let marina: ContactID = "5511900000005@s.whatsapp.net"
private let grupo: ContactID = "120363000000000001@g.us"
private let moment = Date(timeIntervalSince1970: 1_796_212_800)

private func chat(_ id: ContactID, _ name: String, daysAgo: Double?, isGroup: Bool = false) -> ChatSummary {
    ChatSummary(id: id, name: name, isGroup: isGroup, lastMessageAt: daysAgo.map { moment.addingTimeInterval(-$0 * 86_400) })
}

private func pick(
    _ chats: [ChatSummary], projects: [Project], listening: Set<ContactID> = [], blocked: Set<ContactID> = [],
    dismissed: Set<ContactID> = []
) -> ListenSuggestion? {
    ListenSuggestion.pick(
        chats: chats, projects: projects, isListening: listening.contains, isBlocked: blocked.contains,
        isDismissed: dismissed.contains, now: moment
    )
}

@Suite("Lume sugere: escutar Fulano")
struct ListenSuggestionTests {
    private let loja = Project(name: "Loja", people: [carlos, grupo])

    @Test("Sugere a pessoa de um projeto que o agente não escuta nem bloqueia e que falou nos últimos 7 dias")
    func suggestsProjectPerson() {
        let suggestion = pick([chat(carlos, "Carlos (fornecedor)", daysAgo: 2)], projects: [loja])
        #expect(suggestion == ListenSuggestion(contact: carlos, name: "Carlos (fornecedor)", project: "Loja"))
        #expect(suggestion?.text == "Carlos (fornecedor) está no projeto Loja e vocês conversaram esta semana. Escutar também?")
        #expect(suggestion?.shortName == "Carlos")
    }

    @Test("Não sugere quem já é escutado, quem está bloqueado, quem não está em projeto, grupo, nem quem falou há mais de 7 dias")
    func whoIsLeftOut() {
        let recent = [chat(carlos, "Carlos", daysAgo: 1)]
        #expect(pick(recent, projects: [loja], listening: [carlos]) == nil)
        #expect(pick(recent, projects: [loja], blocked: [carlos]) == nil)
        #expect(pick(recent, projects: [loja], dismissed: [carlos]) == nil)
        #expect(pick(recent, projects: [Project(name: "Loja", people: [marina])]) == nil)
        #expect(pick(recent, projects: []) == nil)
        // O grupo está no projeto, mas "Fulano" é pessoa.
        #expect(pick([chat(grupo, "Clientes VIP", daysAgo: 1, isGroup: true)], projects: [loja]) == nil)
        #expect(pick([chat(carlos, "Carlos", daysAgo: 7.5)], projects: [loja]) == nil)
        #expect(pick([chat(carlos, "Carlos", daysAgo: 6.9)], projects: [loja]) != nil)
        // Sem hora da última mensagem não dá para dizer que falou esta semana.
        #expect(pick([chat(carlos, "Carlos", daysAgo: nil)], projects: [loja]) == nil)
    }

    @Test("Uma sugestão por vez: a de quem falou por último")
    func mostRecentFirst() {
        let both = Project(name: "Site novo", people: [carlos, marina])
        let chats = [chat(carlos, "Carlos", daysAgo: 3), chat(marina, "Marina", daysAgo: 1)]
        #expect(pick(chats, projects: [both])?.contact == marina)
        #expect(pick(chats, projects: [both], dismissed: [marina])?.contact == carlos)
    }

    @Test("“Agora não” guarda a sugestão por 7 dias, por agente, sem gravar o número da pessoa")
    func dismissalRests() {
        let memory = SuggestionDismissals.inMemory()
        let proxima = AgentID("proxima"), draugr = AgentID("draugr")
        #expect(!memory.isDismissed(carlos, for: proxima, now: moment))

        memory.dismiss(carlos, for: proxima, now: moment)
        #expect(memory.isDismissed(carlos, for: proxima, now: moment.addingTimeInterval(6.9 * 86_400)))
        #expect(!memory.isDismissed(carlos, for: proxima, now: moment.addingTimeInterval(7.1 * 86_400)))
        #expect(!memory.isDismissed(carlos, for: draugr, now: moment))
        #expect(!memory.isDismissed(marina, for: proxima, now: moment))

        #expect(memory.storedKeys.count == 1)
        #expect(memory.storedKeys.allSatisfy { !$0.contains("5511900000004") && $0.count == 64 })

        // O que venceu sai da lista quando outra sugestão é dispensada.
        memory.dismiss(marina, for: proxima, now: moment.addingTimeInterval(8 * 86_400))
        #expect(memory.storedKeys.count == 1)
    }
}

@MainActor
@Suite("Lume sugere na configuração do agente")
struct ListenSuggestionModelTests {
    private func loaded(
        _ sample: DemoSystem = .design, memory: SuggestionDismissals = .inMemory(), now: @escaping () -> Date = { Date() }
    ) async -> (AgentConfigModel, CountingClient) {
        let client = CountingClient(DemoRuntimeClient(sample: sample))
        let model = AgentConfigModel(
            agent: sample.agents[0], client: client, previewDelay: .milliseconds(10), dismissals: memory, now: now
        )
        await model.load()
        return (model, client)
    }

    /// Conta os pedidos que a tela faz, para provar que a sugestão não pede nada a mais.
    final class CountingClient: RuntimeClient, @unchecked Sendable {
        private let inner: DemoRuntimeClient
        private let lock = NSLock()
        private var seen: [String] = []

        init(_ inner: DemoRuntimeClient) { self.inner = inner }

        var requests: [String] { lock.withLock { seen } }

        func send(_ request: RuntimeRequest) async throws -> RuntimeResponse {
            lock.withLock { seen.append(String(describing: request).prefix { $0 != "(" }.description) }
            return try await inner.send(request)
        }

        func subscribe() async throws -> AsyncStream<RuntimeUpdate> { try await inner.subscribe() }
    }

    @Test("Com a demonstração: sugere o Carlos, da Loja; Escutar liga a conversa no rascunho e o cartão some")
    func acceptListens() async throws {
        let (model, client) = await loaded()
        let suggestion = try #require(model.suggestion)
        #expect(suggestion.name == "Carlos (fornecedor)")
        #expect(suggestion.project == "Loja")
        #expect(!model.isListening(suggestion.contact))

        let before = client.requests
        model.acceptSuggestion()
        #expect(model.isListening(suggestion.contact))
        #expect(model.hasChanges)
        #expect(model.suggestion == nil)
        // Aceitar só mexe no rascunho: nenhum pedido ao Helper, e nada perto de um modelo.
        #expect(client.requests == before)
    }

    @Test("Agora não: o cartão some, continua sumido ao reabrir a tela e volta depois de 7 dias")
    func dismissRests() async throws {
        let memory = SuggestionDismissals.inMemory()
        let today = Date()
        let (model, _) = await loaded(memory: memory, now: { today })
        let contact = try #require(model.suggestion?.contact)
        model.dismissSuggestion()
        #expect(model.suggestion == nil)
        #expect(!model.isListening(contact))
        #expect(!model.hasChanges)

        let (reopened, _) = await loaded(memory: memory, now: { today.addingTimeInterval(3600) })
        #expect(reopened.suggestion == nil)

        // Sete dias depois a pessoa precisa ter falado de novo para a sugestão voltar.
        var later = DemoSystem.design
        later.chats = later.chats.map {
            $0.id == contact ? ChatSummary(id: $0.id, name: $0.name, isGroup: false, lastMessageAt: today.addingTimeInterval(7.5 * 86_400)) : $0
        }
        let (stale, _) = await loaded(memory: memory, now: { today.addingTimeInterval(8 * 86_400) })
        #expect(stale.suggestion == nil)
        let (again, _) = await loaded(later, memory: memory, now: { today.addingTimeInterval(8 * 86_400) })
        #expect(again.suggestion?.contact == contact)
    }

    @Test("A busca na lista não muda a sugestão, e sem WhatsApp conectado não há sugestão")
    func searchAndConnection() async throws {
        let (model, _) = await loaded()
        let suggestion = try #require(model.suggestion)
        model.search = "Thiago"
        await eventually { model.contacts.allSatisfy { $0.name.contains("Thiago") } }
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.suggestion == suggestion)

        var offline = DemoSystem.design
        offline.whatsapp = WhatsAppStatus(state: .disconnected)
        let (other, _) = await loaded(offline)
        #expect(other.suggestion == nil)
    }

    @Test("Desligar a escuta de alguém do projeto vale como Agora não: a pessoa não vira sugestão em seguida")
    func turningOffIsADismissal() async throws {
        let memory = SuggestionDismissals.inMemory()
        let today = Date()
        // A Ana é escutada, está na Loja e falou hoje: desligada, seria a sugestão seguinte.
        var sample = DemoSystem.design
        sample.chats = sample.chats.map {
            $0.name == "Ana" ? ChatSummary(id: $0.id, name: $0.name, isGroup: false, lastMessageAt: today) : $0
        }
        let (model, _) = await loaded(sample, memory: memory, now: { today })
        let ana = try #require(sample.chats.first { $0.name == "Ana" }?.id)
        #expect(model.isListening(ana))
        #expect(model.suggestion?.name == "Carlos (fornecedor)")

        model.setListening(ana, false)
        #expect(!model.isListening(ana))
        #expect(model.suggestion?.name == "Carlos (fornecedor)")
        model.dismissSuggestion()
        #expect(model.suggestion == nil)

        // Continua valendo ao reabrir a tela, e deixa de valer depois de 7 dias.
        #expect(memory.isDismissed(ana, for: sample.agents[0].id, now: today.addingTimeInterval(86_400)))
        #expect(!memory.isDismissed(ana, for: sample.agents[0].id, now: today.addingTimeInterval(8 * 86_400)))
    }

    @Test("Quem está bloqueado ou saiu do projeto não é sugerido")
    func blockedOrOutOfProject() async throws {
        let (model, _) = await loaded()
        let contact = try #require(model.suggestion?.contact)
        model.setBlocked(contact, true)
        #expect(model.suggestion == nil)
        model.setBlocked(contact, false)
        #expect(model.suggestion?.contact == contact)

        var loja = try #require(model.projects.first { $0.name == "Loja" })
        loja.people.removeAll { $0 == contact }
        model.saveProject(loja)
        #expect(model.suggestion == nil)
    }
}
