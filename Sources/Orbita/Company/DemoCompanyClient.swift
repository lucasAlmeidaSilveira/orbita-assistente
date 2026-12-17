import CoreGraphics
import Foundation
import ImageIO
import OrbitaCore
import UniformTypeIdentifiers

/// A empresa de demonstração (`--demo=empresa`): tudo em memória, sem Helper e sem modelo. Serve
/// para conferir as telas e para as prévias; as respostas são frases prontas.
final class DemoCompanyClient: CompanyClient, @unchecked Sendable {
    enum Sample: String, Sendable {
        /// A equipe do desenho: Ceres, Titã, Io e Europa, com demandas, conversas e propostas esperando.
        case team = "empresa"
        /// O primeiro dia: só o Lume.
        case empty = "empresa-vazia"
        /// A equipe da órbita pessoal da demonstração.
        case personal = "empresa-pessoal"
    }

    private let company: DemoCompany

    /// - Parameter plan: os limites do plano num estado escolhido (`--plano=`); sem ele, a equipe
    ///   do desenho tem a leitura normal e a empresa vazia começa desconectada.
    init(
        sample: Sample = .team, claudeCode: ClaudeCodeStatus? = DemoCompany.connected, plan: PlanUsageState? = nil,
        kaggle: KaggleStatus = KaggleStatus(), replyDelay: Duration = .milliseconds(500)
    ) {
        company = DemoCompany(sample: sample, claudeCode: claudeCode, plan: plan, kaggle: kaggle, replyDelay: replyDelay)
    }

    func send(_ request: CompanyRequest) async throws -> CompanyResponse {
        await company.handle(request)
    }

    func subscribe() async throws -> AsyncStream<CompanyUpdate> {
        await company.updates()
    }
}

/// Cliente que sempre falha: o que as telas mostram sem o Helper (prévias e testes).
struct DeadCompanyClient: CompanyClient {
    func send(_ request: CompanyRequest) async throws -> CompanyResponse { throw HelperClientError.unavailable }
    func subscribe() async throws -> AsyncStream<CompanyUpdate> { throw HelperClientError.unavailable }
}

