import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Empresa: textos de estado")
struct CompanyPresentationTests {
    @Test("Todo estado de agente tem texto, com o símbolo na frente")
    func activity() {
        #expect(CompanyPresentation.activity(.idle).text == "○ EM ESPERA")
        #expect(CompanyPresentation.activity(.working).text == "● TRABALHANDO")
        // Quem espera a vez de rodar não aparece como trabalhando, nem com a cor de quem roda.
        #expect(CompanyPresentation.activity(.queued).text == "◌ NA FILA")
        #expect(CompanyPresentation.activity(.queued).tone == .quiet)
        #expect(CompanyPresentation.activity(.working).tone == .active)
        #expect(CompanyPresentation.spokenActivity(.queued) == "na fila")
        #expect(CompanyPresentation.memberState(.queued, needsUser: true).text == "◌ NA FILA")
        #expect(AgentActivity.queued.isBusy && AgentActivity.working.isBusy && !AgentActivity.idle.isBusy)
        #expect(CompanyPresentation.activity(.holding(1)).text == "◐ 1 GUARDADA")
        #expect(CompanyPresentation.activity(.holding(3)).text == "◐ 3 GUARDADAS")
        #expect(CompanyPresentation.activity(.failing("Sem login.")).text == "✕ FALHOU")
        #expect(CompanyPresentation.activity(.failing("Sem login.")).tone == .danger)
        #expect(CompanyPresentation.spokenActivity(.holding(3)) == "3 guardadas")
    }

    @Test("O expediente diz o estado e quantas pendências estão guardadas")
    func shift() {
        #expect(CompanyPresentation.shiftLabel(isOn: true, held: 4) == "EXPEDIENTE LIGADO")
        #expect(CompanyPresentation.shiftLabel(isOn: false, held: 0) == "EXPEDIENTE DESLIGADO")
        #expect(CompanyPresentation.shiftLabel(isOn: false, held: 1) == "EXPEDIENTE DESLIGADO · 1 GUARDADA")
        #expect(CompanyPresentation.shiftLabel(isOn: false, held: 12) == "EXPEDIENTE DESLIGADO · 12 GUARDADAS")
        #expect(CompanyPresentation.shiftTip(isOn: false, held: 2).hasSuffix("Há 2 pendências guardadas."))
    }

    @Test("A proposta diz o que é, o estado e o texto inteiro que ela põe")
    func proposal() {
        let draft = AgentDraft(planet: "Calisto", role: "Revisão", context: "Você é a Calisto.", skills: [.code])
        #expect(CompanyPresentation.proposalKind(.createAgent(draft)) == "PROPOSTA · NOVO AGENTE")
        #expect(CompanyPresentation.proposalState(.approved).text == "● APROVADA")
        #expect(CompanyPresentation.proposalState(.approved, automatic: true).text == "● APROVADA SEM VOCÊ")
        #expect(CompanyPresentation.proposalKind(.editManual("Somos diretos.")) == "PROPOSTA · MANUAL DA EMPRESA")
        #expect(CompanyPresentation.proposalText(.editAgent(AgentID("calisto"), draft))?.text == "Você é a Calisto.")
        #expect(CompanyPresentation.proposalText(.editManual("Somos diretos."))?.label == "Manual")
        let texts = [Proposal.State.pending, .approved, .rejected, .expired, .failed].map { CompanyPresentation.proposalState($0).text }
        #expect(texts == ["◐ ESPERA VOCÊ", "● APROVADA", "○ RECUSADA", "○ NÃO VALE MAIS", "✕ NÃO DEU"])
    }

