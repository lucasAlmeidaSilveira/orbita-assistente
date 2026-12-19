import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import OrbitaCore
import OrbitaDesign
import OrbitaProviders
import OrbitaRuntime
import OrbitaStore
@testable import Orbita

@MainActor
@Suite("Empresa: modelo da janela")
struct CompanyModelTests {
    @Test("As skills chegam com a conexão; buscar, instalar, ler o texto e remover passam pelo Helper, e a falha volta em texto para o cartão")
    func skills() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        #expect(model.skills.packs.map(\.name) == ["relatorio-semanal", "revisao-de-texto"])
        #expect(model.agent(AgentID("tita"))?.packs == ["revisao-de-texto"])

        let found = await model.searchSkills("revisao")
        #expect(found.problem == nil && found.listings.map(\.name) == ["revisao-de-texto", "revisao-de-codigo"])
        #expect(await model.installSkill(source: "orbita-demo/skills", name: "revisao-de-codigo") == nil)
        #expect(model.skills.packs.map(\.name) == ["relatorio-semanal", "revisao-de-codigo", "revisao-de-texto"])
        #expect(await model.installSkill(source: "não é repo", name: "x") == "“não é repo@x” não é uma skill.")
        #expect(model.notice == nil)
        #expect(await model.skillText("revisao-de-texto")?.hasPrefix("# Revisão de texto") == true)
        #expect(await model.skillText("nao-existe") == nil)

        // A ficha só aceita skill instalada.
        var io = try #require(model.agent(AgentID("io")))
        io.packs = ["nao-existe"]
        #expect(await model.update(io).issues.map(\.field) == ["packs"])
        io.packs = ["revisao-de-codigo"]
        #expect(await model.update(io).saved)

