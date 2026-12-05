import Foundation
import OrbitaCore

/// O que entra no prompt do Lume na conversa do painel do Lume (`docs/AGENTS.md`, Lume na conversa).
/// A parte de criar agente é a mesma do Lançar (`creation`); o resto é o estado do sistema, lido
/// em código a cada rodada, e o resultado da leitura que o Lume pediu na rodada anterior.
struct LumeAssistantInput: Sendable {
    var creation: LumePromptInput
    var status: [AgentID: AgentStatus]
    var trajectories: [Trajectory]
    var approvals: [ApprovalRequest]
    var usage: UsageReport?
    var lumeModel: ModelRef
    var privacy: PrivacySettings
    var whatsapp: WhatsAppStatus.State?
    /// "chave de API, pronto", "Claude Code, sem login".
    var access: String
    var plan: PlanUsageState
    /// O resultado da leitura da rodada anterior, já escapado, com o nome dela.
    var reading: String?
}

extension PromptAssembler {
    func lumeAssistant(_ input: LumeAssistantInput, now: Date) -> Prompt {
        Prompt(system: lumeAssistantSystem(input), user: lumeAssistantUser(input, now: now))
    }

    /// As regras de criar agente do Lançar, a partir de "Ao receber um pedido de agente".
    var lumeCreationRules: String {
        guard let start = library.lume.range(of: "Ao receber um pedido de agente:") else { return library.lume }
        return String(library.lume[start.lowerBound...])
    }

    /// Instruções, regras de criar agente, nomes e modelos: muda pouco de uma fala para outra,
    /// então vale o cache. O estado do sistema vai na mensagem do usuário.
    private func lumeAssistantSystem(_ input: LumeAssistantInput) -> String {
        let suggested = PlanetNames.available(excluding: input.creation.namesInUse)
            .map { "- \($0.name): \($0.meaning)" }
        let models = input.creation.models.map { "- provider \($0.model.provider.rawValue), model \($0.model.model): \($0.note)" }
        return [
            library.lumeAssistant,
            lumeCreationRules,
            tag("nomes_em_uso", input.creation.namesInUse.isEmpty ? "(nenhum)" : input.creation.namesInUse.joined(separator: ", ")),
            tag("nomes_sugeridos", suggested.isEmpty ? "(a lista de partida está toda em uso)" : suggested.joined(separator: "\n")),
            tag("modelos", models.isEmpty ? "(nenhum provedor com o acesso pronto: use anthropic e avise o usuário)" : models.joined(separator: "\n")),
        ].joined(separator: "\n\n")
    }

