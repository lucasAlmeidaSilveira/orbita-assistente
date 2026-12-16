import SwiftUI
import OrbitaCore

extension PlanetColor {
    /// Luz, cor e sombra da esfera desta cor.
    public var sphereColors: [Color] {
        switch self {
        case .cyan: Tokens.Spheres.cyan
        case .violet: Tokens.Spheres.violet
        case .green: Tokens.Spheres.green
        case .amber: Tokens.Spheres.amber
        }
    }

    /// A cor do nome e do brilho.
    public var tint: Color { sphereColors[1] }

    /// O nome da cor, para o seletor da ficha e o VoiceOver.
    public var label: String {
        switch self {
        case .cyan: "Ciano"
        case .violet: "Violeta"
        case .green: "Verde"
        case .amber: "Âmbar"
        }
    }
}

/// Os textos da empresa que mais de uma tela usa. Todo estado tem texto além da cor.
public enum CompanyPresentation {
    public enum Tone: Sendable, Equatable {
        case quiet, active, attention, danger

        public var color: Color {
            switch self {
            case .quiet: Tokens.Colors.textMuted
            case .active: Tokens.Colors.accent
            case .attention: Tokens.Colors.attention
            case .danger: Tokens.Colors.danger
            }
        }
    }

    /// "● TRABALHANDO", "◌ NA FILA", "○ EM ESPERA", "◐ 3 GUARDADAS", "✕ FALHOU". A cor de destaque
    /// fica só para quem roda agora: quem espera a vez aparece apagado.
    public static func activity(_ activity: AgentActivity) -> (text: String, tone: Tone) {
        switch activity {
        case .idle: ("○ EM ESPERA", .quiet)
        case .working: ("● TRABALHANDO", .active)
        case .queued: ("◌ NA FILA", .quiet)
        case .holding(let count): (count == 1 ? "◐ 1 GUARDADA" : "◐ \(count) GUARDADAS", .attention)
        case .failing: ("✕ FALHOU", .danger)
        }
    }

    /// O estado falado, sem o símbolo: "trabalhando".
    public static func spokenActivity(_ activity: AgentActivity) -> String {
        String(Self.activity(activity).text.dropFirst(2)).lowercased()
    }

    /// O estado de um agente na barra lateral. Quem tem proposta ou demanda esperando o usuário
    /// mostra "◐ PEDE VOCÊ", a não ser que esteja num turno ou tenha falhado.
    ///
    /// Com `work` (as demandas que ocupam o agente, de `CompanySnapshot.work(of:)`), o estado diz
    /// também com o que ele está: "● TRABALHANDO · d46", "◌ NA FILA · d46 +2". Parado e sem
    /// nenhuma, é "○ LIVRE" em vez de "○ EM ESPERA". Sem `work`, só o estado, como no céu.
    public static func memberState(_ activity: AgentActivity, needsUser: Bool, work: [Demand]? = nil) -> (text: String, tone: Tone) {
        let state: (text: String, tone: Tone) = switch activity {
        case .idle, .holding:
            needsUser ? ("◐ PEDE VOCÊ", .attention) : Self.activity(activity)
        case .working, .queued, .failing:
            Self.activity(activity)
        }
        guard let work else { return state }
        if let load = memberWork(work) { return ("\(state.text) · \(load)", state.tone) }
        if case .idle = activity, !needsUser { return ("○ LIVRE", .quiet) }
        return state
    }

    /// "d46", ou "d46 +2" com mais de uma: as demandas que ocupam o agente. `nil` sem nenhuma.
    public static func memberWork(_ work: [Demand]) -> String? {
        guard let first = work.first else { return nil }
        return work.count == 1 ? first.ref : "\(first.ref) +\(work.count - 1)"
    }

    /// O estado falado, com a demanda por extenso: "trabalhando, na demanda d46 e em mais 2", "livre".
    public static func spokenMemberState(_ activity: AgentActivity, needsUser: Bool, work: [Demand]) -> String {
        // Sem demanda, o estado é o da linha ("livre"); com ela, o estado puro e a demanda por extenso.
        let state = String(memberState(activity, needsUser: needsUser, work: work.isEmpty ? [] : nil).text.dropFirst(2)).lowercased()
        guard let first = work.first else { return state }
        let rest = work.count - 1
        return "\(state), na demanda \(first.ref)" + (rest == 0 ? "" : rest == 1 ? " e em mais 1" : " e em mais \(rest)")
    }

    // MARK: Demandas

    public static func demandState(_ state: Demand.State) -> (text: String, tone: Tone) {
        switch state {
        case .new: ("○ NOVA", .attention)
        case .queued: ("○ NA FILA", .quiet)
        case .inProgress: ("● EM ANDAMENTO", .active)
        case .needsYou: ("◐ PEDE VOCÊ", .attention)
        case .done: ("● CONCLUÍDA", .quiet)
        case .discarded: ("✕ DESCARTADA", .quiet)
        }
    }

    /// A cor do selo da prioridade: só urgente e alta chamam atenção.
    public static func priorityTone(_ priority: Demand.Priority) -> Tone {
        switch priority {
        case .urgent: .danger
        case .high: .attention
        case .normal, .low: .quiet
        }
    }

    /// Quem criou, como a tela diz: "Você", "Lume" ou o nome do agente.
    public static func origin(_ author: Author, name: (AgentID) -> String?) -> String {
        switch author {
        case .user: "Você"
        case .lume: "Lume"
        case .system: "Órbita"
        case .agent(let id): name(id) ?? id.rawValue
        }
    }

