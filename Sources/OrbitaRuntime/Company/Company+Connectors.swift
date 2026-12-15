import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders

/// Os conectores (`docs/ARCHITECTURE.md`, "Conectores, passo a passo"): servidores MCP, como o do
/// Supabase. O usuário cadastra nos Ajustes, entra com a conta pelo navegador (ou cola uma chave) e
/// marca na ficha os de cada agente, e se por ali ele só consulta ou também muda dados. O agente
/// pede as ferramentas na saída do turno; o Helper confere, chama o servidor e chama o agente de
/// novo, no mesmo turno, com o resultado. O `claude` nunca fala com o servidor, e o modelo nunca vê
/// o login.
extension Company {
    static let unknownConnector = "Esse conector não está cadastrado."
    static let connectorLoginExpired = "O login venceu. Entre de novo."

    func connectorState() -> ConnectorState {
        ConnectorState(connectors: connectors, waiting: connectorLogins.keys.sorted())
    }

    func respondToConnectors(_ request: CompanyRequest) async throws -> CompanyResponse {
        switch request {
        case .connectors:
            return .connectors(connectorState())
        case .saveConnector(let draft):
            return try await saveConnector(draft)
        case .removeConnector(let name):
            return try await removeConnector(name)
        case .connectConnector(let name):
            return try await connectConnector(name)
        case .refreshConnector(let name):
            guard connector(name) != nil else { return .failure(message: Self.unknownConnector) }
            await readTools(of: name)
            return announceConnectors()
        case .cancelConnectorLogin(let name):
            dropConnectorLogin(name)
            return announceConnectors()
        default:
            return .failure(message: "Pedido desconhecido.")
        }
    }

    // MARK: Ajustes

    /// Grava o conector e, se já dá para entrar, lê as ferramentas dele. O login com a conta vale só
    /// para o endereço inteiro em que foi feito, porque o que ele deixa fazer depende da consulta (o
    /// Supabase dá um login que só lê com `read_only`, e um que grava sem ele); a chave, para o
    /// servidor. Mudar isso, ou o jeito de entrar, tira o guardado do Keychain.
    private func saveConnector(_ incoming: ConnectorDraft) async throws -> CompanyResponse {
        let draft = incoming.normalized
        if let problem = draft.problems.first { return .failure(message: problem) }
        let current = connector(draft.name)
        if current == nil, connectors.count >= Connector.maxConnectors {
            return .failure(message: "Já são \(Connector.maxConnectors) conectores. Remova um antes.")
        }
        let keepsSecret = current.map {
            $0.auth == draft.auth && (draft.auth == .login ? $0.url == draft.url : Connector.server(of: $0.url) == Connector.server(of: draft.url))
        } ?? false
        let account = Connector.keychainAccount(draft.name)
        if draft.auth == .key, draft.key == nil, !(keepsSecret && secrets.hasSecret(for: account)) {
            return .failure(message: "Cole a chave de acesso do serviço.")
        }
        dropConnectorLogin(draft.name)
        // Uma renovação em andamento é do servidor de antes: o token dela não pode ir para o novo.
        if !keepsSecret { connectorRefreshes.removeValue(forKey: draft.name)?.cancel() }
        do {
            if let key = draft.key {
                try store(.key(key), for: draft.name)
            } else if !keepsSecret {
                try secrets.setSecret(nil, for: account)
            }
        } catch {
            return .failure(message: "O Keychain não aceitou a mudança: \(Self.text(of: error))")
        }
        // As ferramentas dependem do endereço inteiro: o `read_only` do Supabase vai na consulta.
        let keepsTools = keepsSecret && current?.url == draft.url && draft.key == nil
        var connector = Connector(name: draft.name, url: draft.url, auth: draft.auth, notes: draft.notes, createdAt: current?.createdAt ?? now())
        if keepsTools, let current {
            connector.isConnected = current.isConnected
            connector.problem = current.problem
            connector.tools = current.tools
        }
        try await put(connector)
        if !connector.isConnected, connector.auth != .login || secrets.hasSecret(for: account) { await readTools(of: connector.name) }
        return announceConnectors()
    }

