import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders

/// As rotas de API (`docs/ARCHITECTURE.md`, "Rotas de API, passo a passo"). O usuário cadastra a
/// API nos Ajustes (o endereço, as rotas e a chave, que vai para o Keychain) e marca na ficha as
/// rotas de cada agente. O agente pede as chamadas na saída do turno; o Helper confere que cada uma
/// é de uma rota marcada, chama com a chave e chama o agente de novo, no mesmo turno, com a resposta.
/// O modelo nunca vê a chave.
extension Company {
    static let unknownApi = "Essa API não está cadastrada."
    /// Chamadas por rodada. As rodadas são as mesmas das consultas ao banco (`queryRounds`).
    static let callsPerRound = 5
    /// Por que as rotas ficam de fora de um turno com mensagens do WhatsApp.
    static let apiOffWithOutside = "ele traz mensagens de fora (WhatsApp)"

    func apiState() -> ApiState {
        ApiState(services: apiServices)
    }

    func respondToApis(_ request: CompanyRequest) async throws -> CompanyResponse {
        switch request {
        case .apis:
            return .apis(apiState())
        case .saveApi(let draft):
            return try await saveApi(draft)
        case .removeApi(let name):
            return try await removeApi(name)
        default:
            return .failure(message: "Pedido desconhecido.")
        }
    }

    // MARK: Ajustes

    /// Grava a API (a chave vai para o Keychain). A rota que saiu, ou mudou de caminho ou de
    /// método, sai junto das fichas que a marcavam.
    private func saveApi(_ incoming: ApiServiceDraft) async throws -> CompanyResponse {
        let draft = incoming.normalized
        if let problem = draft.problems.first { return .failure(message: problem) }
        let current = apiServices.first { $0.name == draft.name }
        if current == nil, apiServices.count >= ApiService.maxServices {
            return .failure(message: "Já são \(ApiService.maxServices) APIs. Remova uma antes.")
        }
        var hasKey = current?.hasKey ?? false
        if let key = draft.key {
            do {
                try secrets.setSecret(key.isEmpty ? nil : key, for: ApiService.keychainAccount(draft.name))
            } catch {
                return .failure(message: "A chave não foi guardada no Keychain: \(Self.text(of: error))")
            }
            hasKey = !key.isEmpty
        }
        let service = ApiService(
            name: draft.name, url: draft.url, keyHeader: draft.keyHeader, keyPrefix: draft.keyPrefix, hasKey: hasKey,
            routes: draft.routes, createdAt: current?.createdAt ?? now()
        )
        await beginChange()
        defer { endChange() }
        try await database.apiServices.upsert(service)
        apiServices.removeAll { $0.name == service.name }
        apiServices.append(service)
        apiServices.sort { $0.name < $1.name }
        let kept = Set(service.routes.map(\.id))
        let changed = try await dropRoutes(of: service.name) { !kept.contains($0.route) }
        return await announceApis(fichasChanged: changed)
    }

    /// Tira a API: do banco, das fichas que marcavam rotas dela (a versão de cada uma sobe, como em
    /// toda mudança do usuário) e a chave do Keychain.
    private func removeApi(_ name: String) async throws -> CompanyResponse {
        guard apiServices.contains(where: { $0.name == name }) else { return .failure(message: Self.unknownApi) }
        await beginChange()
        defer { endChange() }
        try await database.apiServices.delete(name)
        apiServices.removeAll { $0.name == name }
        let changed = try await dropRoutes(of: name) { _ in true }
        try? secrets.setSecret(nil, for: ApiService.keychainAccount(name))
        return await announceApis(fichasChanged: changed)
    }

    /// Tira das fichas as rotas da API que `drops` diz. Devolve se alguma ficha mudou.
    private func dropRoutes(of api: String, where drops: (AgentApiRoute) -> Bool) async throws -> Bool {
        var changed = false
        for agent in agents where agent.apiRoutes.contains(where: { $0.api == api && drops($0) }) {
            var edited = agent
            edited.apiRoutes.removeAll { $0.api == api && drops($0) }
            try await store(edited, replacing: agent)
            changed = true
        }
        return changed
    }

    private func announceApis(fichasChanged: Bool) async -> CompanyResponse {
        let state = apiState()
        broadcast(.apis(state))
        if fichasChanged { await broadcastSnapshot() }
        return .apis(state)
    }