    /// "d4 · aberta 09:12", com os PRs e a revisão do colega, quando há.
    public static func demandLine(
        _ demand: Demand, now: Date = Date(), calendar: Calendar = .current, name: (AgentID) -> String? = { _ in nil }
    ) -> String {
        var line = "\(demand.ref) · aberta \(time(demand.createdAt, now: now, calendar: calendar))"
        if let quote = demand.quote { line += " · do WhatsApp (\(quote.place))" }
        if let requests = pullRequests(demand.pullRequests) { line += " · \(requests)" }
        if let review = review(demand.review, name: name) { line += " · \(review)" }
        return line
    }

    /// A revisão do colega numa frase: "em revisão por Titã", "revisada por Titã" ou "Titã pediu
    /// mudanças". `nil` sem revisão, ou quando ela não saiu.
    public static func review(_ review: DemandReview?, name: (AgentID) -> String?) -> String? {
        guard let review else { return nil }
        let reviewer = name(review.reviewer) ?? review.reviewer.rawValue
        switch review.state {
        case .waiting: return "em revisão por \(reviewer)"
        case .approved: return "revisada por \(reviewer)"
        case .changes: return "\(reviewer) pediu mudanças"
        case .skipped: return nil
        }
    }

    /// Os PRs de uma demanda numa frase: "PR #12 aberto", "PRs #12 e #13 abertos", "3 PRs: 2 abertos,
    /// 1 aceito". `nil` sem nenhum.
    public static func pullRequests(_ requests: [PullRequestRef]) -> String? {
        guard let first = requests.first else { return nil }
        if requests.count == 1 { return "\(first.title) \(first.state.label)" }
        func plural(_ state: PullRequestRef.State) -> String { state.label + "s" }
        let states = Set(requests.map(\.state))
        if states.count == 1 {
            let numbers = requests.compactMap(\.number).map { "#\($0)" }
            guard numbers.count == requests.count else { return "\(requests.count) PRs \(plural(first.state))" }
            return "PRs \(list(numbers)) \(plural(first.state))"
        }
        let counts = [PullRequestRef.State.open, .merged, .closed].compactMap { state -> String? in
            let count = requests.filter { $0.state == state }.count
            return count == 0 ? nil : "\(count) \(count == 1 ? state.label : plural(state))"
        }
        return "\(requests.count) PRs: \(counts.joined(separator: ", "))"
    }