    /// Tira o conector: do banco, das fichas que o marcavam (a versão de cada uma sobe) e do Keychain.
    private func removeConnector(_ name: String) async throws -> CompanyResponse {
        guard connector(name) != nil else { return .failure(message: Self.unknownConnector) }
        dropConnectorLogin(name)
        await beginChange()
        defer { endChange() }
        try await database.connectors.delete(name)
        connectors.removeAll { $0.name == name }
        connectorRefreshes.removeValue(forKey: name)?.cancel()
        var changed = false
        for agent in agents where agent.connectors.contains(where: { $0.name == name }) {
            var edited = agent
            edited.connectors.removeAll { $0.name == name }
            try await store(edited, replacing: agent)
            changed = true
        }
        try? secrets.setSecret(nil, for: Connector.keychainAccount(name))
        let response = announceConnectors()
        if changed { await broadcastSnapshot() }
        return response
    }

    @discardableResult
    func announceConnectors() -> CompanyResponse {
        let state = connectorState()
        broadcast(.connectors(state))
        return .connectors(state)
    }

    func connector(_ name: String) -> Connector? {
        connectors.first { $0.name == name }
    }

    private func put(_ connector: Connector) async throws {
        await beginChange()
        defer { endChange() }
        try await database.connectors.upsert(connector)
        connectors.removeAll { $0.name == connector.name }
        connectors.append(connector)
        connectors.sort { $0.name < $1.name }
    }