    @Test("A hora de uma fala sai curta hoje e com o dia nos outros dias")
    func time() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 10, minute: 30)))
        let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 4)))
        let yesterday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 18, minute: 45)))
        #expect(CompanyPresentation.time(morning, now: now, calendar: calendar) == "09:04")
        #expect(CompanyPresentation.time(yesterday, now: now, calendar: calendar) == "04/12 18:45")
    }

    @Test("O texto de uma fala mantém as quebras de linha e desenha negrito e código")
    func rich() {
        let text = CompanyPresentation.rich("Três **problemas**:\n- um;\n- dois com `código`.")
        #expect(String(text.characters) == "Três problemas:\n- um;\n- dois com código.")
        #expect(text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        #expect(text.runs.contains { $0.inlinePresentationIntent == .code })
    }

    @Test("Quem pede você mostra isso na barra lateral, menos durante um turno ou depois de uma falha")
    func memberState() {
        #expect(CompanyPresentation.memberState(.idle, needsUser: true).text == "◐ PEDE VOCÊ")
        #expect(CompanyPresentation.memberState(.holding(2), needsUser: true).text == "◐ PEDE VOCÊ")
        #expect(CompanyPresentation.memberState(.working, needsUser: true).text == "● TRABALHANDO")
        #expect(CompanyPresentation.memberState(.failing("x"), needsUser: true).text == "✕ FALHOU")
        #expect(CompanyPresentation.memberState(.holding(2), needsUser: false).text == "◐ 2 GUARDADAS")
    }

    @Test("Com as demandas que ocupam o agente, a linha diz com o que ele está; parado e sem nenhuma, está livre")
    func memberWork() {
        func demand(_ number: Int) -> Demand {
            Demand(number: number, title: "Demanda \(number)", origin: .user, assignee: AgentID("io"), state: .inProgress, conversationID: UUID())
        }
        let one = [demand(46)], three = [demand(46), demand(47), demand(51)]
        #expect(CompanyPresentation.memberWork([]) == nil)
        #expect(CompanyPresentation.memberWork(one) == "d46")
        #expect(CompanyPresentation.memberWork(three) == "d46 +2")

        #expect(CompanyPresentation.memberState(.working, needsUser: false, work: one).text == "● TRABALHANDO · d46")
        #expect(CompanyPresentation.memberState(.queued, needsUser: true, work: three).text == "◌ NA FILA · d46 +2")
        // Parado com demanda na mão não está livre: espera um colega ou a vez.
        #expect(CompanyPresentation.memberState(.idle, needsUser: false, work: one).text == "○ EM ESPERA · d46")
        #expect(CompanyPresentation.memberState(.idle, needsUser: true, work: one).text == "◐ PEDE VOCÊ · d46")
        // Sem nenhuma: livre só quem está parado e não espera o usuário.
        let free = CompanyPresentation.memberState(.idle, needsUser: false, work: [])
        #expect(free.text == "○ LIVRE" && free.tone == .quiet)
        #expect(CompanyPresentation.memberState(.idle, needsUser: true, work: []).text == "◐ PEDE VOCÊ")
        #expect(CompanyPresentation.memberState(.working, needsUser: false, work: []).text == "● TRABALHANDO")
        #expect(CompanyPresentation.memberState(.holding(2), needsUser: false, work: []).text == "◐ 2 GUARDADAS")
        // Sem `work`, o estado puro: é o que o céu mostra.
        #expect(CompanyPresentation.memberState(.idle, needsUser: false).text == "○ EM ESPERA")

        #expect(CompanyPresentation.spokenMemberState(.idle, needsUser: false, work: []) == "livre")
        #expect(CompanyPresentation.spokenMemberState(.working, needsUser: false, work: one) == "trabalhando, na demanda d46")
        #expect(CompanyPresentation.spokenMemberState(.idle, needsUser: false, work: three) == "em espera, na demanda d46 e em mais 2")
        #expect(CompanyPresentation.spokenMemberState(.idle, needsUser: true, work: [demand(46), demand(47)]) == "pede você, na demanda d46 e em mais 1")
    }

    @Test("Todo estado de demanda tem texto, e só urgente e alta chamam atenção")
    func demand() throws {
        let texts = Demand.State.allCases.map { CompanyPresentation.demandState($0).text }
        #expect(texts == ["○ NOVA", "○ NA FILA", "● EM ANDAMENTO", "◐ PEDE VOCÊ", "● CONCLUÍDA", "✕ DESCARTADA"])
        #expect(CompanyPresentation.demandState(.needsYou).tone == .attention)
        #expect(CompanyPresentation.priorityTone(.urgent) == .danger)
        #expect(CompanyPresentation.priorityTone(.high) == .attention)
        #expect(CompanyPresentation.priorityTone(.normal) == .quiet)
        #expect(CompanyPresentation.priorityTone(.low) == .quiet)
        #expect(CompanyPresentation.origin(.user) { _ in nil } == "Você")
        #expect(CompanyPresentation.origin(.lume) { _ in nil } == "Lume")
        #expect(CompanyPresentation.origin(.agent(AgentID("io"))) { _ in "Io" } == "Io")
        #expect(CompanyPresentation.origin(.agent(AgentID("io"))) { _ in nil } == "io")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 10, minute: 30)))
        let opened = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 12)))
        let demand = Demand(number: 4, title: "Lume cria agentes vagos", origin: .user, conversationID: UUID(), createdAt: opened)
        #expect(CompanyPresentation.demandLine(demand, now: now, calendar: calendar) == "d4 · aberta 09:12")
    }

    @Test("A diferença de um contexto mostra o que sai e o que entra, e junta de volta os dois textos")
    func diff() {
        let before = "Você é o Io.\nResponda curto."
        let after = "Você é o Io.\nResponda curto e com exemplo."
        let parts = CompanyPresentation.diff(before: before, after: after)
        #expect(parts.filter { $0.change != .added }.map(\.text).joined() == before)
        #expect(parts.filter { $0.change != .removed }.map(\.text).joined() == after)
        #expect(parts.contains(CompanyPresentation.DiffPart("curto.", .removed)))
        #expect(parts.first == CompanyPresentation.DiffPart("Você é o Io.\nResponda ", .same))
        #expect(CompanyPresentation.spokenDiff(before: before, after: after) == "sai: curto.; entra: curto e com exemplo.")
        #expect(CompanyPresentation.diff(before: "igual", after: "igual") == [CompanyPresentation.DiffPart("igual", .same)])
        #expect(CompanyPresentation.diff(before: "", after: "novo") == [CompanyPresentation.DiffPart("novo", .added)])
        #expect(CompanyPresentation.spokenDiff(before: "igual", after: "igual").isEmpty)
        let drawn = CompanyPresentation.diffText(before: before, after: after)
        #expect(drawn.runs.contains { $0.strikethroughStyle == .single })
        #expect(String(drawn.characters).contains("curto.curto e com exemplo."))
    }

    @Test("O @ de alguém da equipe sai em destaque, sem pintar o começo de outro nome")
    func mentions() {
        let text = CompanyPresentation.rich("@Titã, olha isto. @io também. @Iolanda não é da equipe.", mentions: ["Titã", "Io"])
        let painted = text.runs.filter { $0.foregroundColor == Tokens.Colors.accent }.map { String(text[$0.range].characters) }
        #expect(painted == ["@Titã", "@io"])
        #expect(CompanyPresentation.rich("@Titã", mentions: []).runs.allSatisfy { $0.foregroundColor == nil })
    }

    @Test("O @ em andamento no fim do campo sugere quem chamar e é trocado pelo nome escolhido")
    func mentionCompletion() {
        #expect(CompanyPresentation.mentionQuery(in: "Oi @") == "")
        #expect(CompanyPresentation.mentionQuery(in: "Oi @ti") == "ti")
        #expect(CompanyPresentation.mentionQuery(in: "@Io") == "Io")
        #expect(CompanyPresentation.mentionQuery(in: "Oi @Titã, olha") == nil)
        #expect(CompanyPresentation.mentionQuery(in: "lucas@exemplo") == nil)
        #expect(CompanyPresentation.mentionQuery(in: "sem arroba") == nil)
        let names = ["Ceres", "Titã", "Io", "Europa"]
        #expect(CompanyPresentation.mentionMatches("", in: names) == names)
        #expect(CompanyPresentation.mentionMatches("tita", in: names) == ["Titã"])
        #expect(CompanyPresentation.mentionMatches("E", in: names) == ["Europa"])
        #expect(CompanyPresentation.mentionMatches("x", in: names).isEmpty)
        #expect(CompanyPresentation.completingMention(in: "Oi @ti", with: "Titã") == "Oi @Titã ")
        #expect(CompanyPresentation.completingMention(in: "Oi @Titã, olha", with: "Io") == "Oi @Titã, olha")
        #expect(CompanyPresentation.writing([]) == nil)
        #expect(CompanyPresentation.writing(["Titã"]) == "Titã está escrevendo")
        #expect(CompanyPresentation.writing(["Titã", "Io", "Ceres"]) == "Titã, Io e Ceres estão escrevendo")
        #expect(CompanyPresentation.writing([], queued: ["Io"]) == "Io está na fila")
        #expect(CompanyPresentation.writing([], queued: ["Io", "Ceres"]) == "Io e Ceres estão na fila")
        #expect(CompanyPresentation.writing(["Titã"], queued: ["Io"]) == "Titã está escrevendo · Io está na fila")
    }

    @Test("O cartão de código diz, por parte, quem faz, o repositório com a branch, o que muda, como testa e a rede; os PRs aparecem na demanda com o estado")
    func code() {
        let io = AgentID("io"), tita = AgentID("tita")
        let part = CodePart(agent: io, repository: "orbita", summary: "Troca o atalho.", plan: "1. Trocar.", testing: "Scripts/test.sh", sites: ["api.exemplo.com"])
        let lines = CompanyPresentation.codeLines(part, place: "orbita → branch orbita/io/d4", agent: "Io")
        #expect(lines.map(\.label) == ["Quem faz", "Repositório", "O que muda", "Como testa", "Rede"])
        #expect(lines.map(\.text) == ["Io", "orbita → branch orbita/io/d4", "Troca o atalho.", "Scripts/test.sh", "Registros de pacotes e api.exemplo.com"])
        #expect(CompanyPresentation.codeLines(CodePart(agent: io, repository: "orbita", summary: "x"), place: "", agent: "Io").map(\.text) == ["Io", "orbita", "x", "", "Só os registros de pacotes"])
        let change = CodeChange(parts: [part])
        #expect(CompanyPresentation.proposalKind(.code(change)) == "PROPOSTA · ALTERAÇÃO DE CÓDIGO")
        #expect(CompanyPresentation.proposalText(.code(change))?.text == "1. Trocar.")
        let name: (AgentID) -> String = { $0 == io ? "Io" : "Titã" }
        #expect(CompanyPresentation.codeFooter(change, name: name) == "Aprovado, Io trabalha na branch, faz commit e abre o PR. O merge é seu.")

        // Várias partes: um lugar por parte, os planos com o repositório e o pé que diz que valem juntas.
        let site = CodePart(agent: tita, repository: "site", summary: "Ajuda.", plan: "1. Escrever.", testing: "pnpm test")
        let both = CodeChange(parts: [part, site])
        let proposal = Proposal(
            conversationID: UUID(), author: .agent(io), kind: .code(both), title: "Atalho",
            detail: "orbita → branch orbita/io/d4\nsite → branch orbita/tita/d4"
        )
        #expect(CompanyPresentation.codePlaces(proposal) == ["orbita → branch orbita/io/d4", "site → branch orbita/tita/d4"])
        #expect(CompanyPresentation.proposalText(.code(both))?.label == "Planos")
        #expect(CompanyPresentation.proposalText(.code(both))?.text == "orbita\n1. Trocar.\n\nsite\n1. Escrever.")
        #expect(CompanyPresentation.codeFooter(both, name: name)
            == "Aprovado, as 2 partes valem juntas: Io e Titã trabalham cada repositório na sua branch, com commit e um PR por repositório. Os merges são seus.")

        var request = PullRequestRef(url: "https://github.com/dono/orbita/pull/12", number: 12, branch: "orbita/io/d4", repository: "orbita")
        #expect(CompanyPresentation.pullRequest(request) == ("◐ PR #12 · ABERTO", .attention))
        var demand = Demand(number: 4, title: "Atalho", origin: .user, conversationID: UUID(), createdAt: Date())
        #expect(!CompanyPresentation.demandLine(demand).contains("PR"))
        demand.store(request)
        #expect(CompanyPresentation.demandLine(demand).hasSuffix(" · PR #12 aberto"))
        #expect(CompanyPresentation.pullRequestsTag(demand.pullRequests) == ("◐ PR #12 · ABERTO", .attention))
        let other = PullRequestRef(url: "https://github.com/dono/site/pull/3", number: 3, branch: "orbita/tita/d4", repository: "site")
        demand.store(other)
        #expect(CompanyPresentation.demandLine(demand).hasSuffix(" · PRs #12 e #3 abertos"))
        #expect(CompanyPresentation.pullRequestsTag(demand.pullRequests) == ("◐ 2 PRS · 2 ABERTOS", .attention))
        request.state = .merged
        demand.store(request)
        #expect(CompanyPresentation.pullRequests(demand.pullRequests) == "2 PRs: 1 aberto, 1 aceito")
        #expect(CompanyPresentation.pullRequestsTag(demand.pullRequests) == ("◐ 2 PRS · 1 ABERTO", .attention))
        var done = other
        done.state = .merged
        demand.store(done)
        #expect(CompanyPresentation.pullRequestsTag(demand.pullRequests) == ("● 2 PRS · ACEITOS", .active))
        #expect(CompanyPresentation.pullRequests(demand.pullRequests) == "PRs #12 e #3 aceitos")
        #expect(CompanyPresentation.pullRequest(request) == ("● PR #12 · ACEITO", .active))
        request.state = .closed
        request.number = nil
        #expect(CompanyPresentation.pullRequest(request) == ("○ PR · FECHADO", .quiet))
    }

    @Test("Quem trabalha numa demanda: o responsável primeiro, depois quem entrou na conversa dela, sem repetir; sem ninguém, vazio")
    func demandAgents() {
        let saturno = Agent(id: AgentID("saturno"), planet: "Saturno", role: "Tech lead", context: "…", color: .amber)
        let marte = Agent(id: AgentID("marte"), planet: "Marte", role: "Backend", context: "…", color: .cyan)
        let netuno = Agent(id: AgentID("netuno"), planet: "Netuno", role: "Banco", context: "…", color: .violet)
        let talk = Conversation(kind: .team(topic: "Aviso de incidente"), participants: [saturno.id, netuno.id, marte.id, AgentID("saiu")])
        let demand = Demand(number: 4, title: "Aviso de incidente", origin: .user, assignee: marte.id, conversationID: talk.id)
        let snapshot = CompanySnapshot(agents: [saturno, marte, netuno], conversations: [ConversationSummary(conversation: talk)], demands: [demand])
        // Quem saiu da equipe não aparece.
        #expect(CompanyPresentation.demandAgents(demand, in: snapshot).map(\.planet) == ["Marte", "Saturno", "Netuno"])
        var loose = demand
        loose.assignee = nil
        #expect(CompanyPresentation.demandAgents(loose, in: snapshot).map(\.planet) == ["Saturno", "Netuno", "Marte"])
        let alone = Demand(number: 5, title: "Sem conversa no retrato", origin: .user, conversationID: UUID())
        #expect(CompanyPresentation.demandAgents(alone, in: snapshot).isEmpty)
    }

    @Test("O WhatsApp nos Ajustes: o estado em frase, o número sem mostrar inteiro, quem escuta e a transcrição com o motivo")
    func whatsapp() {
        let now = Date(timeIntervalSince1970: 1_796_212_800)
        #expect(CompanyPresentation.maskedNumber("5511987654342:12@s.whatsapp.net") == "+55 11 •••• ••42")
        #expect(CompanyPresentation.maskedNumber("Lucas") == nil && CompanyPresentation.maskedNumber(nil) == nil)
        let connected = WhatsAppStatus(state: .connected, me: "5511987654342@s.whatsapp.net", lastSyncAt: now.addingTimeInterval(-200))
        #expect(CompanyPresentation.whatsappTitle(connected) == "Conectado como dispositivo vinculado")
        #expect(CompanyPresentation.whatsappDetail(connected, now: now) == "+55 11 •••• ••42 · somente leitura · sincronizado há 3 min")
        #expect(CompanyPresentation.whatsappDetail(WhatsAppStatus(state: .connected), now: now) == "somente leitura")
        #expect(CompanyPresentation.whatsappTitle(WhatsAppStatus(state: .waitingForQR)) == "Aponte o WhatsApp do celular para o código")
        #expect(CompanyPresentation.whatsappDetail(WhatsAppStatus(state: .disconnected)).contains("somente leitura"))
        #expect(CompanyPresentation.elapsed(since: now.addingTimeInterval(-30), now: now) == "há 30 s")
        #expect(CompanyPresentation.elapsed(since: now.addingTimeInterval(-7_300), now: now) == "há 2 h")
        #expect(CompanyPresentation.elapsed(since: now.addingTimeInterval(-200_000), now: now) == "há 2 d")

        #expect(CompanyPresentation.chatKind(isGroup: true, participants: 7) == "grupo · 7 pessoas")
        #expect(CompanyPresentation.chatKind(isGroup: true) == "grupo")
        #expect(CompanyPresentation.chatKind(isGroup: false, participants: 2) == "pessoa")
        #expect(CompanyPresentation.retention(1) == "1 dia" && CompanyPresentation.retention(14) == "14 dias")

        let group = ListenedChat(id: "g@g.us", name: "Grupo da obra", isGroup: true)
        let other = ListenedChat(id: "h@g.us", name: "Clientes", isGroup: true)
        let europa = Agent(id: AgentID("europa"), planet: "Europa", role: "Demandas", context: "Você é a Europa.", skills: [.readWhatsApp], listen: [group, other])
        let io = Agent(id: AgentID("io"), planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.code])
        var calisto = europa
        calisto.planet = "Calisto"
        calisto.listen = [group]
        #expect(CompanyPresentation.listeners([io]) == nil)
        #expect(CompanyPresentation.listeners([europa, io, calisto]) == "Europa escuta 2 conversas · Calisto escuta 1 conversa")

        #expect(CompanyPresentation.transcriptionDetail(.ready, isOn: true) == "Áudios das conversas escutadas viram texto neste Mac, antes de o agente ler")
        let denied = TranscriptionStatus(state: .denied, reason: "A permissão de fala foi negada.")
        #expect(CompanyPresentation.transcriptionDetail(denied, isOn: false) == "A permissão de fala foi negada.")
        #expect(CompanyPresentation.transcriptionDetail(denied, isOn: true) == "Ligada, mas parada. A permissão de fala foi negada.")
        #expect(CompanyPresentation.transcriptionDetail(TranscriptionStatus(state: .needsPermission), isOn: false).hasSuffix("ao ligar, o macOS pede a permissão de fala"))
        #expect(!CompanyPresentation.canToggleTranscription(denied, isOn: false))
        #expect(CompanyPresentation.canToggleTranscription(denied, isOn: true))
        #expect(CompanyPresentation.canToggleTranscription(TranscriptionStatus(state: .needsPermission), isOn: false))
    }

    @Test("A demanda que nasceu no WhatsApp diz de onde veio, e a rotina aparece em palavras")
    func quoteAndRoutine() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let now = Date(timeIntervalSince1970: 1_796_212_800)
        var quote = DemandQuote(
            messageID: "A1", chat: "g@g.us", chatName: "Grupo da obra", isGroup: true, senderName: "João",
            text: "Preciso do orçamento até sexta", sentAt: now.addingTimeInterval(-600)
        )
        #expect(CompanyPresentation.quoteHeader(quote, now: now, calendar: calendar) == "PEDIDO NO WHATSAPP · GRUPO DA OBRA · JOÃO · 08:50")
        var demand = Demand(number: 2, title: "Orçamento", origin: .agent(AgentID("europa")), conversationID: UUID(), quote: quote, createdAt: now)
        #expect(CompanyPresentation.demandLine(demand, now: now, calendar: calendar) == "d2 · aberta 09:00 · do WhatsApp (Grupo da obra)")
        quote.isGroup = false
        quote.chatName = "João"
        demand.quote = quote
        #expect(CompanyPresentation.quoteHeader(quote, now: now, calendar: calendar) == "PEDIDO NO WHATSAPP · JOÃO · 08:50")
        #expect(CompanyPresentation.demandLine(demand, now: now, calendar: calendar) == "d2 · aberta 09:00 · do WhatsApp (João)")

        #expect(CompanyPresentation.routine(nil) == "Sem rotina")
        #expect(CompanyPresentation.routine("0 9 * * 1-5") == "Dias úteis às 09:00")
        #expect(CompanyPresentation.routine("0 9,18 * * *") == "No horário 0 9,18 * * *")
        #expect(CompanyPresentation.shiftStart(nil) == "Não liga sozinho")
        #expect(CompanyPresentation.shiftStart("0 8 * * 1-5") == "Dias úteis às 08:00")
        #expect(CompanyPresentation.minuteChoices(including: 30).count == 12)
        #expect(CompanyPresentation.minuteChoices(including: 17) == [0, 5, 10, 15, 17, 20, 25, 30, 35, 40, 45, 50, 55])
        #expect(CompanyPresentation.twoDigits(7) == "07" && CompanyPresentation.twoDigits(17) == "17")
    }

    @Test("A faixa do agente diz o que espera você: o tipo e o lugar da proposta, e por que a demanda parou")
    func askLine() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 10, minute: 30)))
        let opened = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 14)))
        let io = Agent(id: AgentID("io"), planet: "Io", role: "Desenvolvimento", context: "…", color: .cyan)

        let reviewTalk = Conversation(kind: .team(topic: "Revisar o contexto do Io"))
        let review = Demand(number: 3, title: "Revisar o contexto do Io", origin: .user, assignee: io.id, state: .needsYou, conversationID: reviewTalk.id, createdAt: opened)
        let question = Proposal(
            conversationID: reviewTalk.id, demandID: review.id, author: .agent(io.id), kind: .decision("Vale para todos?"),
            title: "Decisão", detail: "Vale para todos?", createdAt: opened
        )
        let direct = Conversation(kind: .direct(io.id))
        let code = Proposal(
            conversationID: direct.id, author: .agent(io.id), kind: .code(CodeChange(parts: [CodePart(agent: io.id, repository: "orbita", summary: "Muda o prompt")])),
            title: "Lume cria agentes vagos", detail: "orbita → branch orbita/io/d1", createdAt: opened
        )
        let askedTalk = Conversation(kind: .team(topic: "Trocar a fonte"))
        let asked = Demand(number: 8, title: "Trocar a fonte", origin: .user, assignee: io.id, state: .needsYou, conversationID: askedTalk.id, createdAt: opened)
        let answeredTalk = Conversation(kind: .team(topic: "Publicar a página"))
        let answered = Demand(number: 9, title: "Publicar a página", origin: .user, assignee: io.id, state: .needsYou, conversationID: answeredTalk.id, createdAt: opened)
        var merge = Demand(number: 6, title: "Corrigir o atalho", origin: .user, assignee: io.id, state: .needsYou, conversationID: UUID(), createdAt: opened)
        merge.store(PullRequestRef(url: "https://github.com/lucas/orbita/pull/12", number: 12, branch: "orbita/io/d6"))
        let snapshot = CompanySnapshot(
            agents: [io],
            conversations: [
                ConversationSummary(conversation: reviewTalk),
                ConversationSummary(conversation: direct),
                ConversationSummary(conversation: askedTalk, lastAuthor: .agent(io.id), lastText: "Qual das duas fontes?"),
                ConversationSummary(conversation: answeredTalk, lastAuthor: .user, lastText: "Pode publicar."),
            ],
            proposals: [question, code], demands: [review, asked, answered, merge]
        )
        func line(_ ask: AgentAsk) -> CompanyPresentation.AskLine {
            CompanyPresentation.askLine(ask, in: snapshot, now: now, calendar: calendar)
        }

        // Na decisão, a pergunta é o título; a segunda linha diz a demanda, a conversa e a hora.
        let decision = line(.proposal(question))
        #expect(decision.id == question.id)
        #expect(decision.tag == "DECISÃO")
        #expect(decision.title == "Vale para todos?")
        #expect(decision.detail == "d3 · # Revisar o contexto do Io · 09:14")
        #expect(decision.action == "Responder")
        #expect(decision.spoken == "Proposta de decisão: Vale para todos?, em conversa Revisar o contexto do Io")

        let change = line(.proposal(code))
        #expect(change.tag == "ALTERAÇÃO DE CÓDIGO")
        #expect(change.title == "Lume cria agentes vagos")
        #expect(change.detail == "conversa com Io · 09:14")

        // A demanda diz por que parou: o PR que espera a revisão (e o clique abre a revisão dele), a
        // última fala, ou só quando abriu (a última fala é sua: não é ela que espera você).
        #expect(line(.demand(merge)).tag == "d6")
        #expect(line(.demand(merge)).detail == "PR #12 aberto · espera a sua revisão")
        #expect(line(.demand(merge)).action == "Revisar PR")
        #expect(line(.demand(merge)).hint == "Abre a revisão do PR")
        #expect(line(.demand(merge)).spoken == "Demanda 6, Corrigir o atalho, pede você. PR #12 aberto, espera a sua revisão")
        #expect(line(.demand(asked)).detail == "Io: Qual das duas fontes?")
        #expect(line(.demand(asked)).action == "Abrir conversa")
        #expect(line(.demand(asked)).hint == "Abre a conversa")
        #expect(line(.demand(answered)).detail == "d9 · aberta 09:14")

        #expect(CompanyPresentation.asksTitle(1) == "◐ Esperando você")
        #expect(CompanyPresentation.asksTitle(3) == "◐ Esperando você (3)")
        #expect(CompanyPresentation.place(of: Conversation(kind: .lume)) { _ in nil } == "conversa com o Lume")
        #expect(CompanyPresentation.place(of: nil) { _ in nil } == "a conversa")
        // A Geral e a de assunto sem título dizem só com quem; a com título, o título.
        let general = Conversation(kind: .direct(AgentID("io")))
        let untitled = Conversation(kind: .direct(AgentID("io")), isGeneral: false)
        let titled = Conversation(kind: .direct(AgentID("io")), title: "Férias", isGeneral: false)
        #expect(CompanyPresentation.place(of: general) { _ in "Io" } == "conversa com Io")
        #expect(CompanyPresentation.place(of: untitled) { _ in "Io" } == "conversa com Io")
        #expect(CompanyPresentation.place(of: titled) { _ in "Io" } == "“Férias” com Io")
    }
}