    /// "a", "a e b", "a, b e c".
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " e " + items[items.count - 1]
    }

    /// Quem trabalha numa demanda, para a coluna do quadro: o responsável primeiro e depois cada
    /// agente que entrou na conversa dela (falou ou foi chamado com @), na ordem em que entrou.
    public static func demandAgents(_ demand: Demand, in snapshot: CompanySnapshot) -> [Agent] {
        let participants = snapshot.conversations.first { $0.id == demand.conversationID }?.conversation.participants ?? []
        var ids: [AgentID] = demand.assignee.map { [$0] } ?? []
        for id in participants where !ids.contains(id) { ids.append(id) }
        return ids.compactMap(snapshot.agent)
    }

    // MARK: O que espera o usuário

    /// Uma linha da faixa "Esperando você" da página do agente: o selo, o título, a segunda linha,
    /// o que o clique faz e a frase do VoiceOver.
    public struct AskLine: Identifiable, Hashable, Sendable {
        public let id: UUID
        /// "D6" na demanda; o tipo na proposta ("DECISÃO").
        public let tag: String
        public let title: String
        public let detail: String
        /// "Responder" na proposta, "Abrir conversa" na demanda, "Revisar PR" na demanda com um PR aberto.
        public let action: String
        public let spoken: String
        /// O que o clique faz, para o VoiceOver.
        public var hint = "Abre a conversa"
    }

    /// "ESPERANDO VOCÊ", "ESPERANDO VOCÊ (2)": o título da faixa, como o da tela Propostas.
    public static func asksTitle(_ count: Int) -> String {
        count > 1 ? "◐ Esperando você (\(count))" : "◐ Esperando você"
    }

    /// Onde uma conversa fica, como a tela diz: "conversa com o Lume", "conversa com Io" (a Geral, ou
    /// a de assunto ainda sem título), "“Título” com Io", "# Tema".
    public static func place(of conversation: Conversation?, name: (AgentID) -> String?) -> String {
        guard let conversation else { return "a conversa" }
        switch conversation.kind {
        case .lume: return "conversa com o Lume"
        case .direct(let agent):
            let planet = name(agent) ?? agent.rawValue
            if !conversation.isGeneral, let title = conversation.title { return "“\(title)” com \(planet)" }
            return "conversa com \(planet)"
        case .team(let topic): return "# \(topic)"
        }
    }

    /// A linha de uma coisa que o agente espera do usuário. Na proposta, o tipo, o título (a
    /// pergunta, na decisão) e onde o cartão está; na demanda, a referência, o título e por que
    /// ela parou: o PR aberto, que espera a revisão e o merge, ou a última fala da conversa dela.
    /// Com um PR aberto só, o clique abre a revisão dele.
    public static func askLine(
        _ ask: AgentAsk, in snapshot: CompanySnapshot, now: Date = Date(), calendar: Calendar = .current
    ) -> AskLine {
        let name: (AgentID) -> String? = { snapshot.agent($0)?.planet }
        let summary = snapshot.conversations.first { $0.id == ask.conversationID }
        switch ask {
        case .proposal(let proposal):
            let kind = String(proposalKind(proposal.kind).split(separator: " · ").last ?? "PROPOSTA")
            var title = proposal.title
            if case .decision = proposal.kind { title = proposal.detail }
            let place = Self.place(of: summary?.conversation, name: name)
            let parts = [snapshot.demand(proposal.demandID)?.ref, place, time(proposal.createdAt, now: now, calendar: calendar)]
            return AskLine(
                id: proposal.id, tag: kind, title: title, detail: parts.compactMap { $0 }.joined(separator: " · "),
                action: "Responder",
                spoken: "Proposta de \(kind.lowercased()): \(title), em \(place.replacingOccurrences(of: "# ", with: "conversa "))"
            )
        case .demand(let demand):
            let detail: String
            let open = demand.openPullRequests
            if let requests = pullRequests(open) {
                detail = "\(requests) · \(open.count == 1 ? "espera a sua revisão" : "esperam a sua revisão")"
            } else if let author = summary?.lastAuthor, author != .user, let text = summary?.lastText, !text.isEmpty {
                detail = "\(origin(author, name: name)): \(text)"
            } else {
                detail = demandLine(demand, now: now, calendar: calendar)
            }
            return AskLine(
                id: demand.id, tag: demand.ref, title: demand.title, detail: detail, action: open.count == 1 ? "Revisar PR" : "Abrir conversa",
                spoken: "Demanda \(demand.number), \(demand.title), pede você. \(detail.replacingOccurrences(of: " · ", with: ", "))",
                hint: open.count == 1 ? "Abre a revisão do PR" : "Abre a conversa"
            )
        }
    }

    /// O que a ficha diz embaixo das habilidades: o que cada uma já dá e o que ainda não.
    public static let skillsNote = "Código lê os repositórios da ficha e propõe a alteração; mudar, só com o seu Aprovar. Ler WhatsApp recebe as mensagens das conversas escolhidas abaixo, e só lê. Web pesquisa e abre páginas. Banco de dados consulta os bancos apontados abaixo, e só lê. Rotas de API chama qualquer rota das APIs marcadas abaixo; o que não é GET muda dados no sistema de fora, na hora. Conectores usa os serviços marcados abaixo, como o Supabase; por ali ele só consulta, a não ser que você deixe mudar dados. Revisar confere o código que um colega fez com o que foi pedido, antes de o PR chegar a você: vale com o expediente ligado, para o trabalho de outro agente, e o merge segue seu. Coordenar e Prompts valem nas demandas e nas propostas."

    // MARK: Rotas de API

    /// O que o cartão dos Ajustes diz das APIs.
    public static let apisCaption = "Sistemas de fora que os agentes chamam por HTTP (o painel de uma loja, um gerenciador de tarefas). Você cadastra aqui o endereço e a chave, e marca na ficha de cada agente quais APIs ele chama: ele chama qualquer rota delas. GET só lê; POST, PUT, PATCH e DELETE mudam dados na hora, sem Aprovar. Cada chamada aparece num aviso na conversa."

    /// O que o cartão dos Ajustes diz da chave.
    public static let apisPrivacy = "A chave vai para o Keychain deste Mac e não volta para a tela. Quem faz a chamada é o Órbita, com a chave: o modelo pede a rota e nunca vê a chave. É a chave que limita o que os agentes alcançam: prefira uma que só abra o que eles precisam."

    /// O que o formulário diz das notas.
    public static let apiNotesHint = "Opcional. O que os agentes precisam saber para usar a API: o que ela faz, as rotas principais, onde está a documentação. Entra no prompt de quem a tem na ficha. Ex.: POST /api/tasks cria uma task; PATCH /api/tasks/{id} muda o estado."

    /// O que o cartão da ficha diz das APIs do agente.
    public static func apisFichaCaption(planet: String) -> String {
        "As APIs que \(planet) chama, em qualquer rota, com a chave que fica no Órbita. O que não é GET muda dados no sistema de fora, na hora e sem Aprovar: marque só o que \(planet) precisa. Cada chamada aparece num aviso na conversa. Num turno com mensagens do WhatsApp, elas ficam de fora."
    }

    /// "chave no Keychain · com notas"
    public static func apiDetail(_ service: ApiService) -> String {
        let key = service.keyHeader.isEmpty ? "sem chave" : service.hasKey ? "chave no Keychain" : "sem chave guardada"
        return "\(key) · \(service.notes.isEmpty ? "sem notas" : "com notas")"
    }

    /// Quem chama a API, para a linha dela nos Ajustes.
    public static func apiUsers(_ planets: [String]) -> String {
        planets.isEmpty ? "Nenhum agente chama ainda." : "Chamada por \(planets.joined(separator: ", "))."
    }

    /// O endereço sem o `https://`, para o chip da ficha.
    public static func apiHost(_ service: ApiService) -> String {
        guard let url = URL(string: service.url), let host = url.host else { return service.url }
        return host + url.path
    }

    // MARK: Conectores

    /// O que o cartão dos Ajustes diz dos conectores.
    public static let connectorsCaption = "Serviços de fora que os agentes usam por MCP, como o Supabase. Você liga o conector aqui, entrando com a sua conta pelo navegador ou com uma chave de acesso, e marca na ficha de cada agente quais ele usa. Cada uso aparece num aviso na conversa."

    /// O que o cartão dos Ajustes diz do login.
    public static let connectorsPrivacy = "O login e a chave vão para o Keychain deste Mac e não voltam para a tela. Quem usa o conector é o Órbita: o modelo pede a ferramenta e nunca vê o login. Remover um conector tira o login deste Mac; a autorização dada ao Órbita, você tira na página da sua conta no serviço."

    /// O que o formulário diz do projeto e do só leitura do Supabase.
    public static func supabaseHint(project: String, readOnly: Bool) -> String {
        let reach = project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Sem projeto, o conector alcança todos os projetos da conta. O código está na URL do painel: supabase.com/dashboard/project/<código>."
            : "O conector alcança só este projeto."
        return reach + (readOnly
            ? " Com Só leitura, o próprio Supabase roda o SQL com um usuário que não grava."
            : " Sem Só leitura, quem puder mudar dados na ficha roda qualquer SQL, até apagar tabela, sem confirmar antes.")
    }

    /// O que o formulário diz das notas.
    public static let connectorNotesHint = "Opcional. Para que serve e o que os agentes precisam saber: qual projeto é, o que não mexer. Vai no turno de quem tem o conector na ficha."

    /// O que o cartão da ficha diz dos conectores do agente.
    public static func connectorsFichaCaption(planet: String) -> String {
        "Os conectores que \(planet) usa. Só consulta deixa usar as ferramentas que o serviço marca como de leitura. Consulta e muda deixa usar todas: o que muda dados vale na hora, sem Aprovar. Num turno com mensagens do WhatsApp, eles ficam de fora."
    }

    /// "conta · 12 ferramentas, 9 só de leitura"
    public static func connectorDetail(_ connector: Connector, isWaiting: Bool = false) -> String {
        let auth = switch connector.auth {
        case .login: "com a sua conta"
        case .key: "com chave"
        case .none: "sem login"
        }
        if isWaiting { return "\(auth) · esperando você entrar no navegador" }
        guard connector.isConnected else { return "\(auth) · não conectado" }
        let reads = connector.tools.filter(\.isRead).count
        let count = connector.tools.count == 1 ? "1 ferramenta" : "\(connector.tools.count) ferramentas"
        return "\(auth) · conectado · \(count), \(reads) só de leitura"
    }

    /// Quem usa o conector, para a linha dele nos Ajustes.
    public static func connectorUsers(_ planets: [String]) -> String {
        planets.isEmpty ? "Nenhum agente usa ainda." : "Usado por \(planets.joined(separator: ", "))."
    }

    // MARK: Skills do skills.sh

    /// O que o cartão dos Ajustes diz das skills.
    public static let skillsCaption = "Guias de trabalho do skills.sh, escritos por terceiros. Você instala aqui e põe na ficha de quem vai usar: a descrição vai em todo turno desse agente, e o texto, inteiro se a skill é curta ou quando ele abre para usar. Uma skill não dá permissão nem ferramenta, e só muda com o seu Atualizar."

    /// O que o cartão da ficha diz das skills do agente.
    public static func packsCaption(planet: String) -> String {
        "Os guias do skills.sh que \(planet) segue. O curto entra inteiro em todo turno; do maior vai a descrição, e o texto só quando a tarefa pede. Tudo conta no limite do plano. Não dão permissão: o que \(planet) pode fazer segue sendo o das Habilidades. Até \(Agent.maxPacks)."
    }

    public static let skillsPrivacy = "Buscar e instalar roda o CLI do skills.sh (npx skills), que baixa o pacote do npm, fala com o skills.sh e o GitHub e manda ao skills.sh o uso anônimo dele. Nada disso chama o modelo."

    /// "anthropics/skills · 8.058 caracteres · 11 arquivos de apoio · commit c82f95b"
    public static func packDetail(_ pack: SkillPack) -> String {
        var parts = [pack.source, "\(UsagePresentation.number(pack.characters)) caracteres" + (pack.isCut ? " (cortada)" : "")]
        if !pack.files.isEmpty {
            let many = pack.files.count >= SkillPack.maxFiles ? "\(SkillPack.maxFiles) ou mais" : "\(pack.files.count)"
            parts.append(pack.files.count == 1 ? "1 arquivo de apoio" : "\(many) arquivos de apoio")
        }
        if let commit = pack.commit { parts.append("commit \(commit.prefix(7))") }
        return parts.joined(separator: " · ")
    }

    /// O que as auditorias do skills.sh disseram, com o símbolo do estado: "● Auditada…",
    /// "◐ Marcada como arriscada…", "○ Sem auditoria…".
    public static func audit(_ audit: SkillAudit?) -> (text: String, tone: Tone) {
        guard let audit else {
            return ("○ Sem auditoria do skills.sh: leia o texto antes de pôr num agente", .quiet)
        }
        let summary = audit.summary.isEmpty ? "" : " (\(audit.summary))"
        return audit.isFlagged
            ? ("◐ O skills.sh marcou esta skill como arriscada\(summary): leia o texto antes de pôr num agente", .attention)
            : ("● Auditada pelo skills.sh, sem alerta\(summary)", .active)
    }

    /// "Em uso por Titã e Io" / "Nenhum agente usa".
    public static func packUsers(_ planets: [String]) -> String {
        switch planets.count {
        case 0: "Nenhum agente usa"
        case 1: "Em uso por \(planets[0])"
        default: "Em uso por \(planets.dropLast().joined(separator: ", ")) e \(planets[planets.count - 1])"
        }
    }

    /// O que as skills da ficha somam ao prompt: "+ 1.300 caracteres no prompt de todo turno, e mais
    /// 12.000 quando abre o texto das maiores". A curta vai inteira em todo turno; da maior vai a
    /// descrição, e o texto só quando o agente abre.
    public static func packsCost(_ packs: [SkillPack]) -> String? {
        guard !packs.isEmpty else { return nil }
        let always = packs.reduce(0) { $0 + ($1.isInline ? $1.characters : min($1.summary.count, SkillPack.maxSummary)) }
        let onDemand = packs.filter { !$0.isInline }.reduce(0) { $0 + $1.characters }
        let base = "+ \(UsagePresentation.number(always)) caracteres no prompt de todo turno"
        guard onDemand > 0 else { return base }
        return base + ", e mais \(UsagePresentation.number(onDemand)) quando abre o texto das maiores"
    }

    /// A busca escrita como `dono/repo@skill` é um pedido direto: vira uma linha para instalar,
    /// sem passar pela busca do skills.sh.
    public static func directSkill(_ query: String) -> SkillListing? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = text.firstIndex(of: "@") else { return nil }
        let source = String(text[..<at])
        let name = String(text[text.index(after: at)...])
        guard SkillPack.isSource(source), SkillPack.isTitle(name) else { return nil }
        return SkillListing(source: source, name: name)
    }

    /// "244.8K instalações"
    public static func installs(_ listing: SkillListing) -> String {
        listing.installs.isEmpty ? listing.source : "\(listing.source) · \(listing.installs) instalações"
    }

    // MARK: Barra de menus

    /// O que o VoiceOver lê no ícone da barra: "Órbita, sessão do Claude Code 42 por cento usada,
    /// 2 propostas esperam você".
    public static func menuBarLabel(ring: PlanLimit?, proposals: Int) -> String {
        var parts = ["Órbita"]
        if let ring { parts.append(PlanUsagePresentation.spokenRing(ring)) }
        if proposals > 0 { parts.append(proposals == 1 ? "1 proposta espera você" : "\(proposals) propostas esperam você") }
        return parts.joined(separator: ", ")
    }

    // MARK: WhatsApp

    /// "+55 11 •••• ••42": o número da conta, sem mostrar inteiro.
    public static func maskedNumber(_ me: String?) -> String? {
        guard let me else { return nil }
        let digits = me.prefix { $0 != "@" && $0 != ":" }.filter(\.isNumber)
        guard digits.count >= 6 else { return nil }
        return "+\(digits.prefix(2)) \(digits.dropFirst(2).prefix(2)) •••• ••\(digits.suffix(2))"
    }

    /// "há 3 min"
    public static func elapsed(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "há \(seconds) s"
        case ..<3600: return "há \(seconds / 60) min"
        case ..<86_400: return "há \(seconds / 3600) h"
        default: return "há \(seconds / 86_400) d"
        }
    }

    public static func whatsappTitle(_ status: WhatsAppStatus) -> String {
        switch status.state {
        case .connected: "Conectado como dispositivo vinculado"
        case .connecting: "Conectando…"
        case .waitingForQR: "Aponte o WhatsApp do celular para o código"
        case .disconnected: "Desconectado"
        }
    }

    public static func whatsappDetail(_ status: WhatsAppStatus, now: Date = Date()) -> String {
        switch status.state {
        case .connected:
            var parts: [String] = []
            if let number = maskedNumber(status.me) { parts.append(number) }
            parts.append("somente leitura")
            if let sync = status.lastSyncAt { parts.append("sincronizado \(elapsed(since: sync, now: now))") }
            return parts.joined(separator: " · ")
        case .connecting:
            return "Abrindo a sessão guardada neste Mac."
        case .waitingForQR:
            return "No celular: WhatsApp → Dispositivos conectados → Conectar dispositivo. O código se renova sozinho."
        case .disconnected:
            return "Conecte para os agentes com Ler WhatsApp receberem as conversas que você escolher na ficha de cada um. O Órbita entra como dispositivo vinculado, somente leitura."
        }
    }

    /// "grupo · 7 pessoas", "pessoa"
    public static func chatKind(isGroup: Bool, participants: Int? = nil) -> String {
        guard isGroup else { return "pessoa" }
        guard let participants, participants > 0 else { return "grupo" }
        return "grupo · \(participants) \(participants == 1 ? "pessoa" : "pessoas")"
    }

    public static func retention(_ days: Int) -> String {
        days == 1 ? "1 dia" : "\(days) dias"
    }

    /// A linha abaixo de "Transcrever áudios": o que ela faz e, se não pode ligar, por quê.
    public static func transcriptionDetail(_ status: TranscriptionStatus, isOn: Bool) -> String {
        let base = "Áudios das conversas escutadas viram texto neste Mac, antes de o agente ler"
        guard status.state != .ready else { return base }
        let reason = status.reason ?? "A transcrição não está disponível."
        if isOn { return "Ligada, mas parada. \(reason)" }
        if status.state == .needsPermission { return "\(base) · ao ligar, o macOS pede a permissão de fala" }
        return reason
    }

    /// A transcrição pode ser ligada (ou já está ligada, e então pode ser desligada).
    public static func canToggleTranscription(_ status: TranscriptionStatus, isOn: Bool) -> Bool {
        isOn || (status.state != .denied && status.state != .unavailable)
    }

    /// "Europa escuta 2 conversas · Calisto escuta 1 conversa"; `nil` quando ninguém escuta.
    public static func listeners(_ agents: [Agent]) -> String? {
        let listening = agents.filter { $0.skills.contains(.readWhatsApp) && !$0.listen.isEmpty }
        guard !listening.isEmpty else { return nil }
        return listening.map { "\($0.planet) escuta \($0.listen.count) \($0.listen.count == 1 ? "conversa" : "conversas")" }
            .joined(separator: " · ")
    }

    /// "PEDIDO NO WHATSAPP · GRUPO DA OBRA · JOÃO · 09:12"
    public static func quoteHeader(_ quote: DemandQuote, now: Date = Date(), calendar: Calendar = .current) -> String {
        var parts = ["Pedido no WhatsApp"]
        if quote.isGroup { parts.append(quote.place) }
        parts.append(quote.senderName)
        parts.append(time(quote.sentAt, now: now, calendar: calendar))
        return parts.filter { !$0.isEmpty }.joined(separator: " · ").uppercased()
    }

    // MARK: Rotina

    /// O que a ficha diz da rotina: "Sem rotina", "Dias úteis às 09:00" ou o horário como está.
    public static func routine(_ cron: String?) -> String {
        guard let cron else { return "Sem rotina" }
        let text = Routine.describe(cron)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Os minutos que o menu oferece: de 5 em 5, mais o de agora se for outro.
    public static func minuteChoices(including minute: Int) -> [Int] {
        var choices = Array(stride(from: 0, to: 60, by: 5))
        if !choices.contains(minute) { choices = (choices + [minute]).sorted() }
        return choices
    }

    public static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    // MARK: Menções

    /// O "@" que está sendo escrito no fim do campo: o que já veio depois dele ("" logo depois do
    /// "@"). `nil` quando o fim do texto não é um "@" em andamento (um e-mail, por exemplo).
    public static func mentionQuery(in text: String) -> String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at > text.startIndex {
            let before = text[text.index(before: at)]
            if before.isLetter || before.isNumber { return nil }
        }
        let tail = text[text.index(after: at)...]
        return tail.allSatisfy { $0.isLetter || $0.isNumber } ? String(tail) : nil
    }

    /// Os nomes que começam com o que foi escrito depois do "@", sem contar acento nem caixa.
    public static func mentionMatches(_ query: String, in names: [String]) -> [String] {
        func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let wanted = fold(query)
        return names.filter { wanted.isEmpty || fold($0).hasPrefix(wanted) }
    }

    /// O texto com o "@" em andamento trocado pelo nome escolhido.
    public static func completingMention(in text: String, with name: String) -> String {
        guard mentionQuery(in: text) != nil, let at = text.lastIndex(of: "@") else { return text }
        return text[..<at] + "@" + name + " "
    }

    /// "Titã está escrevendo", "Titã e Io estão escrevendo". Quem espera a vez de rodar vem à parte:
    /// "Io está na fila", "Titã está escrevendo · Io está na fila".
    public static func writing(_ names: [String], queued: [String] = []) -> String? {
        func phrase(_ names: [String], one: String, many: String) -> String? {
            switch names.count {
            case 0: nil
            case 1: "\(names[0]) \(one)"
            default: "\(names.dropLast().joined(separator: ", ")) e \(names[names.count - 1]) \(many)"
            }
        }
        let parts = [
            phrase(names, one: "está escrevendo", many: "estão escrevendo"),
            phrase(queued, one: "está na fila", many: "estão na fila"),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Diferença de texto

    public enum Change: Sendable, Equatable { case same, removed, added }

    public struct DiffPart: Sendable, Equatable {
        public let text: String
        public let change: Change

        public init(_ text: String, _ change: Change) {
            self.text = text
            self.change = change
        }
    }

    /// O que sai e o que entra de um texto para o outro, palavra por palavra, na ordem de leitura.
    public static func diff(before: String, after: String) -> [DiffPart] {
        let old = words(before), new = words(after)
        let difference = new.difference(from: old)
        var removed: Set<Int> = [], added: Set<Int> = []
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var parts: [DiffPart] = []
        func emit(_ text: String, _ change: Change) {
            if let last = parts.last, last.change == change {
                parts[parts.count - 1] = DiffPart(last.text + text, change)
            } else {
                parts.append(DiffPart(text, change))
            }
        }
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, removed.contains(i) {
                emit(old[i], .removed)
                i += 1
            } else if j < new.count, added.contains(j) {
                emit(new[j], .added)
                j += 1
            } else if i < old.count, j < new.count {
                emit(new[j], .same)
                i += 1
                j += 1
            } else {
                break
            }
        }
        return parts
    }

    /// As palavras e os espaços entre elas, cada um como um pedaço: juntos, dão o texto de volta.
    static func words(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var inSpace: Bool?
        for character in text {
            let isSpace = character.isWhitespace
            if let inSpace, inSpace != isSpace {
                pieces.append(current)
                current = ""
            }
            current.append(character)
            inSpace = isSpace
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// A diferença desenhada num texto só: o que sai riscado, o que entra na cor de destaque.
    public static func diffText(before: String, after: String) -> AttributedString {
        var text = AttributedString()
        for part in diff(before: before, after: after) {
            var piece = AttributedString(part.text)
            switch part.change {
            case .same:
                piece.foregroundColor = Tokens.Colors.textTertiary
            case .removed:
                piece.foregroundColor = Tokens.Colors.danger
                piece.strikethroughStyle = .single
            case .added:
                piece.foregroundColor = Tokens.Colors.accent
            }
            text.append(piece)
        }
        return text
    }

    /// O que a diferença diz em voz: "sai: …; entra: …".
    public static func spokenDiff(before: String, after: String) -> String {
        let parts = diff(before: before, after: after)
        func joined(_ change: Change) -> String {
            parts.filter { $0.change == change }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: " … ")
        }
        let out = joined(.removed), into = joined(.added)
        return [out.isEmpty ? nil : "sai: \(out)", into.isEmpty ? nil : "entra: \(into)"].compactMap { $0 }.joined(separator: "; ")
    }

    /// `automatic`: quem aprovou foi o Órbita, e não o usuário.
    public static func proposalState(_ state: Proposal.State, automatic: Bool = false) -> (text: String, tone: Tone) {
        switch state {
        case .pending: ("◐ ESPERA VOCÊ", .attention)
        case .approved: (automatic ? "● APROVADA SEM VOCÊ" : "● APROVADA", .active)
        case .rejected: ("○ RECUSADA", .quiet)
        case .expired: ("○ NÃO VALE MAIS", .quiet)
        case .failed: ("✕ NÃO DEU", .danger)
        case .commented: ("○ VOCÊ COMENTOU", .quiet)
        }
    }

    /// O que a chave da tela Propostas diz: o que vale sem o usuário e o que continua com ele.
    public static func approvesRecommended(_ isOn: Bool) -> String {
        isOn
            ? "O que a equipe recomenda vale na hora, sem esperar você: decisões, alteração de código, fichas e manual. O merge continua seu, e o que nasce de mensagens do WhatsApp espera você."
            : "Toda proposta espera o seu Aprovar. Ligada, as que quem propôs recomenda valem na hora; as que já esperam continuam com você."
    }

    /// "PROPOSTA · NOVO AGENTE"
    public static func proposalKind(_ kind: Proposal.Kind) -> String {
        switch kind {
        case .createAgent: "PROPOSTA · NOVO AGENTE"
        case .editAgent: "PROPOSTA · MUDANÇA NA FICHA"
        case .editManual: "PROPOSTA · MANUAL DA EMPRESA"
        case .editContext: "PROPOSTA · CONTEXTO DE UM AGENTE"
        case .decision: "PROPOSTA · DECISÃO"
        case .code: "PROPOSTA · ALTERAÇÃO DE CÓDIGO"
        }
    }

    /// As linhas de uma parte do cartão de alteração de código: o rótulo e o texto de cada uma.
    /// `place` é o repositório com a branch ("orbita-assistente → branch fix/corrige-o-login"); `agent`, quem
    /// altera o repositório.
    public static func codeLines(_ part: CodePart, place: String, agent: String) -> [(label: String, text: String)] {
        [
            ("Quem faz", agent),
            ("Repositório", place.isEmpty ? part.repository : place),
            ("O que muda", part.summary),
            ("Como testa", part.testing),
            ("Rede", part.sites.isEmpty ? "Só os registros de pacotes" : "Registros de pacotes e \(part.sites.joined(separator: ", "))"),
        ]
    }

    /// Onde fica cada parte do cartão de código, na ordem das partes: as linhas do detalhe que o
    /// Helper escreve ("3print → branch fix/corrige-o-login"). Vazio onde falta.
    public static func codePlaces(_ proposal: Proposal) -> [String] {
        guard case .code(let change) = proposal.kind else { return [] }
        let lines = proposal.detail.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return change.parts.indices.map { $0 < lines.count ? lines[$0] : "" }
    }

    /// O pé do cartão de código que espera: o que o Aprovar faz. Com várias partes, cada um na sua branch.
    public static func codeFooter(_ change: CodeChange, name: (AgentID) -> String) -> String {
        var people: [String] = []
        for part in change.parts where !people.contains(name(part.agent)) { people.append(name(part.agent)) }
        if change.parts.count == 1 {
            return "Aprovado, \(people.first ?? "o agente") trabalha na branch, faz commit e abre o PR. O merge é seu."
        }
        let who = people.count == 1 ? "\(people[0]) trabalha" : "\(list(people)) trabalham"
        return "Aprovado, as \(change.parts.count) partes valem juntas: \(who) cada repositório na sua branch, com commit e um PR por "
            + "repositório. Os merges são seus."
    }

    /// "PR #12 · ABERTO" e o tom: aberto pede o merge do usuário.
    public static func pullRequest(_ request: PullRequestRef) -> (text: String, tone: Tone) {
        switch request.state {
        case .open: ("◐ \(request.title.uppercased()) · ABERTO", .attention)
        case .merged: ("● \(request.title.uppercased()) · ACEITO", .active)
        case .closed: ("○ \(request.title.uppercased()) · FECHADO", .quiet)
        }
    }

    /// O selo dos PRs de uma demanda: o de um PR só, ou "3 PRS · 2 ABERTOS" quando há vários. Com
    /// algum aberto, pede o merge do usuário.
    public static func pullRequestsTag(_ requests: [PullRequestRef]) -> (text: String, tone: Tone) {
        if requests.count == 1 { return pullRequest(requests[0]) }
        let open = requests.filter { $0.state == .open }.count
        if open > 0 { return ("◐ \(requests.count) PRS · \(open) \(open == 1 ? "ABERTO" : "ABERTOS")", .attention) }
        if requests.allSatisfy({ $0.state == .merged }) { return ("● \(requests.count) PRS · ACEITOS", .active) }
        return ("○ \(requests.count) PRS · FECHADOS", .quiet)
    }

    /// O texto inteiro que a proposta põe no lugar do de agora: o contexto do agente ou o manual.
    /// `nil` quando a proposta não troca texto (uma decisão).
    public static func proposalText(_ kind: Proposal.Kind) -> (label: String, text: String)? {
        switch kind {
        case .createAgent(let draft), .editAgent(_, let draft): ("Contexto", draft.context)
        case .editManual(let text): ("Manual", text)
        case .editContext(_, _, let after): ("Contexto novo", after)
        case .decision: nil
        case .code(let change):
            change.parts.count == 1
                ? ("Plano", change.parts[0].plan)
                : ("Planos", change.parts.map { "\($0.repository)\n\($0.plan)" }.joined(separator: "\n\n"))
        }
    }

    /// "Expediente ligado" e o que isso quer dizer, para o balão da chave.
    public static func shiftTip(isOn: Bool, held: Int) -> String {
        if isOn { return "A equipe trabalha sozinha no que chega. Desligue para ela só receber e guardar." }
        let waiting = held == 0 ? "" : held == 1 ? " Há 1 pendência guardada." : " Há \(held) pendências guardadas."
        return "A equipe só recebe e guarda. O Lume e as conversas diretas respondem do mesmo jeito.\(waiting)"
    }

    /// "EXPEDIENTE LIGADO", "EXPEDIENTE DESLIGADO · 12 GUARDADAS"
    public static func shiftLabel(isOn: Bool, held: Int) -> String {
        if isOn { return "EXPEDIENTE LIGADO" }
        return held == 0 ? "EXPEDIENTE DESLIGADO" : "EXPEDIENTE DESLIGADO · \(held) \(held == 1 ? "GUARDADA" : "GUARDADAS")"
    }

    /// O que os Ajustes dizem do horário: "Dias úteis às 08:00" ou "Não liga sozinho".
    public static func shiftStart(_ cron: String?) -> String {
        cron == nil ? "Não liga sozinho" : routine(cron)
    }

    // MARK: Aprendizados

    public static let lessonsCaption = "O que a equipe aprendeu resolvendo pedidos. Quem resolve algo novo anota aqui, e cada turno recebe "
        + "os que combinam com o pedido da vez, de qualquer agente. Você pode corrigir, apagar ou ensinar um. Cada linha diz em quantos "
        + "turnos o aprendizado já entrou: o que nunca entrou em nenhum talvez não sirva."
    public static let lessonsUnusedLabel = "Só os que nunca entraram num turno"
    public static let lessonsEmpty = "Nenhum aprendizado ainda. Eles aparecem quando um agente resolve um pedido e anota como fez. "
        + "Você também pode ensinar um agora."
    public static let lessonFormCaption = "O pedido, com as palavras de quem costuma pedir, e como se resolve: os passos, por onde "
        + "(rota, tela, arquivo) e o que já deu errado. Vale como experiência para os agentes: não dá permissão nem ferramenta."
    /// A partir de quantos aprendizados a tela mostra o campo de procurar.
    public static let lessonsFilterFrom = 6

    /// A segunda linha de um aprendizado: "ap3 · Saturno · d48 · 11/12 13:01".
    public static func lessonLine(
        _ lesson: Lesson, now: Date = Date(), calendar: Calendar = .current, name: (AgentID) -> String?
    ) -> String {
        var parts = [lesson.ref, origin(lesson.author, name: name)]
        if let demand = lesson.demand { parts.append("d\(demand)") }
        parts.append(time(lesson.updatedAt, now: now, calendar: calendar))
        return parts.joined(separator: " · ")
    }

    /// Em quantos turnos o aprendizado entrou com o texto: "entrou em 4 turnos, o último em 12/12 09:10".
    public static func lessonUse(_ lesson: Lesson, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard lesson.uses > 0 else { return "ainda não entrou em nenhum turno" }
        var text = lesson.uses == 1 ? "entrou em 1 turno" : "entrou em \(lesson.uses) turnos"
        if let last = lesson.lastUsedAt {
            text += lesson.uses == 1 ? ", " : ", o último "
            text += calendar.isDate(last, inSameDayAs: now) ? "às \(time(last, now: now, calendar: calendar))" : "em \(time(last, now: now, calendar: calendar))"
        }
        return text
    }

    /// Os aprendizados que têm todas as palavras de `filter` no título, no texto ou na referência,
    /// sem contar maiúscula nem acento; sem filtro, todos. Com `unusedOnly`, só os que nunca
    /// entraram num turno. Compara sem copiar o texto de cada um: a lista pode ter milhares.
    public static func lessons(_ lessons: [Lesson], matching filter: String, unusedOnly: Bool = false) -> [Lesson] {
        let words = filter.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty || unusedOnly else { return lessons }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return lessons.filter { lesson in
            if unusedOnly, lesson.uses > 0 { return false }
            return words.allSatisfy { word in
                lesson.title.range(of: word, options: options) != nil || lesson.text.range(of: word, options: options) != nil
                    || lesson.ref.range(of: word, options: options) != nil
            }
        }
    }

    /// "09:14" hoje, "03/12 09:14" em outro dia.
    public static func time(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "dd/MM HH:mm"
        return formatter.string(from: date)
    }

    /// O texto de uma fala com `código` e **negrito** desenhados, mantendo as quebras de linha.
    /// O que não é Markdown válido sai como texto puro.
    /// Com `mentions`, cada "@Nome" de alguém da equipe sai na cor de destaque.
    public static func rich(_ text: String, mentions: [String] = []) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var rich = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for name in mentions where !name.isEmpty {
            var from = rich.startIndex
            while from < rich.endIndex,
                  let range = rich[from...].range(of: "@" + name, options: [.caseInsensitive, .diacriticInsensitive]) {
                // "@Io" não pinta o começo de "@Iolanda".
                let next = range.upperBound < rich.endIndex ? rich.characters[range.upperBound] : " "
                if !next.isLetter, !next.isNumber { rich[range].foregroundColor = Tokens.Colors.accent }
                from = range.upperBound
            }
        }
        return rich
    }
}