    /// Muda o conector como ele está agora; não faz nada se ele saiu ou mudou de endereço enquanto o servidor respondia.
    private func change(_ name: String, at url: String, _ edit: (inout Connector) -> Void) async {
        guard var connector = connector(name), connector.url == url else { return }
        edit(&connector)
        do {
            try await put(connector)
        } catch {
            Self.log.error("Conector não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    // MARK: Entrar

    private func connectConnector(_ name: String) async throws -> CompanyResponse {
        guard let connector = connector(name) else { return .failure(message: Self.unknownConnector) }
        guard connector.auth == .login else {
            await readTools(of: name)
            return announceConnectors()
        }
        guard let url = URL(string: connector.url) else { return .failure(message: Self.unknownConnector) }
        dropConnectorLogin(name)
        let pending: PendingLogin
        do {
            pending = try await inTime { [connectorAuthorizer] in
                let pending = try await connectorAuthorizer.begin(url)
                // O prazo acabou na hora em que a porta abriu: ninguém ia fechá-la.
                guard !Task.isCancelled else {
                    pending.cancel()
                    throw CancellationError()
                }
                return pending
            }
        } catch {
            return .failure(message: Self.connectorProblem(error, of: connector))
        }
        // Ele saiu ou mudou enquanto o servidor respondia.
        guard self.connector(name)?.url == connector.url else {
            pending.cancel()
            return .failure(message: Self.unknownConnector)
        }
        dropConnectorLogin(name)
        let id = UUID()
        connectorLogins[name] = (id, Task { [weak self] in
            let result: Result<ConnectorCredential, any Error>
            do { result = .success(try await pending.finish()) } catch { result = .failure(error) }
            await self?.finishLogin(id, of: connector, with: result)
        }, pending.cancel)
        announceConnectors()
        return .connectorLogin(url: pending.url.absoluteString)
    }

    private func finishLogin(_ id: UUID, of connector: Connector, with result: Result<ConnectorCredential, any Error>) async {
        // O usuário desistiu, começou outro ou mexeu no conector: este não vale mais.
        guard connectorLogins[connector.name]?.id == id else { return }
        connectorLogins[connector.name] = nil
        guard self.connector(connector.name)?.url == connector.url else { return }
        do {
            try store(.login(try result.get()), for: connector.name)
            await readTools(of: connector.name)
        } catch {
            // Um login de antes que ainda vale continua valendo.
            await change(connector.name, at: connector.url) { $0.problem = Self.text(of: error) }
        }
        announceConnectors()
    }

    /// Desiste do login que espera o navegador.
    func dropConnectorLogin(_ name: String) {
        guard let login = connectorLogins.removeValue(forKey: name) else { return }
        login.task.cancel()
        login.cancel()
    }

    /// Faz o trabalho dentro do prazo dos Ajustes: cada pedido ao servidor tem o seu, mas são vários.
    private func inTime<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let limit = connectorSetupTimeout
        return try await withThrowingTaskGroup(of: Value.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .seconds(limit))
                throw McpProblem("o servidor do conector não respondeu a tempo.")
            }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }

    /// Lê as ferramentas do servidor e diz, no conector, se deu.
    private func readTools(of name: String) async {
        guard let connector = connector(name) else { return }
        do {
            let tools = try await inTime { try await self.withConnector(connector) { try await $0.tools() } }
            await change(name, at: connector.url) {
                $0.tools = tools
                $0.isConnected = true
                $0.problem = tools.isEmpty ? "O servidor não oferece nenhuma ferramenta." : nil
            }
        } catch {
            await change(name, at: connector.url) {
                // Sem internet, o que já foi lido continua valendo.
                if (error as? McpProblem)?.needsLogin == true || $0.tools.isEmpty { $0.isConnected = false }
                $0.problem = Self.connectorProblem(error, of: connector)
            }
        }
    }

    private static func connectorProblem(_ error: any Error, of connector: Connector) -> String {
        guard let problem = error as? McpProblem, problem.needsLogin else {
            let text = text(of: error)
            return text.prefix(1).uppercased() + text.dropFirst()
        }
        return switch connector.auth {
        case .login: connectorLoginExpired
        case .key: "O servidor não aceitou a chave. Edite o conector e cole outra."
        case .none: "O servidor pede login. Edite o conector e escolha como entrar."
        }
    }

    // MARK: O login guardado

    private func store(_ secret: ConnectorSecret, for name: String) throws {
        try secrets.setSecret(try OrbitaJSON.encodeString(secret), for: Connector.keychainAccount(name))
    }

    private func secret(of connector: Connector) throws -> ConnectorSecret? {
        do {
            return try secrets.secret(for: connector.keychainAccount).map { try OrbitaJSON.decode(ConnectorSecret.self, from: $0) }
        } catch {
            throw McpProblem("o login de “\(connector.name)” não pôde ser lido do Keychain.")
        }
    }

    /// O token de agora. `refused`: o que o servidor acabou de recusar, que não serve mais.
    private func token(of connector: Connector, refused: String? = nil) async throws -> String? {
        guard connector.auth != .none else { return nil }
        let expired = McpProblem("o login de “\(connector.name)” venceu: o usuário precisa entrar de novo nos Ajustes.", kind: .needsLogin(McpChallenge()))
        switch try secret(of: connector) {
        case nil:
            throw expired
        case .key(let key):
            guard key != refused else { throw expired }
            return key
        case .login(let credential):
            guard credential.accessToken == refused || credential.isExpiring(at: now()) else { return credential.accessToken }
            do {
                return try await renewed(credential, of: connector).accessToken
            } catch let problem as LoginProblem {
                guard problem.isFinal else { throw McpProblem("o login de “\(connector.name)” não pôde ser renovado agora.") }
                throw expired
            }
        }
    }

    /// Renova uma vez só, mesmo com vários agentes pedindo juntos: o servidor troca o token de
    /// renovação a cada uso, e o segundo pedido com o antigo derrubaria o login.
    private func renewed(_ credential: ConnectorCredential, of connector: Connector) async throws -> ConnectorCredential {
        if let running = connectorRefreshes[connector.name] { return try await running.value }
        let task = Task { [connectorAuthorizer] in
            let fresh = try await connectorAuthorizer.refresh(credential)
            // Guardado antes de qualquer um usar: se o Helper cair agora, o antigo já não serve.
            try self.keep(fresh, replacing: credential, of: connector)
            return fresh
        }
        connectorRefreshes[connector.name] = task
        defer { if connectorRefreshes[connector.name] == task { connectorRefreshes[connector.name] = nil } }
        return try await task.value
    }

    private func keep(_ fresh: ConnectorCredential, replacing old: ConnectorCredential, of connector: Connector) throws {
        // O conector saiu, ou o usuário entrou de novo, enquanto o servidor respondia.
        guard self.connector(connector.name)?.url == connector.url, try secret(of: connector) == .login(old) else { return }
        try store(.login(fresh), for: connector.name)
    }

    /// Abre o servidor com o login de agora, faz o trabalho e fecha. Um login recusado é renovado
    /// uma vez, e o trabalho começa de novo: nada do que ele pediu foi aceito.
    private func withConnector<Value: Sendable>(
        _ connector: Connector, _ work: @Sendable (any McpSession) async throws -> Value
    ) async throws -> Value {
        guard let url = URL(string: connector.url) else { throw McpProblem("o endereço de “\(connector.name)” não serve.") }
        let token = try await token(of: connector)
        do {
            return try await Self.run(work, on: McpServer(url: url, token: token), with: mcp)
        } catch let problem as McpProblem where problem.needsLogin && token != nil {
            let fresh = try await self.token(of: connector, refused: token)
            return try await Self.run(work, on: McpServer(url: url, token: fresh), with: mcp)
        }
    }

    private static func run<Value: Sendable>(
        _ work: @Sendable (any McpSession) async throws -> Value, on server: McpServer, with mcp: any McpCalling
    ) async throws -> Value {
        let session = try await mcp.open(server)
        do {
            let value = try await work(session)
            await session.close()
            return value
        } catch {
            await session.close()
            throw error
        }
    }

    // MARK: Ficha

    /// Por que um conector novo da ficha não serve; `nil` quando todos servem: ele precisa estar cadastrado.
    func connectorProblem(in edited: Agent, from current: Agent) -> AgentIssue? {
        for item in edited.connectors where !current.connectors.contains(where: { $0.name == item.name }) && connector(item.name) == nil {
            return AgentIssue(field: "connectors", message: "O conector “\(item.name)” não está cadastrado. Cadastre em Ajustes.")
        }
        return nil
    }

    // MARK: Turno

    /// O que o turno pode com os conectores: `nil` para quem não tem a habilidade. `off` diz por que
    /// eles ficam de fora deste turno.
    func connectorContext(
        for agent: Agent, results: [TurnAssembler.ConnectorUse], round: Int, off: String?
    ) -> TurnAssembler.ConnectorContext? {
        guard agent.skills.contains(.connectors) else { return nil }
        let items = agent.connectors.compactMap { item in
            connector(item.name).map { TurnAssembler.ConnectorContext.Item(connector: $0, canChange: item.canChange) }
        }
        return TurnAssembler.ConnectorContext(items: items, off: off, results: results, roundsLeft: max(0, Self.queryRounds + 1 - round))
    }

    /// Faz os usos de uma rodada, um depois do outro, na ordem pedida. Cada um é conferido antes: o
    /// conector está na ficha, a ferramenta existe, a ficha deixa usá-la e os argumentos servem. O
    /// que não passa volta recusado, com o motivo; os outros seguem.
    func runConnectorCalls(_ calls: [TurnOutput.ConnectorCall], of agent: Agent, off: String?) async -> [TurnAssembler.ConnectorUse] {
        var results: [TurnAssembler.ConnectorUse] = []
        for (index, call) in calls.enumerated() {
            let name = call.connector.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let tool = call.tool.trimmingCharacters(in: .whitespacesAndNewlines)
            let arguments = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            var use = TurnAssembler.ConnectorUse(connector: name, tool: tool, arguments: arguments, result: .refused(""))
            if index >= Self.callsPerRound {
                use.result = .refused("só \(Self.callsPerRound) usos por rodada: este ficou de fora.")
            } else if let off {
                use.result = .refused("neste turno os conectores ficam de fora, porque \(off).")
            } else if Task.isCancelled {
                use.result = .refused("o turno parou antes.")
            } else {
                switch prepared(tool, of: name, arguments: arguments, for: agent) {
                case .failure(let refusal): use.result = .refused(refusal.text)
                case .success(let ready): use.result = await performed(ready)
                }
            }
            results.append(use)
        }
        return results
    }

    private struct ReadyUse {
        var connector: Connector
        var tool: ConnectorTool
        var arguments: Data
    }

    private func prepared(_ tool: String, of name: String, arguments: String, for agent: Agent) -> Result<ReadyUse, McpProblem> {
        guard let item = agent.connectors.first(where: { $0.name == name }), let connector = connector(name) else {
            let names = agent.connectors.map(\.name).filter { self.connector($0) != nil }.joined(separator: ", ")
            return .failure(McpProblem("“\(name)” não é um conector da sua ficha" + (names.isEmpty ? "." : " (\(names)).")))
        }
        guard connector.isConnected else {
            return .failure(McpProblem("“\(name)” não está conectado: o usuário precisa entrar de novo nos Ajustes."))
        }
        guard let found = connector.tool(tool) else {
            return .failure(McpProblem("“\(tool)” não é uma ferramenta de “\(name)”: use as de <conectores>."))
        }
        guard item.canChange || found.isRead else {
            return .failure(McpProblem("“\(tool)” pode mudar dados, e a sua ficha só deixa consultar com “\(name)”."))
        }
        guard arguments.count <= ConnectorLimits.maxArguments else {
            return .failure(McpProblem("os argumentos passam de \(ConnectorLimits.maxArguments) caracteres."))
        }
        let data = Data((arguments.isEmpty ? "{}" : arguments).utf8)
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            return .failure(McpProblem("os argumentos não são um objeto JSON válido."))
        }
        return .success(ReadyUse(connector: connector, tool: found, arguments: data))
    }