        // Removida, ela sai da lista e das fichas.
        #expect(await model.removeSkill("revisao-de-texto") == nil)
        #expect(model.skills.packs.map(\.name) == ["relatorio-semanal", "revisao-de-codigo"])
        await eventually { model.agent(AgentID("tita"))?.packs.isEmpty == true }
        #expect(await model.updateSkill("revisao-de-texto") == "Essa skill não está instalada.")
        model.stop()
    }

    @Test("Na demonstração, a janela conecta, conversa com um agente e aprova uma proposta do Lume")
    func demo() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        #expect(model.agents.map(\.planet) == ["Ceres", "Titã", "Io", "Europa"])
        // A Ceres trabalha e a Titã responde ao chamado dela (o sinal da tela Céu).
        #expect(model.statusLine == "4 NA EQUIPE · 2 TRABALHANDO · 5 PEDEM VOCÊ")
        #expect(model.snapshot.calls.map { [$0.from, $0.to] } == [[AgentID("ceres"), AgentID("tita")]])
        #expect(model.manual.text.hasPrefix("Somos uma equipe pequena"))
        #expect(model.claudeCode??.isReady == true)

        // A conversa direta abre, a mensagem vai e a resposta chega por aviso.
        let direct = try #require(await model.openDirect(AgentID("io")))
        await eventually { model.directChoice(for: AgentID("io")) == .conversation(direct) }
        #expect(await model.send("  Oi.  ", to: direct))
        #expect(model.conversations[direct]?.messages.map(\.text) == ["Oi."])
        await eventually { model.conversations[direct]?.messages.count == 2 }
        #expect(model.conversations[direct]?.isThinking == false)
        #expect(model.conversations[direct]?.messages.last?.author == .agent(AgentID("io")))
        #expect(await model.send("   ", to: direct) == false)

        // A proposta do Lume vira agente com o Aprovar.
        let lume = try #require(await model.openLume())
        let proposal = try #require(model.conversations[lume]?.proposals.first)
        await model.answer(proposal, with: .approve)
        #expect(model.conversations[lume]?.proposal(proposal.id)?.state == .approved)
        // A equipe nova chega pelo aviso do Helper.
        await eventually { model.agents.map(\.planet).contains("Calisto") }
        #expect(!model.snapshot.proposals.contains { $0.id == proposal.id })
        #expect(model.statusLine == "5 NA EQUIPE · 2 TRABALHANDO · 4 PEDEM VOCÊ")

        // A ficha: o Helper devolve o problema, e o que vale é gravado.
        var io = try #require(model.agent(AgentID("io")))
        io.role = ""
        let refused = await model.update(io)
        #expect(refused.saved == false)
        #expect(refused.issues.map(\.field) == ["role"])
        io.role = "Dev"
        #expect(await model.update(io).saved)
        #expect(model.agent(AgentID("io"))?.role == "Dev")

        // Apagado, o agente e a conversa dele saem da janela.
        #expect(await model.delete(AgentID("io")))
        #expect(model.agent(AgentID("io")) == nil)
        #expect(model.directChoice(for: AgentID("io")) == nil)
        #expect(model.conversations[direct] == nil)
        model.stop()
    }

    @Test("Na demonstração, o Parar interrompe quem respondia: a conversa ganha o aviso, e a resposta não chega")
    func stopsReply() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(150)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        let direct = try #require(await model.openDirect(AgentID("io")))
        // Sem ninguém respondendo, o Parar não escreve nada.
        await model.stopReply(in: direct)
        let before = model.conversations[direct]?.messages.count ?? 0
        #expect(await model.send("Oi.", to: direct))
        #expect(model.conversations[direct]?.isThinking == true)
        await model.stopReply(in: direct)
        #expect(model.conversations[direct]?.isThinking == false)
        #expect(model.conversations[direct]?.messages.last?.text == "Você parou Io.")
        #expect(model.stopping.isEmpty)
        try await Task.sleep(for: .milliseconds(250))
        #expect(model.conversations[direct]?.messages.count == before + 2)
        model.stop()
    }

    @Test("Na demonstração, a página do agente lista as conversas diretas, abre uma nova com a primeira mensagem, renomeia e exclui")
    func directTopics() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        let tita = AgentID("tita")
        // A Geral em cima; as de assunto, da mais recente para a mais antiga.
        var list = model.directConversations(of: tita).map(\.conversation)
        #expect(list.map(\.isGeneral) == [true, false, false])
        #expect(list.map(\.title) == [nil, "Cargos da equipe para 2027", nil])
        // Sem escolha, a página abre na que andou por último.
        #expect(model.directChoice(for: tita) == .conversation(list[1].id))

        // A conversa nova só existe depois da primeira mensagem, e fica escolhida.
        model.choose(.new, for: tita)
        #expect(model.directChoice(for: tita) == .new)
        #expect(await model.startDirect(with: tita, text: "   ") == false)
        #expect(await model.startDirect(with: tita, text: "Plano de férias da equipe"))
        guard case .conversation(let created)? = model.directChoice(for: tita) else {
            Issue.record("a conversa nova não ficou escolhida")
            return
        }
        await eventually { model.directConversations(of: tita).count == 4 }
        await eventually { model.conversations[created]?.messages.count == 2 }
        // Na demonstração o título é o começo do pedido; com o Helper, quem dá é o agente.
        await eventually { model.directConversations(of: tita).first { $0.id == created }?.conversation.title == "Plano de férias da equipe" }
        #expect(model.directConversations(of: tita).map(\.id)[1] == created)

        #expect(await model.rename(created, to: "  Férias\n de janeiro "))
        await eventually { model.directConversations(of: tita).first { $0.id == created }?.conversation.title == "Férias de janeiro" }
        #expect(await model.rename(created, to: String(repeating: "a", count: Conversation.maxTitle + 1)) == false)
        #expect(model.notice == "O título passa de \(Conversation.maxTitle) caracteres.")

        // Excluída, ela sai da lista e a página volta para a que andou por último.
        let conversation = try #require(model.directConversations(of: tita).first { $0.id == created }?.conversation)
        await model.deleteConversation(conversation)
        await eventually { model.directConversations(of: tita).count == 3 }
        #expect(model.conversations[created] == nil)
        list = model.directConversations(of: tita).map(\.conversation)
        #expect(model.directChoice(for: tita) == .conversation(list.first { !$0.isGeneral }?.id ?? UUID()))

        // A Geral não sai: só esvazia.
        let general = list[0]
        await model.deleteConversation(general)
        await eventually { model.conversations[general.id]?.messages.isEmpty == true }
        #expect(model.directConversations(of: tita).first?.id == general.id)
        model.stop()
    }

    @Test("Na demonstração, a janela mostra o quadro, cria e muda demanda, comenta proposta, abre conversa de equipe e destrava a pausada")
    func team() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }

        // O quadro vem no retrato, por prioridade; as fechadas, só quando a tela pede.
        #expect(model.snapshot.demands.map(\.ref) == ["d2", "d1", "d3", "d6", "d4"])
        #expect(model.closedDemands.isEmpty)
        await model.loadDemands()
        #expect(model.closedDemands.map(\.ref) == ["d7", "d5"])
        // As do agente: as que são dele e as em que entrou na conversa, as abertas separadas das encerradas.
        #expect(model.demands(of: AgentID("tita")).open.map(\.ref) == ["d1", "d3"])
        #expect(model.demands(of: AgentID("tita")).closed.map(\.ref) == ["d5"])
        #expect(model.demands(of: AgentID("europa")).open.map(\.ref) == ["d2"])
        #expect(model.demands(of: AgentID("europa")).closed.isEmpty)
        #expect(model.snapshot.needsUser(AgentID("io")))
        #expect(model.snapshot.needsUser(AgentID("tita")))
        #expect(!model.snapshot.needsUser(AgentID("ceres")))

        // Demanda nova: ganha conversa e entra no quadro; sem título, o Helper recusa.
        #expect(await model.createDemand(DemandDraft(title: "  ", details: "", priority: .normal, assignee: nil)) == nil)
        #expect(model.notice == "A demanda precisa de um título.")
        let talk = try #require(await model.createDemand(DemandDraft(title: "Trocar o ícone", details: "", priority: .urgent, assignee: AgentID("io"))))
        #expect(model.notice == nil)
        // A conversa já traz a demanda; o quadro novo chega pelo aviso do Helper.
        #expect(model.conversations[talk]?.demand?.title == "Trocar o ícone")
        await eventually { model.snapshot.demands.contains { $0.conversationID == talk } }
        let created = try #require(model.snapshot.demands.first { $0.conversationID == talk })
        #expect(created.ref == "d8")
        #expect(created.state == .queued)
        #expect(model.conversations[talk]?.demand?.id == created.id)
        #expect(model.snapshot.teamConversations.first?.id == talk)

        // Mudar pelo cabeçalho da conversa: o estado sem responsável é recusado com o motivo.
        #expect(await model.updateDemand(created.id, DemandChange(priority: .low, state: .inProgress)))
        #expect(model.snapshot.demand(created.id)?.priority == .low)
        #expect(model.snapshot.demand(created.id)?.state == .inProgress)
        let orphan = try #require(model.snapshot.demands.first { $0.ref == "d2" })
        #expect(await model.updateDemand(orphan.id, DemandChange(state: .inProgress)) == false)
        #expect(model.notice == "Uma demanda em andamento precisa de responsável.")
        #expect(await model.updateDemand(created.id, DemandChange(state: .done)))
        await eventually { model.snapshot.demand(created.id) == nil }
        await model.loadDemands()
        #expect(model.closedDemands.map(\.ref).contains("d8"))

        // Propostas: quatro esperam e uma o Órbita já aprovou sozinho; comentar tira a de decisão da fila e guarda o comentário.
        await model.loadProposals()
        #expect(model.recentProposals.count == 5)
        let decision = try #require(model.snapshot.proposals.first { if case .decision = $0.kind { true } else { false } })
        await model.answer(decision, with: .comment("E a Calisto?"))
        #expect(model.conversations[decision.conversationID]?.proposal(decision.id)?.state == .commented)
        await eventually { !model.snapshot.proposals.contains { $0.id == decision.id } }
        await model.loadProposals()
        let commented = try #require(model.recentProposals.first { $0.id == decision.id })
        #expect(commented.state == .commented)
        #expect(commented.note == "E a Calisto?")

        // Conversa de equipe: sem @ o Helper recusa; com @, abre e quem foi chamado responde.
        #expect(await model.openConversation(topic: "Ícone", text: "Alguém vê isso?") == nil)
        #expect(model.notice == "Chame alguém com @nome para abrir a conversa.")
        let opened = try #require(await model.openConversation(topic: "Ícone", text: "@Io, vê o ícone novo?"))
        #expect(model.conversations[opened]?.conversation.topic == "Ícone")
        await eventually { model.conversations[opened]?.messages.count == 2 }
        #expect(model.conversations[opened]?.messages.last?.author == .agent(AgentID("io")))

        // A pausada pela trava volta com o Continuar.
        let paused = try #require(model.snapshot.teamConversations.first { $0.conversation.state == .paused })
        await model.resume(paused.id)
        #expect(model.conversations[paused.id]?.conversation.state == .open)
        await eventually { !model.snapshot.teamConversations.contains { $0.conversation.state == .paused } }
        model.stop()
    }

    @Test("Sem o Helper, a janela diz que ele está indisponível e nenhuma ação derruba o app")
    func offline() async {
        let model = CompanyModel(client: DeadCompanyClient(), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection != .connecting }
        #expect(model.isConnected == false)
        #expect(model.statusLine == "HELPER INDISPONÍVEL")
        #expect(model.agents.isEmpty)
        #expect(await model.openLume() == nil)
        #expect(model.notice != nil)
        await model.setShift(true)
        #expect(model.snapshot.shiftIsOn == false)
        model.stop()
    }

    @Test("Pelo XPC, a janela fala com a empresa de verdade: expediente, manual e conversa direta")
    func overXPC() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Agent(id: AgentID("tita"), planet: "Titã", role: "Prompts", context: "Você é a Titã."))
        let provider = ScriptedProvider(#"{"messages":[{"conversation":"c1","text":"Oi, Lucas.","mentions":[]}],"memory":{"update":false,"text":""}}"#)
        let helper = try await HelperFixture(database: database, provider: provider)
        let model = CompanyModel(client: HelperFeed(helper.client).client(for: .origin), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        #expect(model.agents.map(\.planet) == ["Titã"])
        #expect(model.snapshot.shiftIsOn == false)

        await model.setShift(true)
        #expect(model.snapshot.shiftIsOn)
        await model.setShiftStart("0 8 * * 1-5")
        #expect(model.snapshot.shiftStart == "0 8 * * 1-5")
        await model.setShiftStart(nil)
        #expect(model.snapshot.shiftStart == nil)
        await model.setApprovesRecommended(true)
        #expect(model.snapshot.approvesRecommended)
        await model.setApprovesRecommended(false)
        #expect(!model.snapshot.approvesRecommended)
        #expect(await model.saveManual("Somos diretos."))
        #expect(model.manual.text == "Somos diretos.")

        let direct = try #require(await model.openDirect(AgentID("tita")))
        #expect(await model.send("Oi.", to: direct))
        await eventually { model.conversations[direct]?.messages.count == 2 && model.conversations[direct]?.isThinking == false }
        #expect(model.conversations[direct]?.messages.last?.text == "Oi, Lucas.")
        // A resposta chega antes de o agente voltar a "em espera": o aviso do estado vem logo depois.
        await eventually { model.activity(of: AgentID("tita")) == .idle }
        #expect(model.activity(of: AgentID("tita")) == .idle)
        #expect(model.snapshot.conversations.first?.lastText == "Oi, Lucas.")

        // Sem o Claude Code nesta montagem, o pedido volta com o motivo, sem derrubar a janela.
        await model.refreshClaudeCode()
        #expect(model.notice == "O Claude Code não está disponível nesta cópia do Órbita.")
        model.stop()
        await helper.stop()
    }

    /// Um PNG de verdade, de uma cor só.
    private static func png(width: Int, height: Int) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.6, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test("Pelo XPC, a imagem anexada vai ao Helper já reduzida, volta para a tela pelo id, e a mensagem só com imagem vale")
    func imagesOverXPC() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Agent(id: AgentID("tita"), planet: "Titã", role: "Prompts", context: "Você é a Titã."))
        let provider = ScriptedProvider(#"{"messages":[{"conversation":"c1","text":"Vi a imagem.","mentions":[]}],"memory":{"update":false,"text":""}}"#)
        let helper = try await HelperFixture(database: database, provider: provider)
        let model = CompanyModel(client: HelperFeed(helper.client).client(for: .origin), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        let direct = try #require(await model.openDirect(AgentID("tita")))

        // O campo reduz antes de mandar; o que não abre como imagem fica de fora, com o motivo.
        let made = await DraftImage.make(from: [try Self.png(width: 4_000, height: 3_000), Data("não sou imagem".utf8)])
        #expect(made.images.count == 1)
        #expect(made.problem == "O arquivo não abre como imagem.")
        let draft = try #require(made.images.first)
        #expect(max(draft.thumbnail.size.width, draft.thumbnail.size.height) <= CGFloat(OrbitaImage.maxSide))

        #expect(await model.send("   ", to: direct) == false)
        #expect(await model.send("", attachments: DraftAttachments(images: [draft]), to: direct))
        await eventually { model.conversations[direct]?.messages.count == 2 && model.conversations[direct]?.isThinking == false }
        let sent = try #require(model.conversations[direct]?.messages.first)
        #expect(sent.text == "" && sent.images.count == 1)
        let id = try #require(sent.images.first)
        // O Helper confere e reduz de novo (é ele quem garante o formato): o tamanho fica o mesmo.
        func pixels(_ data: Data?) -> [Int] {
            guard let data, let rep = NSBitmapImageRep(data: data) else { return [] }
            return [rep.pixelsWide, rep.pixelsHigh]
        }
        #expect(pixels(database.images.data(id)) == pixels(draft.data))
        #expect(pixels(draft.data) == [1_237, 928])
        let shown = try #require(await model.image(id))
        #expect(shown.size.width > 0)
        // A segunda vez vem da memória da janela, mesmo com o Helper fora.
        helper.server.invalidate()
        #expect(await model.image(id) != nil)
        #expect(await model.image(UUID()) == nil)
        model.stop()
        await helper.stop()
    }

    @Test("O campo lê o .md do disco e conferido; imagem vai para reduzir, e o resto fica de fora com o motivo")
    func picksFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-anexos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ name: String, _ data: Data) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
        let picked = DraftAttachments.pick([
            try write("plano.md", Data("# Plano\r\nok".utf8)),
            try write("foto.png", try Self.png(width: 10, height: 10)),
            try write("contrato.pdf", Data("%PDF".utf8)),
            try write("vazio.md", Data()),
            try write("enorme.md", Data(count: OrbitaFile.maxSourceBytes + 1)),
        ])
        #expect(picked.files == [MessageFile(name: "plano.md", text: "# Plano\nok")])
        #expect(picked.images.count == 1)
        #expect(picked.problems == [
            "contrato.pdf: só entram imagens e arquivos .md.",
            "vazio.md: O arquivo está vazio.",
            "enorme.md: O arquivo passa de 100.000 caracteres.",
        ])
    }

    @Test("Pelo XPC, o arquivo .md anexado vai ao Helper e volta com a mensagem; a mensagem só com arquivo vale")
    func filesOverXPC() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Agent(id: AgentID("tita"), planet: "Titã", role: "Prompts", context: "Você é a Titã."))
        let provider = ScriptedProvider(#"{"messages":[{"conversation":"c1","text":"Li o plano.","mentions":[]}],"memory":{"update":false,"text":""}}"#)
        let helper = try await HelperFixture(database: database, provider: provider)
        let model = CompanyModel(client: HelperFeed(helper.client).client(for: .origin), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        let direct = try #require(await model.openDirect(AgentID("tita")))
        let plan = MessageFile(name: "plano.md", text: "# Plano\n- revisar")
        #expect(await model.send(" ", attachments: DraftAttachments(files: [DraftFile(file: plan)]), to: direct))
        await eventually { model.conversations[direct]?.messages.count == 2 && model.conversations[direct]?.isThinking == false }
        let sent = try #require(model.conversations[direct]?.messages.first)
        #expect(sent.text == "" && sent.files == [plan])
        model.stop()
        await helper.stop()
    }

    @Test("Na demonstração, a mensagem com imagem fica na conversa e a imagem volta pelo id")
    func demoImages() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        let direct = try #require(await model.openDirect(AgentID("io")))
        let made = await DraftImage.make(from: [try Self.png(width: 200, height: 100)])
        #expect(await model.send("Olha", attachments: DraftAttachments(images: made.images), to: direct))
        await eventually { model.conversations[direct]?.messages.contains { !$0.images.isEmpty } == true }
        let id = try #require(model.conversations[direct]?.messages.first { !$0.images.isEmpty }?.images.first)
        #expect(await model.image(id) != nil)
        model.stop()
    }

    @Test("Na demonstração, o Io tem o repositório na ficha, a demanda com PR mostra o estado e o Conferir lê de novo; a pasta nova entra com o nome dela")
    func code() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        #expect(model.agent(AgentID("io"))?.repositories.map(\.name) == ["orbita-assistente"])
        #expect(model.snapshot.proposals.contains { if case .code = $0.kind { true } else { false } })
        let demand = try #require(model.snapshot.demands.first { !$0.pullRequests.isEmpty })
        #expect(demand.pullRequests.map(\.state) == [.open])
        await model.refreshPullRequest(demand.id)
        await eventually { model.snapshot.demand(demand.id)?.pullRequests.allSatisfy { $0.state == .merged } == true }
        #expect(model.conversations[demand.conversationID]?.messages.last?.text.contains("PR #12") == true)

        let existing = [AgentRepository(name: "orbita", path: "/a/orbita"), AgentRepository(name: "orbita-2", path: "/b/orbita")]
        #expect(FichaDraft.repositoryName(for: "/Users/x/Dev/loja", among: existing) == "loja")
        #expect(FichaDraft.repositoryName(for: "/c/orbita", among: existing) == "orbita-3")
        model.stop()
    }

    @Test("Na demonstração, a revisão do PR traz o diff, e o merge pelo painel deixa o PR aceito, com o aviso na conversa")
    func reviewAndMerge() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        let demand = try #require(model.snapshot.demands.first { !$0.openPullRequests.isEmpty })
        let request = try #require(demand.openPullRequests.first)

        let read = await model.reviewPullRequest(demand: demand.id, url: request.url)
        let review = try #require(read.review)
        #expect(read.problem == nil && review.blocker == nil && !review.files.isEmpty)
        #expect(await model.reviewPullRequest(demand: demand.id, url: "https://github.com/x/y/pull/1").problem == "Esse PR não é desta demanda.")

        let order = PullRequestMerge(url: request.url, method: .squash, headCommit: review.headCommit, deletesBranch: true)
        #expect(await model.mergePullRequest(demand: demand.id, order) == nil)
        await eventually { model.snapshot.demand(demand.id)?.pullRequests.first?.state == .merged }
        #expect(model.conversations[demand.conversationID]?.messages.contains {
            $0.text == "O PR #12 (orbita-assistente) foi aceito: merge feito pelo Órbita, com squash. A branch fix/corrigir-o-atalho-da-busca saiu do GitHub."
        } == true)
        #expect(await model.mergePullRequest(demand: demand.id, order) == "O merge deste PR já foi feito.")

        // Depois do merge, o deploy roda e termina; o fim chega à conversa e ao `onDeploy` (a notificação).
        var finished: [DeployReport] = []
        model.onDeploy = { finished.append($0) }
        await eventually { model.snapshot.demand(demand.id)?.pullRequests.first?.deploy?.state == .passed }
        await eventually { !finished.isEmpty }
        #expect(finished.first?.request.url == request.url && finished.first?.demandRef == demand.ref)
        #expect(model.conversations[demand.conversationID]?.messages.last?.text
            == "Deploy do PR #12 (orbita-assistente) concluído em 1 min: CI (Actions) e Vercel passaram.")
        model.stop()
    }

    @Test("Os limites do plano chegam pelo modelo da empresa: a leitura a cada conexão, o anel da barra, as preferências e o desconectar")
    func planLimits() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        let plan = PlanUsageModel(link: model)
        plan.start()
        #expect(plan.ringFraction == nil && plan.ringText == nil)
        model.start()
        await eventually { plan.state.isConnected }
        #expect(plan.state.usage?.limit(.session)?.usedPercent == 42)
        #expect(plan.ringFraction == 0.42 && plan.ringText == "42%")
        #expect(CompanyPresentation.menuBarLabel(ring: plan.ringLimit, proposals: 4) == "Órbita, sessão do Claude Code 42 por cento usada, 4 propostas esperam você")
        #expect(CompanyPresentation.menuBarLabel(ring: nil, proposals: 0) == "Órbita")
        #expect(CompanyPresentation.menuBarLabel(ring: nil, proposals: 1) == "Órbita, 1 proposta espera você")

        var preferences = plan.state.preferences
        preferences.ringMetric = .weekly
        preferences.showsPercent = false
        await plan.setPreferences(preferences)
        #expect(plan.state.preferences == preferences)
        #expect(plan.ringFraction == 0.25 && plan.ringText == nil)

        await plan.disconnect()
        #expect(!plan.state.isConnected && plan.ringFraction == nil)
        // Desconectar não esquece as preferências, e conectar traz a leitura de volta.
        await plan.connect()
        #expect(plan.state.isConnected && plan.state.preferences == preferences)
        await plan.refreshNow()
        #expect(plan.notice == nil && plan.isRequesting == false)
        model.stop()
    }

    @Test("Na demonstração, o WhatsApp está conectado, a Europa escuta dois grupos, a busca acha conversas, “Nunca ler” e a privacidade mudam, e a demanda da gráfica guarda o pedido")
    func outside() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected && model.whatsapp.state == .connected }
        #expect(model.agent(AgentID("europa"))?.listen.map(\.name) == ["Grupo da obra", "Clientes · Gráfica"])
        #expect(model.agent(AgentID(planet: "Titã"))?.routine == "0 17 * * 5")
        #expect(model.neverRead.map(\.name) == ["Família", "Mãe"])
        #expect(await model.chats(matching: "obra").map(\.name) == ["Grupo da obra", "João (obra)"])
        #expect(await model.chats(matching: "").count == 5)

        await model.setNeverRead(model.neverRead.filter { $0.name != "Mãe" })
        #expect(model.neverRead.map(\.name) == ["Família"])
        var privacy = model.privacy
        privacy.retentionDays = 14
        #expect(await model.setPrivacy(privacy))
        #expect(model.privacy.retentionDays == 14)
        await model.loadTranscription()
        #expect(model.transcription == .ready)

        let demand = try #require(model.snapshot.demands.first { $0.quote != nil })
        #expect(demand.title == "Responder o orçamento da gráfica")
        #expect(demand.quote?.chatName == "Clientes · Gráfica" && demand.quote?.senderName == "Marina")

        await model.disconnectWhatsApp()
        #expect(model.whatsapp.state == .disconnected)
        await model.connectWhatsApp()
        #expect(model.whatsapp.state == .connected)
        model.stop()
    }
}