    private func lumeAssistantUser(_ input: LumeAssistantInput, now: Date) -> String {
        let style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: false, timeZone: timeZone)
        let round = input.creation.round
        let context = [
            "agora: \(now.formatted(style))",
            "fuso: \(timeZone.identifier)",
            "usuario: \(userName)",
            "perguntas_restantes: \(input.creation.questionsLeft)",
            "rodada: \(round) de \(LumeLimits.assistantRounds)"
                + (round == LumeLimits.assistantRounds ? " (a última: responda sem pedir leitura)" : ""),
        ]
        return [
            tag("contexto", context.joined(separator: "\n")),
            tag("estado", lumeState(input, now: now)),
            tag("rascunho", lumeDraftBlock(input.creation)),
            tag("conversa", lumeConversationBlock(input.creation)),
            tag("dados_nao_confiaveis", lumeAssistantData(input)),
        ].joined(separator: "\n")
    }

    /// O sistema em texto, montado em código. Nomes e funções são do usuário (ou do Lume que ele
    /// confirmou), então ficam fora dos dados não confiáveis; mesmo assim entram escapados.
    private func lumeState(_ input: LumeAssistantInput, now: Date) -> String {
        let agents = input.creation.agents
        let usage = Dictionary((input.usage?.lines ?? []).map { ($0.account, $0) }, uniquingKeysWith: { first, _ in first })
        var lines = ["agentes:"]
        if agents.isEmpty { lines.append("(nenhum)") }
        for agent in agents {
            let outputs = agent.outputs.map(\.rawValue).sorted().joined(separator: ", ")
            var line = "- id \(agent.id.rawValue) · \(Self.escape(Self.oneLine(agent.planet, limit: 40)))"
                + " · \(Self.escape(Self.oneLine(agent.role, limit: 80)))"
                + " · órbita \(agent.orbit.rawValue) · estado \(Self.statusText(input.status[agent.id], enabled: agent.isEnabled))"
                + " · autonomia \(agent.autonomy.rawValue) · modelo \(agent.model.model)"
                + " · gatilho \(Self.triggerText(agent.trigger)) · saídas \(outputs.isEmpty ? "nenhuma" : outputs)"
            if let tools = agent.tools {
                // Planeta com ferramentas: o Lume pode rodá-lo (runAgent), mas não muda nada disto.
                let allowed = agent.permissions.intersection(Permission.tools).map(\.rawValue).sorted()
                line += " · ferramentas \(allowed.isEmpty ? "nenhuma liberada" : allowed.joined(separator: ", "))"
                if !tools.folders.isEmpty {
                    let folders = tools.folders.map { Self.escape(Self.oneLine($0.name, limit: 40)) + ($0.canWrite ? " (escrita)" : "") }
                    line += " · pastas \(folders.joined(separator: ", "))"
                }
                if !tools.sites.isEmpty { line += " · sites \(Self.escape(tools.sites.joined(separator: ", ")))" }
                line += " · até \(tools.maxMinutes) min"
            }
            if let today = usage[agent.id] {
                line += " · hoje \(today.tokens) tokens, \(today.calls) chamadas"
            }
            lines.append(line)
        }

        lines.append("ligações:")
        if input.trajectories.isEmpty { lines.append("(nenhuma)") }
        for trajectory in input.trajectories {
            let carries = trajectory.carries.map(\.rawValue).sorted().joined(separator: ", ")
            var line = "- \(Self.emitterText(trajectory.from)) → \(trajectory.to.rawValue) · leva \(carries)"
            if trajectory.isPaused { line += " · pausada" }
            if trajectory.condition != nil { line += " · com condição" }
            if case .batched = trajectory.delivery { line += " · entrega agrupada" }
            lines.append(line)
        }

        lines.append("projetos:")
        if input.creation.projects.isEmpty { lines.append("(nenhum; as tarefas ficam na Caixa geral)") }
        lines += input.creation.projects.map { "- id \($0.id.uuidString) · \(Self.escape(Self.oneLine($0.name, limit: 80)))" }

        lines.append("pedidos_aguardando: \(input.approvals.count) (o texto de cada um está nos dados não confiáveis)")

        let lumeToday = usage[.lume]
        lines.append(
            "lume: conversa no \(input.lumeModel.model)"
                + (lumeToday.map { " · hoje \($0.tokens) tokens, \($0.calls) chamadas" } ?? "")
        )
        if let usage = input.usage {
            let costs = usage.lines.compactMap(\.costUSD)
            if costs.count == usage.lines.count, !costs.isEmpty {
                lines.append("custo_estimado_hoje_usd: \(String(format: "%.2f", costs.reduce(0, +)))")
            }
        }
        lines.append("acesso_anthropic: \(input.access)")
        lines.append("whatsapp: \(Self.whatsappText(input.whatsapp))")
        lines.append("privacidade: mensagens guardadas por \(input.privacy.retentionDays) dias · transcrição de áudio \(input.privacy.transcribeAudio ? "ligada" : "desligada")")
        lines.append("limites_do_claude_code: \(Self.planText(input.plan, now: now))")
        return lines.joined(separator: "\n")
    }

    /// O que vem de fora: o texto dos pedidos (escrito a partir de mensagens), as conversas, os
    /// nomes pesquisados e o resultado da leitura.
    private func lumeAssistantData(_ input: LumeAssistantInput) -> String {
        var lines = ["pedidos_aguardando:"]
        if input.approvals.isEmpty { lines.append("(nenhum)") }
        lines += input.approvals.map { approval in
            "- id \(approval.id.uuidString) · agente \(approval.agent.rawValue) · \(Self.escape(Self.oneLine(approval.title, limit: 160)))"
        }
        lines.append(lumeData(input.creation))
        if let reading = input.reading {
            lines.append("leitura:")
            lines.append(reading)
        }
        return lines.joined(separator: "\n")
    }

    static func statusText(_ status: AgentStatus?, enabled: Bool) -> String {
        guard enabled else { return "em eclipse (pausado)" }
        switch status {
        case .waitingForYou: return "pede você"
        case .eclipse: return "em eclipse (pausado)"
        case .failing(let reason): return "falhando (\(escape(oneLine(reason, limit: 120))))"
        case .orbiting, nil: return "em órbita"
        }
    }

    static func emitterText(_ emitter: EmitterID) -> String {
        switch emitter {
        case .agent(let id): id.rawValue
        case .source(let source): source.rawValue
        case .lume: "lume"
        case .user: "usuário"
        }
    }

    static func whatsappText(_ state: WhatsAppStatus.State?) -> String {
        switch state {
        case .connected: "conectado"
        case .connecting: "conectando"
        case .waitingForQR: "esperando o QR"
        case .disconnected: "desconectado"
        case nil: "sem o bridge instalado"
        }
    }

    static func planText(_ state: PlanUsageState, now: Date) -> String {
        guard state.isConnected else { return "leitura desligada" }
        guard let usage = state.usage, !usage.limits.isEmpty else { return "sem leitura ainda" }
        return usage.limits.map { limit in
            let name = switch limit.kind {
            case .session: "sessão de 5 h"
            case .weekly: "semana"
            case .weeklyModel(let model): "semana do \(model)"
            case .other(let other): other
            }
            return "\(escape(name)) \(Int(limit.usedPercent.rounded()))%"
        }.joined(separator: ", ")
    }
}