    private func performed(_ ready: ReadyUse) async -> TurnAssembler.ConnectorUse.Outcome {
        let connector = ready.connector
        do {
            let reply = try await withConnector(connector) { try await $0.call(ready.tool, arguments: ready.arguments) }
            var text = reply.text
            // O servidor pode devolver o próprio login: ele não chega ao agente.
            if let secret = try? secret(of: connector) {
                for value in Self.values(of: secret) where value.count >= 8 { text = text.replacingOccurrences(of: value, with: "[login]") }
            }
            let isCut = text.count > ConnectorLimits.maxShown
            return .reply(text: isCut ? String(text.prefix(ConnectorLimits.maxShown)) : text, isError: reply.isError, truncated: isCut)
        } catch let problem as McpProblem {
            if problem.needsLogin {
                // Os Ajustes passam a pedir o login; o agente diz ao usuário.
                await change(connector.name, at: connector.url) {
                    $0.isConnected = false
                    $0.problem = Self.connectorProblem(problem, of: connector)
                }
                announceConnectors()
                return .failed("“\(connector.name)” não aceitou o login: o usuário precisa entrar de novo nos Ajustes.")
            }
            return .failed(problem.text)
        } catch {
            return .failed("o uso não terminou.")
        }
    }

    private static func values(of secret: ConnectorSecret) -> [String] {
        switch secret {
        case .key(let key): [key]
        case .login(let credential): [credential.accessToken, credential.refreshToken, credential.client.secret].compactMap { $0 }
        }
    }