    /// O cabeçalho da chave, lida do Keychain agora; vazio quando a API não pede chave.
    func apiHeaders(of service: ApiService) throws -> (headers: [String: String], key: String?) {
        guard service.hasKey, !service.keyHeader.isEmpty else { return ([:], nil) }
        let key: String?
        do {
            key = try secrets.secret(for: service.keychainAccount)
        } catch {
            throw ApiProblem("a chave de “\(service.name)” não pôde ser lida do Keychain.")
        }
        guard let key, !key.isEmpty else {
            throw ApiProblem("a chave de “\(service.name)” não está mais no Keychain: escreva de novo nos Ajustes.")
        }
        return ([service.keyHeader: service.keyPrefix + key], key)
    }

    // MARK: Ficha

    /// Por que uma rota nova da ficha não serve; `nil` quando todas servem: a API precisa estar
    /// cadastrada e ter a rota.
    func apiProblem(in edited: Agent, from current: Agent) -> AgentIssue? {
        for marked in edited.apiRoutes where !current.apiRoutes.contains(marked) {
            guard let service = apiServices.first(where: { $0.name == marked.api }) else {
                return AgentIssue(field: "apiRoutes", message: "A API “\(marked.api)” não está cadastrada. Cadastre em Ajustes.")
            }
            guard service.route(marked.route) != nil else {
                return AgentIssue(field: "apiRoutes", message: "“\(marked.api)” não tem a rota \(marked.route).")
            }
        }
        return nil
    }

    // MARK: Turno

    /// O que o turno pode com as rotas: `nil` para quem não tem a habilidade. `off` diz por que
    /// elas ficam de fora deste turno.
    func apiContext(for agent: Agent, results: [TurnAssembler.ApiCallResult], round: Int, off: String?) -> TurnAssembler.ApiContext? {
        guard agent.skills.contains(.api) else { return nil }
        let routes = agent.apiRoutes.compactMap { marked -> TurnAssembler.ApiContext.Route? in
            guard let route = apiServices.first(where: { $0.name == marked.api })?.route(marked.route) else { return nil }
            return .init(api: marked.api, route: route)
        }
        return TurnAssembler.ApiContext(routes: routes, off: off, results: results, roundsLeft: max(0, Self.queryRounds + 1 - round))
    }

    /// Faz as chamadas de uma rodada, uma depois da outra, na ordem pedida. Cada uma é conferida
    /// antes: a API e a rota estão na ficha, o caminho é dessa rota, e a consulta e o corpo servem.
    /// A que não passa volta recusada, com o motivo; as outras seguem.
    func runCalls(_ calls: [TurnOutput.Call], of agent: Agent, off: String?) async -> [TurnAssembler.ApiCallResult] {
        var results: [TurnAssembler.ApiCallResult] = []
        for (index, call) in calls.enumerated() {
            let api = call.api.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let path = call.path.trimmingCharacters(in: .whitespacesAndNewlines)
            var query = call.query.trimmingCharacters(in: .whitespacesAndNewlines)
            if query.hasPrefix("?") { query.removeFirst() }
            let body = call.body.trimmingCharacters(in: .whitespacesAndNewlines)
            var result = TurnAssembler.ApiCallResult(api: api, method: call.method, path: path, query: query, body: body, result: .refused(""))
            if index >= Self.callsPerRound {
                result.result = .refused("só \(Self.callsPerRound) chamadas por rodada: esta ficou de fora.")
            } else if let off {
                result.result = .refused("neste turno as rotas ficam de fora, porque \(off).")
            } else {
                switch prepared(call.method, api: api, path: path, query: query, body: body, of: agent) {
                case .failure(let refusal):
                    result.result = .refused(refusal.text)
                case .success(let ready):
                    result.result = await performed(ready)
                }
            }
            results.append(result)
        }
        return results
    }

    /// Uma chamada conferida, pronta para sair, com a chave já no cabeçalho.
    private struct ReadyCall {
        var request: ApiRequest
        /// A chave, para não voltar no texto que o agente lê.
        var key: String?
    }