actor DemoCompany {
    static let connected = ClaudeCodeStatus(state: .connected, version: "2.1.337", authMethod: ClaudeCodeStatus.planAuthMethod, plan: "max")

    private var agents: [Agent] = []
    private var conversations: [Conversation] = []
    private var messages: [UUID: [ConversationMessage]] = [:]
    private var proposals: [Proposal] = []
    private var demands: [Demand] = []
    private var thinking: Set<UUID> = []
    /// Quem responde ao chamado de quem: o sinal que a tela Céu mostra correndo.
    private var calls: [AgentCall] = []
    /// Quem está num turno sem ter sido chamado por um colega.
    private var busy: Set<AgentID> = []
    private var manual = CompanyManual.empty
    private var shiftIsOn = false
    private var shiftStart: String?
    private var approvesRecommended = false
    private var claudeCode: ClaudeCodeStatus?
    private var kaggle: KaggleStatus
    private var plan = PlanUsageState.disconnected
    private var whatsapp = WhatsAppStatus(state: .disconnected)
    private var neverRead: [ListenedChat] = []
    private var privacy = PrivacySettings()
    private var packs: [SkillPack] = []
    /// As imagens anexadas nas conversas, em memória.
    private var images: [UUID: Data] = [:]
    private var apiServices: [ApiService] = []
    private var connectors: [Connector] = []
    private var lessons: [Lesson] = []
    /// As conversas do WhatsApp de mentira, para a escuta e o "Nunca ler".
    /// As notas da API de demonstração.
    static let apiNotes = """
        O painel de tarefas da loja.
        GET /api/tasks lista as tasks (filtros: estado, responsavel).
        POST /api/tasks cria uma task: titulo, descricao, prioridade.
        PATCH /api/tasks/{id} muda o estado, o PR e a branch.
        """

    /// As ferramentas do conector de demonstração.
    static let connectorTools = [
        ConnectorTool(name: "list_tables", summary: "Lista as tabelas do banco.", isRead: true, arguments: "- schemas (string[], opcional)"),
        ConnectorTool(name: "execute_sql", summary: "Roda uma consulta SQL.", isRead: true, arguments: "- query (string, obrigatório)"),
        ConnectorTool(name: "query_logs", summary: "Lê os registros do projeto.", isRead: true, arguments: "- service (string, obrigatório)"),
        ConnectorTool(name: "get_advisors", summary: "Mostra os avisos de segurança e desempenho.", isRead: true),
        ConnectorTool(name: "apply_migration", summary: "Aplica uma migration.", arguments: "- name (string, obrigatório)\n- query (string, obrigatório)"),
        ConnectorTool(name: "deploy_edge_function", summary: "Publica uma Edge Function.", arguments: "- name (string, obrigatório)"),
    ]

    /// O que a busca de skills devolve na demonstração.
    static let listings = [
        SkillListing(source: "orbita-demo/skills", name: "revisao-de-texto", installs: "12.4K", url: "https://skills.sh/orbita-demo/skills/revisao-de-texto"),
        SkillListing(source: "orbita-demo/skills", name: "relatorio-semanal", installs: "3.1K", url: "https://skills.sh/orbita-demo/skills/relatorio-semanal"),
        SkillListing(source: "orbita-demo/skills", name: "revisao-de-codigo", installs: "920", url: "https://skills.sh/orbita-demo/skills/revisao-de-codigo"),
    ]

    /// O plano que o usuário anexou na conversa de assunto da Titã sobre os cargos, para as telas
    /// mostrarem uma mensagem com arquivo.
    static let planningFile = MessageFile(name: "planejamento-2027.md", text: """
        # Planejamento 2027

        ## O que a equipe faz hoje
        - Io: código do site e da loja
        - Titã: prompts e contexto da equipe
        - Ceres: atendimento e pedidos da loja
        - Europa: pedidos que chegam pelo WhatsApp

        ## O que falta
        - Revisão do que o Io propõe antes de chegar em mim
        - Alguém que acompanhe o pedido do WhatsApp até a entrega

        ## Prazos
        - Março: equipe completa
        - Junho: primeira revisão dos cargos
        """)

    /// Uma fala com dois desenhos em SVG: um escuro, que sai no fundo branco, e um claro, no escuro.
    static let sealMessage = """
        Um planeta com o anel, em duas versões. **Para fundo claro:**

        ```svg
        \(seal("#0E5866", text: "#111827"))
        ```

        **Para fundo escuro:**

        ```svg
        \(seal("#DFFBFF", text: "#FFFFFF"))
        ```

        O nome usa Avenir Next, que já vem no Mac.
        """

    private static func seal(_ color: String, text: String) -> String {
        """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 340 96">
          <title>Manual da empresa</title>
          <circle cx="56" cy="48" r="22" fill="\(color)"/>
          <ellipse cx="56" cy="48" rx="44" ry="13" fill="none" stroke="\(color)" stroke-width="5" transform="rotate(-20 56 48)"/>
          <text x="118" y="60" fill="\(text)" font-family="Avenir Next" font-size="34" font-weight="700">Manual</text>
        </svg>
        """
    }

    /// O "print" da ficha do Io que o usuário anexou na conversa com a Titã: desenhado aqui, no
    /// formato do Órbita, para as telas mostrarem uma mensagem com imagem.
    static func fichaPrint() -> Data {
        let width = 960, height = 600
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return Data() }
        func fill(_ hex: Int, _ rect: CGRect, radius: CGFloat = 10) {
            context.setFillColor(CGColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            ))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        fill(0x0A1017, CGRect(x: 0, y: 0, width: width, height: height), radius: 0)
        // O avatar e o nome, e as linhas do contexto.
        fill(0x5FD4E6, CGRect(x: 48, y: 480, width: 72, height: 72), radius: 36)
        fill(0xE6EDF3, CGRect(x: 144, y: 516, width: 260, height: 28))
        fill(0x8796A8, CGRect(x: 144, y: 484, width: 180, height: 18))
        for (index, length) in [820, 760, 800, 540].enumerated() {
            fill(0x2A3A4C, CGRect(x: 48, y: 380 - index * 46, width: length, height: 22))
        }
        fill(0xF2B04C, CGRect(x: 48, y: 120, width: 300, height: 40))
        fill(0x1E2A37, CGRect(x: 372, y: 120, width: 220, height: 40))
        guard let image = context.makeImage() else { return Data() }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return (try? ImageNormalizer.normalize(output as Data).data) ?? Data()
    }

    static let packText = """
        # Revisão de texto

        Use este guia quando alguém pedir para revisar um texto.

        1. Leia o texto inteiro antes de apontar qualquer coisa.
        2. Aponte primeiro o que muda o sentido; estilo vem depois.
        3. Mostre o trecho como está e como ficaria.
        4. No fim, diga em uma linha se o texto está pronto para sair.
        """

    static let chats = [
        ChatSummary(id: "120363000000000001@g.us", name: "Grupo da obra", isGroup: true, participantCount: 7),
        ChatSummary(id: "120363000000000002@g.us", name: "Clientes · Gráfica", isGroup: true, participantCount: 4),
        ChatSummary(id: "5511990000001@s.whatsapp.net", name: "João (obra)", isGroup: false),
        ChatSummary(id: "120363000000000003@g.us", name: "Família", isGroup: true, participantCount: 9),
        ChatSummary(id: "5511990000002@s.whatsapp.net", name: "Mãe", isGroup: false),
    ]
    /// Os limites do plano de mentira, contados da hora de verdade (é dela que a tela faz a conta).
    static func planReading(age: TimeInterval = 60, now: Date = Date()) -> PlanUsageState {
        plan(.normal, age: age, now: now)
    }

    /// Os estados do Claude Code que as prévias e as capturas mostram.
    enum ClaudeCodeSample: String, CaseIterable, Sendable {
        case connected, signedOut, loginExpired, notInstalled, otherCredential, accepted, planLimit, reserve, reserveRefused

        /// O nome em `--claude-code=`: "conectado", "sem-login", "vencido", "nao-instalado",
        /// "outra-credencial", "aceita", "limite", "reserva" (no limite, saindo pelo perfil do `ant`),
        /// "reserva-recusada" (no limite, com a organização do Console sem crédito).
        init?(option: String) {
            let names: [String: ClaudeCodeSample] = [
                "conectado": .connected, "sem-login": .signedOut, "vencido": .loginExpired, "nao-instalado": .notInstalled,
                "outra-credencial": .otherCredential, "aceita": .accepted, "limite": .planLimit,
                "reserva": .reserve, "reserva-recusada": .reserveRefused,
            ]
            guard let sample = names[option] else { return nil }
            self = sample
        }
    }

    /// Os estados do notebook do Kaggle que as prévias e as capturas mostram.
    enum KaggleSample: String, CaseIterable, Sendable {
        /// Sem endereço nem token; pronto, com o Claude escolhido; respondendo; escolhido e fora do ar.
        case missing = "vazio", ready = "pronto", inUse = "ligado", offline = "fora-do-ar"
    }

    static func kaggle(_ sample: KaggleSample, now: Date = Date()) -> KaggleStatus {
        let address = "https://palavras-de-mentira.trycloudflare.com"
        return switch sample {
        case .missing: KaggleStatus()
        case .ready, .inUse:
            KaggleStatus(
                isSelected: sample == .inUse, address: address, hasToken: true, health: .online, models: [KaggleStatus.defaultModel], checkedAt: now
            )
        case .offline:
            KaggleStatus(
                isSelected: true, address: address, hasToken: true, health: .offline,
                problem: "o túnel não está no ar: a sessão do Kaggle acabou ou mudou de endereço", checkedAt: now
            )
        }
    }

    /// O Claude Code com o login do plano Max válido por mais duas semanas e meia, em cada estado.
    /// No limite do plano, a volta é daqui a 2 h 14 min, com o texto do Helper
    /// (`ProviderError.planExhaustedText`): "até 19:07" hoje, "até amanhã às 01:07" depois da meia-noite.
    static func claudeCode(_ sample: ClaudeCodeSample, now: Date = Date(), calendar: Calendar = .current) -> ClaudeCodeStatus {
        let version = "2.1.337"
        let expires = now.addingTimeInterval(17 * 86_400)
        switch sample {
        case .connected:
            return ClaudeCodeStatus(state: .connected, version: version, authMethod: ClaudeCodeStatus.planAuthMethod, plan: "max", loginExpiresAt: expires)
        case .signedOut:
            return ClaudeCodeStatus(state: .signedOut, version: version)
        case .loginExpired:
            return ClaudeCodeStatus(
                state: .loginExpired, version: version, authMethod: ClaudeCodeStatus.planAuthMethod, plan: "max",
                loginExpiresAt: now.addingTimeInterval(-86_400)
            )
        case .notInstalled:
            return ClaudeCodeStatus(state: .notInstalled)
        case .otherCredential, .accepted:
            return ClaudeCodeStatus(
                state: .otherCredential, version: version, authMethod: "api_key", isOtherCredentialAccepted: sample == .accepted
            )
        case .planLimit:
            var status = claudeCode(.connected, now: now, calendar: calendar)
            let back = now.addingTimeInterval(2 * 3600 + 14 * 60)
            let time = DayLabel.time(back, calendar: calendar)
            let when = calendar.isDate(back, inSameDayAs: now)
                ? time : "\(DayLabel.text(for: back, relativeTo: now, calendar: calendar)) às \(time)"
            status.lastError = "Limite do plano do Claude Code até \(when)"
            return status
        case .reserve, .reserveRefused:
            var status = claudeCode(.planLimit, now: now, calendar: calendar)
            let back = now.addingTimeInterval(2 * 3600 + 14 * 60)
            status.reserve = sample == .reserve
                ? ClaudeCodeReserve(isLoggedIn: true, inUseUntil: back, planReturnsAt: back)
                : ClaudeCodeReserve(isLoggedIn: true, refusal: "a organização do Console está sem crédito")
            return status
        }
    }

    /// Os estados dos limites do plano que as prévias e as capturas mostram.
    enum PlanSample: String, CaseIterable, Sendable {
        case normal, elevated, critical, errorWithNumbers, error, loading, disconnected

        /// O nome em `--plano=`: "normal", "elevado", "critico", "erro-numeros", "erro",
        /// "carregando", "desconectado".
        init?(option: String) {
            let names: [String: PlanSample] = [
                "normal": .normal, "elevado": .elevated, "critico": .critical, "erro-numeros": .errorWithNumbers,
                "erro": .error, "carregando": .loading, "desconectado": .disconnected,
            ]
            guard let sample = names[option] else { return nil }
            self = sample
        }
    }

    /// Uma leitura como a do desenho (`docs/design/limites.png`): sessão a 2 h 14 min de reiniciar,
    /// semana a 2 d 10 h. Os números mudam com o estado.
    static func plan(_ sample: PlanSample, age: TimeInterval = 60, now: Date = Date()) -> PlanUsageState {
        func reading(session: Double, weekly: Double, fable: Double, age: TimeInterval = age) -> PlanUsage {
            let week = now.addingTimeInterval(2 * 86_400 + 10 * 3600 + 34 * 60)
            return PlanUsage(limits: [
                PlanLimit(id: "session", kind: .session, usedPercent: session, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
                PlanLimit(id: "weekly", kind: .weekly, usedPercent: weekly, resetsAt: week),
                PlanLimit(id: "weekly:fable", kind: .weeklyModel("Fable"), usedPercent: fable, resetsAt: week),
            ], plan: "max", fetchedAt: now.addingTimeInterval(-age))
        }
        let next = now.addingTimeInterval(60)
        switch sample {
        case .normal:
            return PlanUsageState(isConnected: true, usage: reading(session: 42, weekly: 25, fable: 46), nextReadAt: next)
        case .elevated:
            return PlanUsageState(isConnected: true, usage: reading(session: 74, weekly: 25, fable: 46), nextReadAt: next)
        case .critical:
            return PlanUsageState(isConnected: true, usage: reading(session: 93, weekly: 71, fable: 46), nextReadAt: next)
        case .errorWithNumbers:
            return PlanUsageState(
                isConnected: true, usage: reading(session: 42, weekly: 25, fable: 46, age: 24 * 60), error: .network,
                nextReadAt: now.addingTimeInterval(240)
            )
        case .error:
            return PlanUsageState(isConnected: true, error: .sessionExpired, nextReadAt: now.addingTimeInterval(120))
        case .loading:
            return PlanUsageState(isConnected: true, isRefreshing: true, nextReadAt: now)
        case .disconnected:
            return .disconnected
        }
    }

    private let replyDelay: Duration
    private var subscribers: [UUID: AsyncStream<CompanyUpdate>.Continuation] = [:]
    /// A hora das mensagens de exemplo: hoje às 9h, para as capturas saírem iguais.
    private var clock = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600)

    init(sample: DemoCompanyClient.Sample, claudeCode: ClaudeCodeStatus?, plan chosen: PlanUsageState? = nil, kaggle: KaggleStatus, replyDelay: Duration) {
        self.claudeCode = claudeCode
        self.kaggle = kaggle
        if let chosen { plan = chosen }
        self.replyDelay = replyDelay
        // No `init` o relógio é uma variável daqui: o do actor só anda depois.
        let start = clock
        var time = start
        func step() -> Date {
            time.addTimeInterval(45)
            return time
        }
        let lume = Conversation(number: 1, kind: .lume, createdAt: start)
        conversations = [lume]
        messages[lume.id] = []
        if sample == .personal {
            agents = [
                Agent(
                    id: AgentID("juno"), planet: "Juno", role: "Finanças da casa",
                    context: "Você é a Juno. Acompanha as contas da casa e avisa do que vence.", skills: [.web], color: .green, createdAt: start
                ),
                Agent(
                    id: AgentID("vesta"), planet: "Vesta", role: "Viagens",
                    context: "Você é a Vesta. Compara roteiros e preços para a viagem de julho.", skills: [.web], color: .amber,
                    createdAt: start.addingTimeInterval(60)
                ),
            ]
            let proposal = Proposal(
                conversationID: lume.id, author: .lume, kind: .createAgent(AgentDraft(
                    planet: "Palas", role: "Site da família", context: "Você é a Palas. Cuida do site da família.", skills: [.code]
                )), title: "Criar Palas", detail: "Site da família · Código", createdAt: start
            )
            proposals = [proposal]
            messages[lume.id] = [
                ConversationMessage(conversationID: lume.id, author: .user, text: "Preciso de alguém para o site da família.", createdAt: step()),
                ConversationMessage(conversationID: lume.id, author: .lume, text: proposal.title, proposalID: proposal.id, createdAt: step()),
            ]
            return
        }
        guard sample == .team else { return }
        plan = chosen ?? Self.planReading()
        whatsapp = WhatsAppStatus(state: .connected, me: "Lucas", lastSyncAt: start)
        neverRead = [ListenedChat(Self.chats[3]), ListenedChat(Self.chats[4])]

        manual = CompanyManual(
            text: "Somos uma equipe pequena que cuida do Órbita. Respostas curtas e diretas. Quem não sabe diz que não sabe. Mudança de código só com proposta aprovada pelo Lucas.",
            updatedAt: start
        )
        packs = [
            SkillPack(
                name: "relatorio-semanal", summary: "Monta o relatório da semana a partir das demandas concluídas, em tópicos curtos.",
                source: "orbita-demo/skills", commit: "5e4d3c2b1a09", characters: 2_140, files: ["modelo.md"], installedAt: start
            ),
            SkillPack(
                name: "revisao-de-texto", summary: "Revisa um texto: aponta o que muda o sentido antes do estilo e mostra o antes e o depois.",
                source: "orbita-demo/skills", commit: "0a1b2c3d4e5f",
                audit: SkillAudit(isFlagged: false, summary: "Gen: safe · Socket: 0 alerts · Snyk: low", details: "https://skills.sh/orbita-demo/skills"),
                characters: Self.packText.count, installedAt: start
            ),
        ]
        apiServices = [
            ApiService(name: "painel", url: "https://painel.loja-exemplo.com.br", hasKey: true, notes: Self.apiNotes, createdAt: start),
        ]
        connectors = [
            Connector(
                name: "supabase", url: SupabaseConnector.address(project: "lojaexemplo", readOnly: true), isConnected: true,
                tools: Self.connectorTools, notes: "O banco da loja, em produção.", createdAt: start
            ),
        ]
        lessons = [
            Lesson(
                number: 2, title: "Reenviar a etiqueta de um pedido que saiu com o volume errado",
                text: "1. Ache o pedido pelo número que o cliente vê (coluna numero_loja), não pelo id interno.\n"
                    + "2. Simule antes: POST /api/etiquetas/reenviar?pedido=<id> sem confirmar=1 só mostra o que mudaria.\n"
                    + "3. Com a simulação certa, repita com confirmar=1.\n"
                    + "Da outra vez o número do cliente foi usado como id e a rota achou outro pedido: confira o nome do cliente na simulação.",
                author: .agent(AgentID("io")), demand: 3, createdAt: start.addingTimeInterval(7_200),
                uses: 4, lastUsedAt: start.addingTimeInterval(9_000)
            ),
            Lesson(
                number: 1, title: "Relatório de vendas da semana",
                text: "Sai do painel: GET /api/relatorios/vendas?de=AAAA-MM-DD&ate=AAAA-MM-DD. O Lucas quer o total, os 5 produtos "
                    + "que mais venderam e a comparação com a semana anterior, em até 10 linhas.",
                author: .user, createdAt: start.addingTimeInterval(600), uses: 1, lastUsedAt: start.addingTimeInterval(4_000)
            ),
        ]
        // O bastante para a tela mostrar o campo de procurar e o filtro dos que nunca entraram num turno.
        let more: [(String, String, Int)] = [
            ("Cliente pede a segunda via da nota fiscal", "A nota sai do painel, em Pedidos › Fiscal. Confira o CNPJ antes de reenviar.", 7),
            ("Etiqueta que não imprime na Zebra", "Quase sempre é a fila de impressão presa: limpe a fila e reenvie pelo painel.", 0),
            ("Publicar o site depois de mudar o catálogo", "O deploy sai sozinho no merge. Confira o catálogo na prévia antes de pedir a revisão.", 2),
            ("Trocar o endereço de entrega de um pedido já pago", "Só antes da etiqueta. Depois dela, cancele a etiqueta e gere outra.", 0),
        ]
        for (offset, item) in more.enumerated() {
            lessons.insert(Lesson(
                number: lessons.count + 1, title: item.0, text: item.1, author: .agent(AgentID("europa")),
                createdAt: start.addingTimeInterval(8_000 + Double(offset) * 600),
                uses: item.2, lastUsedAt: item.2 > 0 ? start.addingTimeInterval(12_000) : nil
            ), at: 0)
        }
        agents = [
            Agent(
                id: AgentID("ceres"), planet: "Ceres", role: "Tech lead",
                context: "Você é a Ceres, tech lead da equipe. Recebe as demandas, decide a prioridade e diz quem cuida de cada uma. Quando uma demanda é vaga, pergunta antes de distribuir.",
                skills: [.coordinate], model: ModelRef(provider: .anthropic, model: "claude-fable-5-2"), color: .amber, createdAt: start
            ),
            Agent(
                id: AgentID("tita"), planet: "Titã", role: "Engenharia de prompt",
                context: "Você é a Titã, engenheira de prompt. Lê o contexto dos colegas, aponta o que está vago ou contraditório e propõe o texto novo, sempre com o antes e o depois.",
                skills: [.prompts, .web], memory: "O Lucas prefere exemplos concretos a regras gerais.", routine: "0 17 * * 5",
                packs: ["revisao-de-texto"], color: .violet,
                createdAt: start.addingTimeInterval(60)
            ),
            Agent(
                id: AgentID("io"), planet: "Io", role: "Desenvolvimento",
                context: "Você é o Io, desenvolvedor. Lê o código antes de opinar, propõe a mudança com o plano e os testes, e só altera depois da aprovação.",
                skills: [.code, .database, .api, .connectors], model: ModelRef(provider: .anthropic, model: "claude-opus-5-5", effort: .xhigh),
                repositories: [AgentRepository(name: "orbita-assistente", path: NSHomeDirectory() + "/Dev/orbita-assistente")],
                databases: [AgentDatabase(
                    name: "loja", envFile: NSHomeDirectory() + "/Dev/loja/.env", host: "loja-db.cluster-ro-exemplo.us-east-1.rds.amazonaws.com"
                )],
                apis: ["painel"],
                color: .cyan, createdAt: start.addingTimeInterval(120), connectors: [AgentConnector(name: "supabase")]
            ),
            Agent(
                id: AgentID("europa"), planet: "Europa", role: "Demandas",
                context: "Você é a Europa. Guarda os pedidos que chegam, com quem pediu e quando, e avisa a Ceres do que é novo.",
                skills: [.readWhatsApp], model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"),
                listen: [ListenedChat(Self.chats[0]), ListenedChat(Self.chats[1])], color: .green,
                createdAt: start.addingTimeInterval(180)
            ),
        ]
        let tita = Conversation(number: 2, kind: .direct(AgentID("tita")), createdAt: start)
        conversations.append(tita)
        let print = UUID()
        images[print] = Self.fichaPrint()
        messages[tita.id] = [
            ConversationMessage(conversationID: tita.id, author: .user, text: "O contexto do Io está bom?", createdAt: step(), images: [print]),
            ConversationMessage(
                conversationID: tita.id, author: .agent(AgentID("tita")),
                text: "Está curto, e isso é bom. Falta dizer o que ele faz quando o teste falha: hoje ele não sabe se tenta de novo ou se te chama. Sugiro uma linha: \"Teste que falha duas vezes vira pergunta para o Lucas\".",
                createdAt: step()
            ),
            ConversationMessage(conversationID: tita.id, author: .user, text: "E um selo para a capa do manual?", createdAt: step()),
            ConversationMessage(conversationID: tita.id, author: .agent(AgentID("tita")), text: Self.sealMessage, createdAt: step()),
        ]
        // As conversas de assunto da Titã, além da Geral: uma com título e uma que ainda espera o dela.
        var manualTalk = Conversation(number: 30, kind: .direct(AgentID("tita")), createdAt: start, isGeneral: false)
        var roles = Conversation(
            number: 31, kind: .direct(AgentID("tita")), createdAt: start, title: "Cargos da equipe para 2027", isGeneral: false
        )
        messages[manualTalk.id] = [
            ConversationMessage(conversationID: manualTalk.id, author: .user, text: "Revisa o manual da empresa comigo?", createdAt: step()),
        ]
        messages[roles.id] = [
            ConversationMessage(
                conversationID: roles.id, author: .user, text: "Que cargos faltam na equipe para o ano que vem? O plano está no arquivo.",
                createdAt: step(), files: [Self.planningFile]
            ),
            ConversationMessage(
                conversationID: roles.id, author: .agent(AgentID("tita")),
                text: "Pelo que vocês fazem hoje, falta alguém que revise o código antes de chegar em você e alguém que acompanhe os pedidos do WhatsApp até o fim. O resto a equipe cobre.",
                createdAt: step()
            ),
        ]
        manualTalk.updatedAt = messages[manualTalk.id]?.last?.createdAt ?? start
        roles.updatedAt = messages[roles.id]?.last?.createdAt ?? start
        conversations += [manualTalk, roles]
        let draft = AgentDraft(
            planet: "Calisto", role: "Revisão de código",
            context: "Você é a Calisto, revisora de código. Lê cada proposta do Io antes de ela chegar ao Lucas e aponta o que pode quebrar, em até cinco linhas. Não reescreve: aponta.",
            skills: [.code]
        )
        let proposal = Proposal(
            conversationID: lume.id, author: .lume, kind: .createAgent(draft), title: "Criar Calisto",
            detail: "Revisão de código · Sonnet 5.5 · Código", createdAt: start
        )
        proposals = [proposal]
        messages[lume.id] = [
            ConversationMessage(conversationID: lume.id, author: .user, text: "Quero alguém que revise o que o Io propõe antes de chegar em mim.", createdAt: step()),
            ConversationMessage(
                conversationID: lume.id, author: .lume,
                text: "Proponho a Calisto, revisora de código. Ela lê cada proposta do Io e aponta o que pode quebrar, sem reescrever. Fica com a habilidade Código, só para ler.",
                createdAt: step()
            ),
            ConversationMessage(conversationID: lume.id, author: .lume, text: proposal.title, proposalID: proposal.id, createdAt: time),
        ]

        // O quadro: uma demanda em andamento com a conversa da equipe e o pedido de código, uma nova
        // sem responsável, uma que pede o usuário, uma na fila, uma concluída e uma com o PR aberto.
        shiftIsOn = true
        shiftStart = Routine(hour: 8).cron
        let ceres = AgentID("ceres"), titan = AgentID("tita"), io = AgentID("io"), europa = AgentID("europa")
        let planets = [ceres: "Ceres", titan: "Titã", io: "Io", europa: "Europa"]
        var opening: [UUID: [ConversationMessage]] = [:]
        func demand(
            _ number: Int, _ title: String, _ details: String, by origin: Author, _ priority: Demand.Priority,
            _ assignee: AgentID?, _ state: Demand.State, with participants: [AgentID], talk: Int? = nil
        ) -> (Demand, Conversation) {
            let created = step()
            let id = UUID()
            let conversation = Conversation(
                number: talk ?? number + 2, kind: .team(topic: title), participants: participants, demandID: id, openedBy: origin,
                createdAt: created
            )
            let demand = Demand(
                id: id, number: number, title: title, details: details, origin: origin, priority: priority, assignee: assignee,
                state: state, conversationID: conversation.id, createdAt: created
            )
            let owner = assignee.flatMap { planets[$0] }.map { "responsável \($0)" } ?? "sem responsável"
            opening[conversation.id] = [ConversationMessage(
                conversationID: conversation.id, author: .system,
                text: "Demanda d\(number) aberta · prioridade \(priority.label.lowercased()) · \(owner).", createdAt: created
            )]
            return (demand, conversation)
        }
        let (vague, vagueTalk) = demand(
            1, "Lume cria agentes vagos", "Os agentes que o Lume propõe saem com contexto de três linhas, sem exemplo de trabalho bem feito.",
            by: .user, .high, io, .inProgress, with: [ceres, titan, io]
        )
        let code = Proposal(
            conversationID: vagueTalk.id, demandID: vague.id, author: .agent(io),
            kind: .code(CodeChange(parts: [
                CodePart(
                    agent: io, repository: "orbita-assistente",
                    summary: "Prompt do Lume com a entrevista proposta pela Titã; a validação da ficha passa a exigir os três pontos; o teste do prompt cobre os três casos.",
                    plan: "1. Acrescentar a entrevista (até 4 perguntas) em Prompts/empresa/lume.md.\n2. AgentValidator: avisar quando o contexto não diz o que o agente decide sozinho, não traz exemplo ou repete o cargo.\n3. Testes: um caso por ponto em LumePromptTests e AgentValidatorTests.\n4. Rodar a suíte, fazer o commit e pedir o PR.",
                    testing: "Scripts/test.sh --filter Lume", type: .fix
                ),
                CodePart(
                    agent: titan, repository: "orbita-site",
                    summary: "A página de ajuda passa a explicar a entrevista do Lume e os três pontos que a ficha exige.",
                    plan: "1. Seção nova em ajuda/agentes.md, com um exemplo de ficha boa.\n2. Conferir os links.",
                    testing: "pnpm test", type: .docs
                ),
            ])),
            title: vague.title, detail: "orbita-assistente → branch fix/lume-cria-agentes-vagos\norbita-site → branch docs/lume-cria-agentes-vagos", createdAt: start
        )
        opening[vagueTalk.id]? += [
            ConversationMessage(
                conversationID: vagueTalk.id, author: .agent(ceres), text: "@Titã, olha o prompt do Lume: os agentes que ele cria saem com contexto de três linhas.",
                mentions: [titan], createdAt: step()
            ),
            ConversationMessage(
                conversationID: vagueTalk.id, author: .agent(titan),
                text: "Três problemas: ele não pede um exemplo de trabalho bem feito, não pergunta o que o agente decide sozinho e aceita cargo sem responsabilidade. @Io, a entrevista está no prompt ou no código?",
                mentions: [io], createdAt: step()
            ),
            ConversationMessage(
                conversationID: vagueTalk.id, author: .agent(io),
                text: "No prompt. A ficha só confere o tamanho dos textos. Para exigir os três pontos eu preciso mexer na validação:",
                createdAt: step()
            ),
            ConversationMessage(conversationID: vagueTalk.id, author: .agent(io), text: code.title, proposalID: code.id, createdAt: time),
        ]
        var (budget, budgetTalk) = demand(
            2, "Responder o orçamento da gráfica", "A gráfica pediu a confirmação das medidas até sexta.",
            by: .agent(europa), .urgent, nil, .new, with: [europa]
        )
        // A Europa escuta o grupo da gráfica: a demanda guarda o pedido de onde nasceu.
        budget.quote = DemandQuote(
            messageID: "demo-1", chat: Self.chats[1].id, chatName: Self.chats[1].name, isGroup: true, senderName: "Marina",
            text: "Oi! Preciso que confirmem as medidas do banner até sexta, senão a gráfica não entrega no prazo.",
            sentAt: start.addingTimeInterval(-540)
        )
        let (review, reviewTalk) = demand(
            3, "Revisar o contexto do Io", "", by: .agent(ceres), .normal, titan, .needsYou, with: [ceres, titan]
        )
        let before = agents[2].context
        let after = before + " Teste que falha duas vezes vira pergunta para o Lucas, com a saída do teste."
        let context = Proposal(
            conversationID: reviewTalk.id, demandID: review.id, author: .agent(titan), kind: .editContext(io, before: before, after: after),
            title: "Mudar o contexto de Io", detail: "Contexto: \(before.count) → \(after.count) caracteres", baseVersion: 1, createdAt: start,
            recommendation: "Falhou três vezes neste mês sem ninguém ficar sabendo, e dá para voltar ao contexto de antes."
        )
        opening[reviewTalk.id]? += [
            ConversationMessage(
                conversationID: reviewTalk.id, author: .agent(titan),
                text: "O contexto do Io não diz o que fazer quando o teste falha. Proponho uma linha a mais:", createdAt: step()
            ),
            ConversationMessage(conversationID: reviewTalk.id, author: .agent(titan), text: context.title, proposalID: context.id, createdAt: time),
        ]
        let question = "Vale a mesma linha para os outros agentes que rodam teste, ou só para o Io?"
        let decision = Proposal(
            conversationID: reviewTalk.id, demandID: review.id, author: .agent(titan), kind: .decision(question),
            title: "Decisão", detail: question, createdAt: start
        )
        opening[reviewTalk.id]? += [
            ConversationMessage(conversationID: reviewTalk.id, author: .agent(titan), text: decision.title, proposalID: decision.id, createdAt: step()),
        ]
        let (repositories, repositoriesTalk) = demand(
            4, "Pôr os repositórios no manual", "", by: .lume, .low, ceres, .queued, with: [ceres]
        )
        let (tone, toneTalk) = demand(
            5, "Definir o tom das respostas", "", by: .user, .normal, titan, .done, with: [titan]
        )
        // A que o Órbita aprovou sozinho, com a chave de Propostas ligada na hora.
        let settled = Proposal(
            conversationID: toneTalk.id, demandID: tone.id, author: .agent(titan), kind: .decision("Uso “você”, e não “tu”, em toda resposta da equipe?"),
            title: "Decisão", detail: "Uso “você”, e não “tu”, em toda resposta da equipe?", state: .approved, createdAt: start,
            resolvedAt: start, recommendation: "É como o manual já escreve, e dá para trocar depois.", isAutomatic: true
        )
        opening[toneTalk.id]? += [
            ConversationMessage(conversationID: toneTalk.id, author: .agent(titan), text: settled.title, proposalID: settled.id, createdAt: step()),
        ]
        var (shortcut, shortcutTalk) = demand(
            6, "Corrigir o atalho da busca", "O ⌘K não abre a busca quando o foco está no campo de mensagem.",
            by: .user, .normal, io, .needsYou, with: [io]
        )
        let folder = NSHomeDirectory() + "/Dev/orbita-assistente-io-d6"
        opening[shortcutTalk.id]? += [
            ConversationMessage(
                conversationID: shortcutTalk.id, author: .system,
                text: "Liberação de código para Io: orbita-assistente, na branch fix/corrigir-o-atalho-da-busca (a partir de main), pasta de trabalho \(folder). Sem rede. O merge continua seu.",
                createdAt: step()
            ),
            ConversationMessage(
                conversationID: shortcutTalk.id, author: .system,
                text: "Io trabalhou na pasta de trabalho da d6: 2 criações e edições de arquivo, 4 comandos.", createdAt: step()
            ),
            ConversationMessage(
                conversationID: shortcutTalk.id, author: .agent(io),
                text: "O atalho estava preso ao foco da lista. Passei para a janela e acrescentei o teste do campo de mensagem. A suíte passou; pedi o PR.",
                createdAt: step()
            ),
            ConversationMessage(
                conversationID: shortcutTalk.id, author: .system,
                text: "PR #12 aberto por Io: https://github.com/lucas/orbita-assistente/pull/12\nfix/corrigir-o-atalho-da-busca → main, 1 commit. O merge é seu: revise aqui, em Revisar PR, ou no GitHub.",
                createdAt: step()
            ),
        ]
        shortcut.pullRequests = [PullRequestRef(
            url: "https://github.com/lucas/orbita-assistente/pull/12", number: 12, branch: "fix/corrigir-o-atalho-da-busca",
            repository: "orbita-assistente", checkedAt: time
        )]
        // Uma demanda concluída com o merge feito pelo Órbita e o deploy ainda rodando no GitHub.
        var (pricing, pricingTalk) = demand(
            7, "Publicar a página de preços", "", by: .user, .normal, io, .done, with: [io], talk: 10
        )
        let merged = step()
        opening[pricingTalk.id]? += [
            ConversationMessage(
                conversationID: pricingTalk.id, author: .agent(io),
                text: "Página pronta, com os três planos e o link do checkout. A suíte passou; pedi o PR.", createdAt: step()
            ),
            ConversationMessage(
                conversationID: pricingTalk.id, author: .system,
                text: "PR #4 aberto por Io em site: https://github.com/lucas/site/pull/4\nfeat/publicar-a-pagina-de-precos → main, 1 commit. O merge é seu: revise aqui, em Revisar PR, ou no GitHub.",
                createdAt: step()
            ),
            ConversationMessage(
                conversationID: pricingTalk.id, author: .system,
                text: "O PR #4 (site) foi aceito: merge feito pelo Órbita, com squash. A branch feat/publicar-a-pagina-de-precos saiu do GitHub.", createdAt: merged
            ),
            ConversationMessage(conversationID: pricingTalk.id, author: .agent(io), text: "Merge feito: concluí a d7.", createdAt: step()),
        ]
        pricing.pullRequests = [PullRequestRef(
            url: "https://github.com/lucas/site/pull/4", number: 4, state: .merged, branch: "feat/publicar-a-pagina-de-precos", repository: "site",
            checkedAt: merged, deploy: .init(commit: Self.demoCommit, startedAt: merged, state: .running, runs: [
                .init(name: "Deploy", kind: .workflow, state: .running, url: "https://github.com/lucas/site/actions/runs/1"),
                .init(name: "Vercel", kind: .status, state: .passed, url: "https://vercel.com/lucas/site"),
            ])
        )]
        // Uma conversa sem demanda, que a trava pausou.
        let weekly = Conversation(
            number: 9, kind: .team(topic: "Revisão semanal dos contextos"), state: .paused, participants: [titan, europa],
            openedBy: .agent(titan), agentStreak: Conversation.streakLimit, createdAt: step()
        )
        opening[weekly.id] = [
            ConversationMessage(
                conversationID: weekly.id, author: .agent(titan),
                text: "@Europa, o seu contexto fala de orçamento mas não de prazo. Quer que eu proponha uma linha?", mentions: [europa], createdAt: step()
            ),
            ConversationMessage(
                conversationID: weekly.id, author: .agent(europa),
                text: "@Titã, prazo depende do cliente. Me mostra antes como ficaria?", mentions: [titan], createdAt: step()
            ),
            ConversationMessage(
                conversationID: weekly.id, author: .system,
                text: "Conversa pausada: \(Conversation.streakLimit) mensagens seguidas da equipe sem proposta, mudança de demanda nem mensagem do usuário. A mensagem dele ou o Continuar destrava.",
                createdAt: step()
            ),
        ]
        demands = [vague, budget, review, repositories, tone, shortcut, pricing]
        conversations += [vagueTalk, budgetTalk, reviewTalk, repositoriesTalk, toneTalk, weekly, shortcutTalk, pricingTalk]
        messages.merge(opening) { _, new in new }
        for index in conversations.indices {
            if let last = messages[conversations[index].id]?.last { conversations[index].updatedAt = last.createdAt }
        }
        proposals += [settled, code, context, decision]
        // A Ceres chamou a Titã na conversa da d1 e também trabalha: é o que o cabeçalho do desenho diz.
        calls = [AgentCall(from: ceres, to: titan, conversation: vagueTalk.id)]
        busy = [ceres]
        clock = time
    }

    private func connectorsChanged() -> CompanyResponse {
        let state = ConnectorState(connectors: connectors)
        broadcast(.connectors(state))
        return .connectors(state)
    }

    /// Tira das fichas as rotas da API que `drops` diz; a versão de cada ficha que muda sobe.
    private func tick() -> Date {
        clock.addTimeInterval(45)
        return clock
    }

    // MARK: Avisos

    func updates() -> AsyncStream<CompanyUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: CompanyUpdate.self, bufferingPolicy: .bufferingNewest(100))
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    private func broadcast(_ update: CompanyUpdate) {
        subscribers.values.forEach { $0.yield(update) }
    }

    private func snapshot() -> CompanySnapshot {
        var activity: [AgentID: AgentActivity] = [:]
        for agent in agents {
            let isAnswering = conversations.contains { $0.agent == agent.id && thinking.contains($0.id) } || calls.contains { $0.to == agent.id }
            activity[agent.id] = isAnswering || busy.contains(agent.id) ? .working : .idle
        }
        let summaries = conversations.sorted { $0.updatedAt > $1.updatedAt }.map { conversation in
            let last = messages[conversation.id]?.last
            return ConversationSummary(conversation: conversation, lastAuthor: last?.author, lastText: last.map { String($0.text.prefix(120)) })
        }
        return CompanySnapshot(
            agents: agents, activity: activity, shiftIsOn: shiftIsOn, shiftStart: shiftStart, conversations: summaries,
            proposals: proposals.filter { $0.state == .pending },
            demands: demands.filter(\.state.isOpen).sorted(by: Demand.boardOrder),
            lumeIsThinking: conversations.first.map { thinking.contains($0.id) } ?? false,
            calls: calls.filter { call in agents.contains { $0.id == call.from } && agents.contains { $0.id == call.to } },
            approvesRecommended: approvesRecommended
        )
    }

    /// Quem responde numa conversa de equipe de mentira: quem o texto chama, o responsável da
    /// demanda, ou o primeiro participante.
    private func responder(in conversation: Conversation, to text: String) -> AgentID? {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if let called = agents.first(where: { folded.contains("@" + $0.handle) }) { return called.id }
        if let assignee = demands.first(where: { $0.id == conversation.demandID })?.assignee { return assignee }
        return conversation.participants.first
    }

    private func detail(_ conversation: Conversation) -> ConversationDetail {
        let isThinking = thinking.contains(conversation.id)
        var working: [AgentID] = []
        if isThinking {
            switch conversation.kind {
            case .lume: break
            case .direct(let agent): working = [agent]
            case .team: working = responder(in: conversation, to: messages[conversation.id]?.last?.text ?? "").map { [$0] } ?? []
            }
        }
        return ConversationDetail(
            conversation: conversation, messages: messages[conversation.id] ?? [],
            proposals: proposals.filter { $0.conversationID == conversation.id }, isThinking: isThinking,
            working: working, demand: demands.first { $0.id == conversation.demandID }
        )
    }

    private func nextConversationNumber() -> Int { (conversations.map(\.number).max() ?? 0) + 1 }

    private func append(_ message: ConversationMessage) {
        messages[message.conversationID, default: []].append(message)
        if let index = conversations.firstIndex(where: { $0.id == message.conversationID }) {
            conversations[index].updatedAt = message.createdAt
        }
    }

    private func publish(_ conversation: UUID) {
        if let found = conversations.first(where: { $0.id == conversation }) { broadcast(.conversation(detail(found))) }
        broadcast(.snapshot(snapshot()))
    }

    // MARK: Revisar PR

    /// O commit do merge nos PRs da demonstração.
    static let demoCommit = String(repeating: "c0ffee", count: 7).prefix(40).description

    /// Na demonstração, o deploy depois do merge termina bem pouco depois: o aviso na conversa e a notificação.
    private func finishDeploy(of url: String, in id: UUID) async {
        try? await Task.sleep(for: replyDelay * 16)
        guard let index = demands.firstIndex(where: { $0.id == id }),
              var request = demands[index].pullRequests.first(where: { $0.url == url }), var deploy = request.deploy else { return }
        deploy.runs = deploy.runs.map { var run = $0; run.state = .passed; return run }
        deploy.state = .passed
        deploy.finishedAt = tick()
        request.deploy = deploy
        demands[index].store(request)
        let place = request.repository.isEmpty ? "" : " (\(request.repository))"
        append(ConversationMessage(
            conversationID: demands[index].conversationID, author: .system,
            text: "Deploy do \(request.title)\(place) concluído em 1 min: \(deploy.summary).", createdAt: clock
        ))
        broadcast(.deployFinished(DeployReport(
            demandID: id, conversationID: demands[index].conversationID, demandRef: demands[index].ref,
            demandTitle: demands[index].title, request: request
        )))
        publish(demands[index].conversationID)
    }

    /// O PR #12 da d6 como o painel mostra na demonstração: o atalho que passa da lista para a
    /// janela e o teste novo, com os checks verdes.
    static func review(of request: PullRequestRef, in demand: Demand, by agent: AgentID?, at date: Date) -> PullRequestReview {
        let shell = """
            @@ -112,12 +112,15 @@ struct CompanyShell: View {
                 var body: some View {
                     VStack(spacing: 0) {
                         CompanyHeader(model: model, onSearch: openPalette)
            -            HStack(spacing: 0) {
            -                CompanySidebar(model: model, route: $route)
            -                screen.frame(maxWidth: .infinity, maxHeight: .infinity)
            -                    .onKeyPress(keys: ["k"]) { press in
            -                        press.modifiers.contains(.command) ? openPalette() : .ignored
            -                    }
            -            }
            +            HStack(spacing: 0) {
            +                CompanySidebar(model: model, route: $route)
            +                screen.frame(maxWidth: .infinity, maxHeight: .infinity)
            +            }
                     }
            +        // O ⌘K vale na janela inteira: o campo de mensagem com o foco não segura o atalho.
            +        .background {
            +            Button("Buscar ou comandar", action: openPalette)
            +                .keyboardShortcut("k", modifiers: .command)
            +                .hidden()
            +        }
                     .frame(minWidth: Tokens.Size.windowMin.width, minHeight: Tokens.Size.windowMin.height)
            """
        let tests = """
            @@ -0,0 +1,12 @@
            +import Testing
            +@testable import Orbita
            +
            +@Suite("Atalho da busca")
            +struct ShortcutTests {
            +    @Test("O ⌘K abre a busca com o foco no campo de mensagem")
            +    @MainActor func paletteFromMessageField() async throws {
            +        let shell = try ShellHarness(focus: .messageField)
            +        shell.press("k", modifiers: .command)
            +        #expect(shell.isPaletteOpen)
            +    }
            +}
            """
        return PullRequestReview(
            demandID: demand.id, request: request, title: "Faz o ⌘K abrir a busca de qualquer campo", agent: agent,
            baseBranch: "main", headCommit: "9f2c4e1a7b3d5f60812c4d9e0a1b2c3d4e5f6a7b", commits: 1, additions: 22, deletions: 7,
            changedFiles: 2, checks: PullRequestReview.Checks(passed: 3),
            files: [
                PullRequestReview.File(path: "Sources/Orbita/Company/CompanyShell.swift", additions: 10, deletions: 7, patch: shell),
                PullRequestReview.File(path: "Tests/OrbitaTests/ShortcutTests.swift", additions: 12, deletions: 0, patch: tests),
            ],
            readAt: date
        )
    }

    // MARK: Pedidos

    func handle(_ request: CompanyRequest) -> CompanyResponse {
        switch request {
        case .snapshot:
            return .snapshot(snapshot())
        case .setShift(let isOn):
            shiftIsOn = isOn
            broadcast(.snapshot(snapshot()))
            return .snapshot(snapshot())
        case .setApprovesRecommended(let isOn):
            approvesRecommended = isOn
            broadcast(.snapshot(snapshot()))
            return .snapshot(snapshot())
        case .setShiftStart(let cron):
            shiftStart = cron
            broadcast(.snapshot(snapshot()))
            return .snapshot(snapshot())
        case .lumeConversation:
            return .conversation(detail(conversations[0]))
        case .directConversation(let agent):
            guard agents.contains(where: { $0.id == agent }) else { return .failure(message: "Esse agente não existe mais.") }
            if let existing = conversations.first(where: { $0.agent == agent && $0.isGeneral }) { return .conversation(detail(existing)) }
            let conversation = Conversation(number: nextConversationNumber(), kind: .direct(agent), createdAt: tick())
            conversations.append(conversation)
            broadcast(.snapshot(snapshot()))
            return .conversation(detail(conversation))
        case .openDirectConversation(let agent, let text, let uploads, let files):
            guard agents.contains(where: { $0.id == agent }) else { return .failure(message: "Esse agente não existe mais.") }
            let conversation = Conversation(number: nextConversationNumber(), kind: .direct(agent), createdAt: tick(), isGeneral: false)
            conversations.append(conversation)
            return handle(.send(conversation: conversation.id, text: text, images: uploads, files: files))
        case .renameConversation(let id, let title):
            guard let index = conversations.firstIndex(where: { $0.id == id }) else { return .failure(message: "Essa conversa não existe mais.") }
            let clean = Conversation.normalizedTitle(title)
            guard clean.count <= Conversation.maxTitle else { return .failure(message: "O título passa de \(Conversation.maxTitle) caracteres.") }
            conversations[index].title = clean.isEmpty ? nil : clean
            publish(id)
            return .conversation(detail(conversations[index]))
        case .deleteConversation(let id):
            guard let index = conversations.firstIndex(where: { $0.id == id }) else { return .failure(message: "Essa conversa não existe mais.") }
            messages[id] = []
            proposals.removeAll { $0.conversationID == id && $0.state == .pending }
            thinking.remove(id)
            if conversations[index].isGeneral {
                publish(id)
            } else {
                conversations.remove(at: index)
                messages[id] = nil
                broadcast(.snapshot(snapshot()))
            }
            return .snapshot(snapshot())
        case .conversation(let id):
            guard let conversation = conversations.first(where: { $0.id == id }) else { return .failure(message: "Essa conversa não existe mais.") }
            return .conversation(detail(conversation))
        case .send(let id, let text, let uploads, let files):
            guard let conversation = conversations.first(where: { $0.id == id }) else { return .failure(message: "Essa conversa não existe mais.") }
            let ids = uploads.map { data in
                let id = UUID()
                images[id] = data
                return id
            }
            append(ConversationMessage(conversationID: id, author: .user, text: text, createdAt: tick(), images: ids, files: files))
            if let index = conversations.firstIndex(where: { $0.id == id }) { conversations[index].state = .open }
            thinking.insert(id)
            publish(id)
            Task { await self.reply(in: conversation, to: text) }
            return .conversation(detail(conversation))
        case .openConversation(let topic, let text):
            guard responder(in: Conversation(kind: .team(topic: topic)), to: text) != nil else {
                return .failure(message: "Chame alguém com @nome para abrir a conversa.")
            }
            let conversation = Conversation(number: nextConversationNumber(), kind: .team(topic: topic), openedBy: .user, createdAt: tick())
            conversations.append(conversation)
            append(ConversationMessage(conversationID: conversation.id, author: .user, text: text, createdAt: clock))
            thinking.insert(conversation.id)
            publish(conversation.id)
            Task { await self.reply(in: conversation, to: text) }
            return .conversation(detail(conversation))
        case .resumeConversation(let id):
            guard let index = conversations.firstIndex(where: { $0.id == id }) else { return .failure(message: "Essa conversa não existe mais.") }
            conversations[index].state = .open
            publish(id)
            return .conversation(detail(conversations[index]))
        case .stopConversation(let id):
            guard let conversation = conversations.first(where: { $0.id == id }) else { return .failure(message: "Essa conversa não existe mais.") }
            if thinking.contains(id) {
                let names = detail(conversation).working.compactMap { id in agents.first { $0.id == id }?.planet }
                thinking.remove(id)
                let who = names.isEmpty ? (conversation.kind == .lume ? "a resposta do Lume" : "a resposta") : names.joined(separator: " e ")
                append(ConversationMessage(conversationID: id, author: .system, text: "Você parou \(who).", createdAt: tick()))
            }
            publish(id)
            return .conversation(detail(conversation))
        case .demands:
            return .demands(demands.sorted { $0.number > $1.number })
        case .proposals:
            return .proposals(proposals.reversed())
        case .createDemand(let draft):
            let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return .failure(message: "A demanda precisa de um título.") }
            let id = UUID()
            let conversation = Conversation(
                number: nextConversationNumber(), kind: .team(topic: title), participants: draft.assignee.map { [$0] } ?? [],
                demandID: id, openedBy: .user, createdAt: tick()
            )
            let demand = Demand(
                id: id, number: (demands.map(\.number).max() ?? 0) + 1, title: title, details: draft.details, origin: .user,
                priority: draft.priority, assignee: draft.assignee, conversationID: conversation.id, createdAt: clock
            )
            demands.append(demand)
            conversations.append(conversation)
            append(ConversationMessage(
                conversationID: conversation.id, author: .system,
                text: "Demanda \(demand.ref) aberta pelo usuário · prioridade \(demand.priority.label.lowercased()).", createdAt: clock
            ))
            publish(conversation.id)
            return .conversation(detail(conversation))
        case .updateDemand(let id, let change):
            guard let index = demands.firstIndex(where: { $0.id == id }) else { return .failure(message: "Essa demanda não existe mais.") }
            if let problem = demands[index].apply(change, at: tick()) { return .failure(message: problem) }
            publish(demands[index].conversationID)
            return .snapshot(snapshot())
        case .refreshPullRequest(let id):
            // Na demonstração, conferir os PRs é ver o merge feito.
            guard let index = demands.firstIndex(where: { $0.id == id }), !demands[index].pullRequests.isEmpty else {
                return .failure(message: "Essa demanda não tem PR.")
            }
            for var request in demands[index].openPullRequests {
                request.state = .merged
                request.checkedAt = tick()
                demands[index].store(request)
                append(ConversationMessage(
                    conversationID: demands[index].conversationID, author: .system,
                    text: "O \(request.title) foi aceito no GitHub: o merge está feito.", createdAt: clock
                ))
            }
            publish(demands[index].conversationID)
            guard let conversation = conversations.first(where: { $0.id == demands[index].conversationID }) else {
                return .failure(message: "Essa conversa não existe mais.")
            }
            return .conversation(detail(conversation))
        case .pullRequestReview(let id, let url):
            guard let demand = demands.first(where: { $0.id == id }),
                  let request = demand.pullRequests.first(where: { $0.url == url }) else { return .failure(message: "Esse PR não é desta demanda.") }
            return .pullRequestReview(Self.review(of: request, in: demand, by: demand.assignee, at: tick()))
        case .mergePullRequest(let id, let order):
            // Na demonstração, o merge sai sempre: o PR fica aceito e a conversa ganha o aviso.
            guard let index = demands.firstIndex(where: { $0.id == id }),
                  var request = demands[index].pullRequests.first(where: { $0.url == order.url }) else {
                return .failure(message: "Esse PR não é desta demanda.")
            }
            guard request.state == .open else { return .failure(message: "O merge deste PR já foi feito.") }
            request.state = .merged
            request.checkedAt = tick()
            // O deploy roda um pouco e termina bem, como no GitHub.
            request.deploy = .init(commit: Self.demoCommit, startedAt: clock, state: .running, runs: [
                .init(name: "CI", kind: .workflow, state: .running, url: "https://github.com/lucas/orbita-assistente/actions/runs/2"),
                .init(name: "Vercel", kind: .status, state: .running, url: "https://vercel.com/lucas/orbita-assistente"),
            ])
            demands[index].store(request)
            let demandID = id
            Task { await self.finishDeploy(of: request.url, in: demandID) }
            let place = request.repository.isEmpty ? "" : " (\(request.repository))"
            let branch = order.deletesBranch ? " A branch \(request.branch) saiu do GitHub." : ""
            append(ConversationMessage(
                conversationID: demands[index].conversationID, author: .system,
                text: "O \(request.title)\(place) foi aceito: merge feito pelo Órbita, com \(order.method.label.lowercased()).\(branch)",
                createdAt: clock
            ))
            publish(demands[index].conversationID)
            guard let conversation = conversations.first(where: { $0.id == demands[index].conversationID }) else {
                return .failure(message: "Essa conversa não existe mais.")
            }
            return .conversation(detail(conversation))
        case .whatsappStatus:
            return .whatsapp(whatsapp)
        case .whatsappConnect:
            // Na demonstração não há telefone: a conexão já chega feita.
            whatsapp = WhatsAppStatus(state: .connected, me: "Lucas", lastSyncAt: tick())
            broadcast(.whatsapp(whatsapp))
            return .whatsapp(whatsapp)
        case .whatsappDisconnect:
            whatsapp = WhatsAppStatus(state: .disconnected)
            broadcast(.whatsapp(whatsapp))
            return .whatsapp(whatsapp)
        case .listChats(let query):
            let text = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return .chats(Self.chats.filter { text.isEmpty || $0.name.lowercased().contains(text) })
        case .neverRead:
            return .neverRead(neverRead)
        case .setNeverRead(let chats):
            neverRead = chats
            return .neverRead(neverRead)
        case .privacy:
            return .privacy(privacy)
        case .setPrivacy(let settings):
            privacy = settings
            return .privacy(privacy)
        case .transcription:
            return .transcription(.ready)
        case .clearLumeConversation:
            let lume = conversations[0]
            messages[lume.id] = []
            proposals.removeAll { $0.conversationID == lume.id }
            thinking.remove(lume.id)
            publish(lume.id)
            return .conversation(detail(lume))
        case .answerProposal(let id, let answer):
            guard let index = proposals.firstIndex(where: { $0.id == id }) else { return .failure(message: "Essa proposta não existe mais.") }
            if proposals[index].state == .pending { resolve(index, with: answer) }
            publish(proposals[index].conversationID)
            return conversations.first { $0.id == proposals[index].conversationID }.map { .conversation(detail($0)) } ?? .ok
        case .skills:
            return .skills(SkillsState(packs: packs))
        case .searchSkills(let query):
            let text = query.lowercased()
            return .skillListings(Self.listings.filter { $0.name.contains(text) || $0.source.lowercased().contains(text) })
        case .installSkill(let source, let name):
            guard SkillPack.isSource(source), SkillPack.isTitle(name) else { return .failure(message: "“\(source)@\(name)” não é uma skill.") }
            let folder = name.lowercased().replacingOccurrences(of: " ", with: "-")
            packs.removeAll { $0.name == folder }
            packs.append(SkillPack(
                name: folder, title: name, summary: "Skill de demonstração, instalada de \(source).", source: source,
                commit: "0a1b2c3d4e5f", characters: Self.packText.count, installedAt: tick()
            ))
            packs.sort { $0.name < $1.name }
            broadcast(.skills(SkillsState(packs: packs)))
            return .skills(SkillsState(packs: packs))
        case .updateSkill(let name):
            guard packs.contains(where: { $0.name == name }) else { return .failure(message: "Essa skill não está instalada.") }
            return .skills(SkillsState(packs: packs))
        case .removeSkill(let name):
            packs.removeAll { $0.name == name }
            for index in agents.indices where agents[index].packs.contains(name) {
                agents[index].packs.removeAll { $0 == name }
                agents[index].version += 1
            }
            broadcast(.skills(SkillsState(packs: packs)))
            broadcast(.snapshot(snapshot()))
            return .skills(SkillsState(packs: packs))
        case .image(let id):
            guard let data = images[id] else { return .failure(message: "Essa imagem não existe mais.") }
            return .image(data)
        case .apis:
            return .apis(ApiState(services: apiServices))
        case .saveApi(let incoming):
            let draft = incoming.normalized
            if let problem = draft.problems.first { return .failure(message: problem) }
            let current = apiServices.first { $0.name == draft.name }
            apiServices.removeAll { $0.name == draft.name }
            apiServices.append(ApiService(
                name: draft.name, url: draft.url, keyHeader: draft.keyHeader, keyPrefix: draft.keyPrefix,
                hasKey: draft.key.map { !$0.isEmpty } ?? current?.hasKey ?? false, notes: draft.notes,
                createdAt: current?.createdAt ?? tick()
            ))
            apiServices.sort { $0.name < $1.name }
            broadcast(.apis(ApiState(services: apiServices)))
            return .apis(ApiState(services: apiServices))
        case .removeApi(let name):
            apiServices.removeAll { $0.name == name }
            for index in agents.indices where agents[index].apis.contains(name) {
                agents[index].apis.removeAll { $0 == name }
                agents[index].version += 1
            }
            broadcast(.apis(ApiState(services: apiServices)))
            broadcast(.snapshot(snapshot()))
            return .apis(ApiState(services: apiServices))
        case .connectors:
            return .connectors(ConnectorState(connectors: connectors))
        case .saveConnector(let incoming):
            let draft = incoming.normalized
            if let problem = draft.problems.first { return .failure(message: problem) }
            let current = connectors.first { $0.name == draft.name }
            // Na demonstração nada sai do Mac: o conector com login espera o Entrar, e os outros já entram.
            let isConnected = current?.isConnected ?? (draft.auth != .login)
            connectors.removeAll { $0.name == draft.name }
            connectors.append(Connector(
                name: draft.name, url: draft.url, auth: draft.auth, isConnected: isConnected, tools: isConnected ? Self.connectorTools : [],
                notes: draft.notes, createdAt: current?.createdAt ?? tick()
            ))
            connectors.sort { $0.name < $1.name }
            return connectorsChanged()
        case .connectConnector(let name), .refreshConnector(let name):
            if let index = connectors.firstIndex(where: { $0.name == name }) {
                connectors[index].isConnected = true
                connectors[index].problem = nil
                connectors[index].tools = Self.connectorTools
            }
            return connectorsChanged()
        case .cancelConnectorLogin:
            return connectorsChanged()
        case .removeConnector(let name):
            connectors.removeAll { $0.name == name }
            for index in agents.indices where agents[index].connectors.contains(where: { $0.name == name }) {
                agents[index].connectors.removeAll { $0.name == name }
                agents[index].version += 1
            }
            broadcast(.snapshot(snapshot()))
            return connectorsChanged()
        case .lessons:
            return .lessons(lessons)
        case .saveLesson(let draft):
            let title = Lesson.normalizedTitle(draft.title)
            let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let problem = Lesson.problem(title: title, text: text) { return .failure(message: problem) }
            if let index = lessons.firstIndex(where: { $0.id == draft.id }) {
                lessons[index].title = title
                lessons[index].text = text
                lessons[index].author = .user
                lessons[index].updatedAt = tick()
            } else {
                let number = (lessons.map(\.number).max() ?? 0) + 1
                lessons.insert(Lesson(number: number, title: title, text: text, author: .user, createdAt: tick()), at: 0)
            }
            broadcast(.lessons(lessons))
            return .lessons(lessons)
        case .removeLesson(let id):
            lessons.removeAll { $0.id == id }
            broadcast(.lessons(lessons))
            return .lessons(lessons)
        case .skillText(let name):
            guard let pack = packs.first(where: { $0.name == name }) else { return .failure(message: "Essa skill não está instalada.") }
            // Só a de revisão tem texto escrito; as outras mostram a descrição como guia.
            return .skillText(pack.name == "revisao-de-texto" ? Self.packText : "# \(pack.title)\n\n\(pack.summary)")
        case .updateAgent(let incoming):
            guard let index = agents.firstIndex(where: { $0.id == incoming.id }) else { return .failure(message: "Esse agente não existe mais.") }
            let issues = AgentValidator().validate(incoming, existing: agents, mode: .update, installed: Set(packs.map(\.name)))
            guard issues.isEmpty else { return .invalid(issues) }
            var edited = incoming
            edited.version = agents[index].version + 1
            agents[index] = edited
            broadcast(.snapshot(snapshot()))
            return .snapshot(snapshot())
        case .deleteAgent(let id):
            agents.removeAll { $0.id == id }
            for conversation in conversations where conversation.agent == id { messages[conversation.id] = nil }
            conversations.removeAll { $0.agent == id }
            broadcast(.snapshot(snapshot()))
            return .snapshot(snapshot())
        case .manual:
            return .manual(manual)
        case .updateManual(let text):
            manual = CompanyManual(text: text.trimmingCharacters(in: .whitespacesAndNewlines), updatedAt: tick())
            return .manual(manual)
        case .usage:
            let lines = [UsageReport.Line(account: .lume, tokens: 18_400, calls: 3, costUSD: nil)]
                + agents.enumerated().map { UsageReport.Line(account: $1.id, tokens: 6_200 * ($0 + 1), calls: $0 + 1, costUSD: nil) }
            // Com a reserva em uso, uma parte das chamadas saiu por ela.
            let reserve = claudeCode?.reserve?.inUseUntil == nil ? nil : UsageReport.Reserve(tokens: 42_300, calls: 6, costUSD: 0.84)
            let spent = demands.prefix(4).enumerated().map { index, demand in
                UsageReport.DemandLine(
                    demand: demand.id, number: demand.number, title: demand.title, state: demand.state,
                    tokens: 184_000 / (index + 1), calls: 12 / (index + 1), turns: 9 / (index + 1)
                )
            }
            // Quem revisou código no período mostra também como as revisões terminaram: aqui, a Titã.
            let week = agents.enumerated().map { index, agent in
                let reviews = agent.id == AgentID("tita") || agent.skills.contains(.review)
                return UsageReport.AgentLine(
                    account: agent.id, tokens: 1_240_000 / (index + 1), calls: 104 / (index + 1), turns: 96 / (index + 1),
                    reviews: reviews ? 12 : 0, changes: reviews ? 3 : 0
                )
            }
            return .usage(UsageReport(lines: lines, reserve: reserve, demands: spent, week: week))
        case .claudeCodeStatus, .refreshClaudeCode, .confirmClaudeCodeAuth:
            return .claudeCode(claudeCode)
        case .setClaudeCodeReserve(let profile):
            claudeCode?.reserve = profile.map { ClaudeCodeReserve(profile: $0, isLoggedIn: true) }
            return .claudeCode(claudeCode)
        case .claudeCodeLogin:
            return .ok
        case .kaggleStatus:
            return .kaggle(kaggle)
        case .setKaggle(let draft):
            if let problem = draft.problem(hasToken: kaggle.hasToken) { return .failure(message: problem.localizedDescription) }
            kaggle = KaggleStatus(
                isSelected: kaggle.isSelected, address: KaggleStatus.normalizedAddress(draft.address) ?? "", model: draft.model, hasToken: true,
                health: .online, models: [draft.model], checkedAt: Date()
            )
            return .kaggle(kaggle)
        case .selectEngine(let usesKaggle):
            kaggle.isSelected = usesKaggle
            return .kaggle(kaggle)
        case .checkKaggle:
            kaggle.checkedAt = Date()
            return .kaggle(kaggle)
        case .removeKaggle:
            kaggle = KaggleStatus()
            return .kaggle(kaggle)
        case .planUsageStatus:
            return .planUsage(plan)
        case .planUsageConnect, .planUsageRefresh:
            let preferences = plan.preferences
            plan = Self.planReading(age: 0)
            plan.preferences = preferences
            broadcast(.planUsage(plan))
            return .planUsage(plan)
        case .planUsageDisconnect:
            plan = PlanUsageState(isConnected: false, preferences: plan.preferences)
            broadcast(.planUsage(plan))
            return .planUsage(plan)
        case .setPlanUsagePreferences(let preferences):
            plan.preferences = preferences
            broadcast(.planUsage(plan))
            return .planUsage(plan)
        }
    }

    private func resolve(_ index: Int, with answer: ProposalAnswer) {
        proposals[index].resolvedAt = tick()
        switch answer {
        case .approve:
            break
        case .reject:
            proposals[index].state = .rejected
            return
        case .comment(let text):
            proposals[index].state = .commented
            proposals[index].note = text
            append(ConversationMessage(conversationID: proposals[index].conversationID, author: .user, text: text, createdAt: clock))
            return
        }
        proposals[index].state = .approved
        switch proposals[index].kind {
        case .createAgent(let draft):
            let agent = draft.agent(existing: agents, now: clock)
            if let issue = AgentValidator().validate(agent, existing: agents, mode: .create).first {
                proposals[index].state = .failed
                proposals[index].note = issue.message
            } else {
                agents.append(agent)
            }
        case .editAgent(let id, let draft):
            if let position = agents.firstIndex(where: { $0.id == id }) {
                var edited = draft.applied(to: agents[position])
                edited.version += 1
                agents[position] = edited
            }
        case .editManual(let text):
            manual = CompanyManual(text: text, updatedAt: clock)
        case .editContext(let id, _, let context):
            if let position = agents.firstIndex(where: { $0.id == id }) {
                agents[position].context = context
                agents[position].version += 1
            }
        case .decision, .code:
            break
        }
    }

    /// A resposta pronta: o Lume propõe um agente quando pedem para criar; os agentes respondem
    /// dizendo que são de demonstração.
    private func reply(in conversation: Conversation, to text: String) async {
        try? await Task.sleep(for: replyDelay)
        guard thinking.contains(conversation.id) else { return }
        thinking.remove(conversation.id)
        switch conversation.kind {
        case .lume:
            if text.lowercased().contains("cri") {
                let draft = AgentDraft(
                    planet: "Ganimedes", role: "Pesquisa",
                    context: "Você é o Ganimedes, pesquisador. Recebe uma pergunta, procura, e devolve o que achou em até dez linhas, com a fonte de cada afirmação.",
                    skills: [.web]
                )
                let proposal = Proposal(
                    conversationID: conversation.id, author: .lume, kind: .createAgent(draft), title: "Criar Ganimedes",
                    detail: "Pesquisa · Sonnet 5.5 · Web", createdAt: tick()
                )
                proposals.append(proposal)
                append(ConversationMessage(
                    conversationID: conversation.id, author: .lume,
                    text: "Proponho o Ganimedes, pesquisador. Ele devolve o que achou em até dez linhas, com a fonte.", createdAt: proposal.createdAt
                ))
                append(ConversationMessage(
                    conversationID: conversation.id, author: .lume, text: proposal.title, proposalID: proposal.id, createdAt: proposal.createdAt
                ))
                broadcast(.proposalAdded(proposal))
            } else {
                append(ConversationMessage(
                    conversationID: conversation.id, author: .lume,
                    text: "Esta é a demonstração: aqui eu só mostro como a conversa fica. Peça para criar um agente e eu proponho um.",
                    createdAt: tick()
                ))
            }
        case .direct(let agent):
            let planet = agents.first { $0.id == agent }?.planet ?? agent.rawValue
            // Na demonstração, o título é o começo do pedido; com o Helper, o agente escreve um.
            if let index = conversations.firstIndex(where: { $0.id == conversation.id }), conversations[index].isDirectTopic,
               conversations[index].title == nil {
                conversations[index].title = String(Conversation.normalizedTitle(text).prefix(Conversation.maxTitle))
            }
            append(ConversationMessage(
                conversationID: conversation.id, author: .agent(agent),
                text: "Sou \(planet), na demonstração. Com o Helper no ar, eu respondo de verdade pelo Claude Code.",
                createdAt: tick()
            ))
        case .team:
            if let agent = responder(in: conversation, to: text) {
                append(ConversationMessage(
                    conversationID: conversation.id, author: .agent(agent),
                    text: "Recebi. Na demonstração eu só mostro como a conversa de equipe fica.", createdAt: tick()
                ))
            } else {
                append(ConversationMessage(
                    conversationID: conversation.id, author: .system,
                    text: "Ninguém foi chamado. Use @nome para chamar alguém da equipe.", createdAt: tick()
                ))
            }
        }
        publish(conversation.id)
    }
}