    /// O aviso da conversa: o que o agente usou no turno, para o usuário ver.
    static func connectorSummary(_ results: [TurnAssembler.ConnectorUse], by planet: String) -> String {
        let lines = results.map { use -> String in
            let outcome = switch use.result {
            case .reply(_, let isError, _): isError ? "não deu certo" : "feito"
            case .refused(let reason): "recusado: \(PromptText.oneLine(reason, limit: 200))"
            case .failed(let reason): "não terminou: \(PromptText.oneLine(reason, limit: 200))"
            }
            let sent = use.arguments.isEmpty || use.arguments == "{}" ? "" : " com \(PromptText.oneLine(use.arguments, limit: 300))"
            return "- \(use.connector) · \(PromptText.oneLine(use.tool, limit: 128))\(sent) → \(outcome)"
        }
        return "\(planet) usou conectores neste turno:\n" + lines.joined(separator: "\n")
    }
}

/// Sem rede (testes e prévias): nenhum conector é chamado.
struct NoConnectors: McpCalling, ConnectorAuthorizing {
    private static let problem = "esta cópia do Órbita não usa conectores."

    func open(_ server: McpServer) async throws -> any McpSession { throw McpProblem(Self.problem) }
    func begin(_ server: URL) async throws -> PendingLogin { throw LoginProblem(Self.problem) }
    func refresh(_ credential: ConnectorCredential) async throws -> ConnectorCredential { throw LoginProblem(Self.problem) }
}