    private func prepared(
        _ method: ApiMethod, api: String, path: String, query: String, body: String, of agent: Agent
    ) -> Result<ReadyCall, ApiProblem> {
        let marked = agent.apiRoutes.filter { $0.api == api }
        guard let service = apiServices.first(where: { $0.name == api }), !marked.isEmpty else {
            let names = Set(agent.apiRoutes.map(\.api)).sorted().joined(separator: ", ")
            return .failure(ApiProblem("“\(api)” não é uma API da sua ficha" + (names.isEmpty ? "." : " (\(names)).")))
        }
        let route = service.routes.first { route in
            route.method == method && route.matches(path) && marked.contains { $0.route == route.id }
        }
        guard route != nil else {
            return .failure(ApiProblem("\(method.rawValue) \(path) não é de uma rota de “\(api)” marcada na sua ficha."))
        }
        guard query.count <= ApiLimits.maxQuery, query.wholeMatch(of: /[A-Za-z0-9\-._~!$&'()*+,;=:@%\/?]*/) != nil else {
            return .failure(ApiProblem("a consulta tem caractere que não vai numa URL, ou passa de \(ApiLimits.maxQuery) caracteres: use %20 e afins."))
        }
        var data: Data?
        if !body.isEmpty {
            guard method != .get else { return .failure(ApiProblem("uma chamada GET não leva corpo: ponha o que precisa na consulta.")) }
            guard body.count <= ApiLimits.maxBody else {
                return .failure(ApiProblem("o corpo passa de \(ApiLimits.maxBody) caracteres."))
            }
            data = Data(body.utf8)
            guard (try? JSONSerialization.jsonObject(with: data!, options: [.fragmentsAllowed])) != nil else {
                return .failure(ApiProblem("o corpo não é um JSON válido."))
            }
        }
        // O endereço é o da API com o caminho da rota: o host não muda.
        guard let base = URL(string: service.url),
              let url = URL(string: service.url + path + (query.isEmpty ? "" : "?" + query)),
              url.scheme == base.scheme, url.host == base.host, url.port == base.port else {
            return .failure(ApiProblem("o endereço da chamada não ficou no da API."))
        }
        do {
            let (headers, key) = try apiHeaders(of: service)
            return .success(ReadyCall(request: ApiRequest(method: method, url: url, headers: headers, body: data), key: key))
        } catch {
            return .failure((error as? ApiProblem) ?? ApiProblem(Self.text(of: error)))
        }
    }

    private func performed(_ ready: ReadyCall) async -> TurnAssembler.ApiCallResult.Outcome {
        do {
            let response = try await apiCaller.call(ready.request)
            var text = String(data: response.body, encoding: .utf8)
                ?? "(a resposta não é texto: \(response.body.count) bytes)"
            // A API pode devolver a própria chave: ela não chega ao agente.
            if let key = ready.key, key.count >= 4 { text = text.replacingOccurrences(of: key, with: "[chave]") }
            var truncated = response.truncated
            if text.count > ApiLimits.maxShown {
                text = String(text.prefix(ApiLimits.maxShown))
                truncated = true
            }
            return .response(status: response.status, body: text, truncated: truncated)
        } catch {
            return .failed((error as? ApiProblem)?.text ?? Self.text(of: error))
        }
    }

    /// O aviso da conversa: as chamadas que o agente fez no turno, para o usuário ver.
    static func callSummary(_ results: [TurnAssembler.ApiCallResult], by planet: String) -> String {
        let lines = results.map { result -> String in
            let outcome: String
            switch result.result {
            case .response(let status, _, _):
                outcome = "HTTP \(status)" + ((200..<300).contains(status) ? "" : ", não deu certo")
            case .refused(let reason):
                outcome = "recusada: \(PromptText.oneLine(reason, limit: 200))"
            case .failed(let reason):
                outcome = "não foi feita: \(PromptText.oneLine(reason, limit: 200))"
            }
            let sent = result.body.isEmpty ? "" : " com \(PromptText.oneLine(result.body, limit: 200))"
            return "- \(result.api) · \(result.request)\(sent) → \(outcome)"
        }
        return "\(planet) chamou rotas de API neste turno:\n" + lines.joined(separator: "\n")
    }
}

/// Sem rede (testes e prévias): nenhuma chamada sai.
struct NoApiCalls: ApiCalling {
    func call(_ request: ApiRequest) async throws -> ApiResponse {
        throw ApiProblem("esta cópia do Órbita não faz chamadas de API.")
    }
}
