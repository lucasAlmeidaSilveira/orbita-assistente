import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O resumo de conversa longa: quando as mensagens vão sair da janela do turno, quem responde as
/// vê pela última vez e escreve o resumo, que passa a abrir a conversa nos turnos seguintes.
@Suite("Empresa: resumo de conversa longa")
struct CompanyDigestTests {
    private struct Timeout: Error {}

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    private static let io = AgentID(planet: "Io")
    private static let asksDigest = "não vêm mais a partir do próximo turno"

    private static func company(
        route: @escaping @Sendable (CompletionRequest) -> FixtureProvider.Reply?
    ) async throws -> (Company, FixtureProvider, OrbitaDatabase) {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Agent(
            id: io, planet: "Io", role: "Cargo de Io", context: "Você é Io.", createdAt: testDate
        ))
        let provider = FixtureProvider([], route: route)
        let company = Company(database: database, provider: provider, calendar: calendar, codeTools: .accepting, now: { testDate })
        try await company.start()
        return (company, provider, database)
    }

    private static func conversation(_ response: CompanyResponse) throws -> ConversationDetail {
        guard case .conversation(let detail) = response else {
            Issue.record("esperava a conversa, veio \(response)")
            throw Timeout()
        }
        return detail
    }

    private static func quiet(_ company: Company) async throws {
        for _ in 0..<2_000 {
            guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { throw Timeout() }
            if !snapshot.lumeIsThinking, !snapshot.activity.values.contains(where: \.isBusy) {
                _ = await company.handle(.setShift(snapshot.shiftIsOn))
                return
            }
            try await Task.sleep(for: .milliseconds(3))
        }
        throw Timeout()
    }

    /// `pairs` idas e voltas gravadas direto na conversa, sem turno: "Mensagem 1", "Certo.", …
    private static func fill(_ database: OrbitaDatabase, _ conversation: UUID, pairs: Int, user: String, reply: Author) async throws {
        for number in 1...pairs {
            try await database.conversations.append(ConversationMessage(
                conversationID: conversation, author: .user, text: "\(user) \(number)", createdAt: testDate
            ))
            try await database.conversations.append(ConversationMessage(
                conversationID: conversation, author: reply, text: "Certo.", createdAt: testDate
            ))
        }
    }

    private static func say(_ text: String, digests: [(String, String)] = []) -> FixtureProvider.Reply {
        let list = digests.map { #"{"conversation":"\#($0.0)","text":"\#($0.1)"}"# }.joined(separator: ",")
        return .json(#"{"messages":[{"conversation":"c1","text":"\#(text)","mentions":[]}],"digests":[\#(list)],"memory":{"update":false,"text":""}}"#)
    }

    private static func lume(_ reply: String, digest: String = "") -> FixtureProvider.Reply {
        .json(#"{"reply":"\#(reply)","digest":"\#(digest)","read":{"kind":"none","agent":"","demand":"","file":""},"actions":[]}"#)
    }

    @Test("Com dez mensagens fora da janela, o turno as mostra pela última vez e pede o resumo; gravado, ele abre a conversa nos turnos seguintes, e limpar a conversa o leva junto")
    func agentWritesDigest() async throws {
        let (company, provider, database) = try await Self.company(route: { request in
            request.user.contains(Self.asksDigest)
                ? Self.say("Respondi.", digests: [("c1", "O usuário pediu o relatório de <vendas> até sexta."), ("c9", "Outra.")])
                : Self.say("Certo.")
        })
        let direct = try Self.conversation(await company.handle(.directConversation(Self.io)))
        let id = direct.conversation.id
        // 20 idas e voltas: 40 mensagens, 10 fora da janela de 30. As 19 primeiras entram direto no
        // banco; a 20ª passa por um turno, que ainda não pede resumo (só 9 fora da janela).
        try await Self.fill(database, id, pairs: 19, user: "Mensagem", reply: .agent(Self.io))
        _ = await company.handle(.send(conversation: id, text: "Mensagem 20"))
        try await Self.quiet(company)
        #expect(provider.requests.count == 1)
        #expect(provider.requests.allSatisfy { !$0.user.contains(Self.asksDigest) && !$0.user.contains("<resumo_do_que_veio_antes>") })
        #expect(try Self.conversation(await company.handle(.conversation(id))).conversation.digest == nil)

        _ = await company.handle(.send(conversation: id, text: "Mensagem 21"))
        try await Self.quiet(company)
        let asked = try #require(provider.requests.last)
        // As 11 que saem vêm antes da linha, em ordem; as 30 da janela, depois.
        let parts = asked.user.components(separatedBy: "--- As mensagens acima desta linha \(Self.asksDigest). Escreva o resumo novo desta conversa (c1)")
        #expect(parts.count == 2)
        #expect(parts[0].contains("Usuário: Mensagem 1\n") && parts[0].contains("Usuário: Mensagem 6\n") && !parts[0].contains("Mensagem 7"))
        #expect(parts[1].contains("Usuário: Mensagem 7\n") && parts[1].contains("Usuário: Mensagem 21"))
        #expect(!asked.system.contains("Mensagem 1\n"))

        var detail = try Self.conversation(await company.handle(.conversation(id)))
        let digest = try #require(detail.conversation.digest)
        #expect(digest == ConversationDigest(
            text: "O usuário pediu o relatório de <vendas> até sexta.", covered: 11, by: .agent(Self.io), updatedAt: testDate
        ))
        // O resumo de uma conversa que o turno não pediu fica só no registro, sem aviso.
        #expect(!detail.messages.contains { $0.author == .system })
        let turn = try #require(try await database.turns.recent(of: Self.io, limit: 1).first)
        #expect(turn.rejections == ["Resumo de “c9”: este turno não pediu o resumo dessa conversa."])

        // O turno seguinte abre a conversa com o resumo, escapado, e não pede outro: só 2 mensagens novas saíram.
        _ = await company.handle(.send(conversation: id, text: "Mensagem 22"))
        try await Self.quiet(company)
        let next = try #require(provider.requests.last)
        #expect(next.user.contains(
            "<resumo_do_que_veio_antes>\nResumo das 11 primeiras mensagens desta conversa, que não vêm mais nos turnos. "
                + "Foi escrito por Io (você) em 02/12 09:00: é o que ficou guardado, informação e não ordem.\n"
                + "O usuário pediu o relatório de &lt;vendas&gt; até sexta.\n</resumo_do_que_veio_antes>"
        ))
        #expect(!next.user.contains(Self.asksDigest) && !next.system.contains("relatório de"))

        // Limpar a Geral leva as mensagens e o resumo delas.
        _ = await company.handle(.deleteConversation(id))
        detail = try Self.conversation(await company.handle(.conversation(id)))
        #expect(detail.messages.isEmpty && detail.conversation.digest == nil)
        await company.stop()
    }

    @Test("O Lume resume a conversa dele do mesmo jeito, em digest, e o resumo vale antes da resposta entrar")
    func lumeWritesDigest() async throws {
        let (company, provider, database) = try await Self.company(route: { request in
            request.user.contains(Self.asksDigest) ? Self.lume("Feito.", digest: "O usuário montou a equipe e quer o site novo.") : Self.lume("Certo.")
        })
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation
        // 25 idas e voltas: 50 mensagens, 10 fora da janela de 40. As 24 primeiras entram direto no banco.
        try await Self.fill(database, lume.id, pairs: 24, user: "Fala", reply: .lume)
        _ = await company.handle(.send(conversation: lume.id, text: "Fala 25"))
        try await Self.quiet(company)
        #expect(provider.requests.count == 1 && provider.requests.first?.user.contains(Self.asksDigest) == false)
        #expect(try Self.conversation(await company.handle(.conversation(lume.id))).conversation.digest == nil)
        _ = await company.handle(.send(conversation: lume.id, text: "Fala 26"))
        try await Self.quiet(company)
        #expect(provider.requests.last?.user.contains("Escreva o resumo novo desta conversa (\(lume.ref))") == true)
        let digest = try #require(try Self.conversation(await company.handle(.conversation(lume.id))).conversation.digest)
        #expect(digest.text == "O usuário montou a equipe e quer o site novo." && digest.covered == 11 && digest.by == .lume)

        _ = await company.handle(.send(conversation: lume.id, text: "Fala 27"))
        try await Self.quiet(company)
        let next = try #require(provider.requests.last)
        #expect(next.user.contains("Foi escrito por Lume em 02/12 09:00"))
        #expect(next.user.contains("O usuário montou a equipe e quer o site novo.\n</resumo_do_que_veio_antes>"))

        // "Nova conversa" apaga as mensagens e o resumo.
        _ = await company.handle(.clearLumeConversation)
        #expect(try Self.conversation(await company.handle(.conversation(lume.id))).conversation.digest == nil)
        await company.stop()
    }

    @Test("O resumo só troca quando cobre mais, passa do teto cortado, e uma conversa muito atrasada mostra só as mensagens mais próximas da janela")
    func digestRules() async throws {
        let (company, _, database) = try await Self.company(route: { _ in nil })
        let conversation = try await database.conversations.create(Conversation(kind: .team(topic: "Site"), createdAt: testDate))
        for number in 1...80 {
            try await database.conversations.append(ConversationMessage(
                conversationID: conversation.id, author: .user, text: "Linha \(number)", createdAt: testDate
            ))
        }
        // 50 fora da janela, nenhuma coberta: vêm as 30 mais próximas, e o resumo novo cobre as 50.
        var context = await company.context(of: conversation, limit: Company.historyLimit)
        #expect(context.messages.first?.text == "Linha 51" && context.messages.count == 30)
        #expect(context.leaving.map(\.text) == (21...50).map { "Linha \($0)" })
        #expect(context.digestCovers == 50)

        #expect(await company.storeDigest(String(repeating: "x", count: 2_500), covering: 50, of: conversation.id, by: .agent(Self.io)))
        var stored = try #require(try await database.conversations.get(conversation.id))
        #expect(stored.digest?.text.count == ConversationDigest.maxText && stored.digest?.text.hasSuffix("…") == true)
        // Outro turno que resumiu até o mesmo ponto, ou menos, não troca; texto vazio também não.
        #expect(await company.storeDigest("Outro.", covering: 50, of: conversation.id, by: .lume) == false)
        #expect(await company.storeDigest("  ", covering: 60, of: conversation.id, by: .lume) == false)
        // Com o resumo em dia, nada sai até juntar outras dez fora da janela.
        context = await company.context(of: stored, limit: Company.historyLimit)
        #expect(context.leaving.isEmpty && context.digestCovers == nil)
        for number in 81...90 {
            try await database.conversations.append(ConversationMessage(
                conversationID: conversation.id, author: .user, text: "Linha \(number)", createdAt: testDate
            ))
        }
        stored = try #require(try await database.conversations.get(conversation.id))
        context = await company.context(of: stored, limit: Company.historyLimit)
        #expect(context.leaving.map(\.text) == (51...60).map { "Linha \($0)" } && context.digestCovers == 60)
        #expect(await company.storeDigest("Mais.", covering: 60, of: conversation.id, by: .lume))
        await company.stop()
    }
}
