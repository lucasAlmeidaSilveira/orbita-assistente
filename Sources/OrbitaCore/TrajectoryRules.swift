import Foundation

/// O que cada nó do grafo produz e recebe, e quando uma ligação vale (`CONTRACTS.md` seção 3).
/// O runtime confere com isto antes de gravar; a tela usa o mesmo para acender as entradas.
public struct TrajectoryRules: Sendable {
    public let agents: [AgentManifest]

    public init(agents: [AgentManifest]) {
        self.agents = agents
    }

    private func agent(_ id: AgentID) -> AgentManifest? {
        agents.first { $0.id == id }
    }

    // MARK: Produz e recebe

    /// Tipos que o emissor põe no barramento: a fonte WhatsApp, mensagens; a Claude Code, as
    /// métricas do plano; um agente, as saídas dele.
    public func produces(_ emitter: EmitterID) -> Set<PayloadKind> {
        switch emitter {
        case .source(.whatsapp): [.message]
        case .source(.claudeCode): [.metric]
        case .source: []
        case .agent(let id): agent(id)?.outputs ?? []
        case .lume, .user: []
        }
    }

    /// As condições aceitas numa trajetória que sai da fonte Claude Code: ela publica a cada
    /// leitura, então só segue a leitura que cruza um limiar (fase 7).
    public static let claudeCodeConditions: [ConditionPreset] = [.above90, .above70]

    public static let claudeCodeRefusal =
        "A fonte Claude Code publica a cada leitura: escolha Só quando passar de 70% ou de 90%."

    /// A frase de limiar da trajetória, se ela tem uma ligada.
    public static func threshold(of trajectory: Trajectory) -> ConditionPreset? {
        guard let rule = trajectory.condition, rule.isEnabled, let preset = ConditionPreset(text: rule.text),
              claudeCodeConditions.contains(preset) else { return nil }
        return preset
    }

    /// Tipos que o agente recebe por trajetória: o do gatilho `event(tipo)` e, como dado, mensagens
    /// para quem escuta o WhatsApp (um agente agendado, como a Hypatia, lê as conversas que recebeu).
    public func receives(_ id: AgentID) -> Set<PayloadKind> {
        guard let manifest = agent(id) else { return [] }
        var kinds: Set<PayloadKind> = []
        if case .event(let kind) = manifest.trigger { kinds.insert(kind) }
        if manifest.sources.contains(where: { $0.source == .whatsapp }), manifest.permissions.contains(.readMessages) {
            kinds.insert(.message)
        }
        return kinds
    }

    /// O que uma ligação nova leva: tudo o que a origem produz e o destino recebe.
    public func carries(from emitter: EmitterID, to id: AgentID) -> Set<PayloadKind> {
        produces(emitter).intersection(receives(id))
    }

    /// A trajetória que ligar `emitter` a `id` cria: leva o que `carries(from:to:)` diz. Saindo da
    /// fonte Claude Code, já nasce com "Só quando passar de 90%": a fonte publica a cada leitura, e
    /// sem uma condição de limiar a ligação é recusada. É o que o arraste no Sistema e o ⌘K gravam.
    /// `nil` sem tipo em comum.
    public func newTrajectory(from emitter: EmitterID, to id: AgentID) -> Trajectory? {
        let kinds = carries(from: emitter, to: id)
        guard !kinds.isEmpty else { return nil }
        let condition = emitter == .source(.claudeCode) ? Rule(kind: .condition, text: ConditionPreset.above90.rawValue) : nil
        return Trajectory(from: emitter, to: id, carries: kinds, condition: condition)
    }

    /// As trajetórias que o lançamento cria das fontes de um agente novo, uma por fonte e pela mesma
    /// regra de ligar (`newTrajectory`): do WhatsApp, as mensagens; do Claude Code, as métricas, já
    /// com "Só quando passar de 90%". Fonte sem nada a entregar ao agente fica de fora. `agents`
    /// precisa incluir o agente novo.
    public func sourceTrajectories(for manifest: AgentManifest) -> [Trajectory] {
        Self.sources(of: manifest).compactMap { newTrajectory(from: .source($0), to: manifest.id) }
    }

    // MARK: Conferência

    /// Motivo para recusar a lista de trajetórias, ou `nil` se ela vale.
    ///
    /// Tipo e duplicata só são conferidos nas trajetórias novas ou religadas (origem, destino ou
    /// carga diferentes de uma que já existe com o mesmo id): uma ligação gravada antes destas regras
    /// não trava as outras mudanças. O ciclo é procurado a partir de cada ligação nova.
    public func refusal(for list: [Trajectory], current: [Trajectory]) -> String? {
        for trajectory in list {
            if let missing = missingAgent(trajectory) { return missing }
            // Toda a lista, e não só as novas: mudar a condição não muda a ligação.
            if trajectory.from == .source(.claudeCode), Self.threshold(of: trajectory) == nil { return Self.claudeCodeRefusal }
        }
        let fresh = list.filter { trajectory in
            !current.contains { $0.id == trajectory.id && $0.from == trajectory.from && $0.to == trajectory.to && $0.carries == trajectory.carries }
        }
        for trajectory in fresh {
            if let reason = refusal(for: trajectory) { return reason }
            if list.contains(where: { $0.id != trajectory.id && $0.from == trajectory.from && $0.to == trajectory.to }) {
                return "\(name(of: trajectory.from)) já alimenta \(name(of: trajectory.to))."
            }
        }
        for trajectory in fresh {
            if let path = cycle(through: trajectory, in: list) {
                return "Isso fecharia o ciclo \(path.map { name(of: $0) }.joined(separator: " → ")). Ciclos ficam de fora: um chamaria o outro sem parar."
            }
        }
        return nil
    }

    /// Uma ligação sozinha: agentes que existem, ninguém alimentando a si mesmo e tipos que a
    /// origem produz e o destino recebe.
    public func refusal(for trajectory: Trajectory) -> String? {
        if let missing = missingAgent(trajectory) { return missing }
        if trajectory.from == .agent(trajectory.to) {
            return "Um agente não pode alimentar a si mesmo: “\(name(of: trajectory.to))”."
        }
        let produced = produces(trajectory.from)
        let received = receives(trajectory.to)
        guard !trajectory.carries.isEmpty else { return "A trajetória precisa levar pelo menos um tipo de evento." }
        guard trajectory.carries.isSubset(of: produced.intersection(received)) else {
            return incompatibility(from: trajectory.from, produced: produced, to: trajectory.to, received: received)
        }
        if trajectory.from == .source(.claudeCode), Self.threshold(of: trajectory) == nil { return Self.claudeCodeRefusal }
        return nil
    }

    private func missingAgent(_ trajectory: Trajectory) -> String? {
        if agent(trajectory.to) == nil {
            return "A trajetória aponta para um agente que não existe: “\(trajectory.to.rawValue)”."
        }
        if case .agent(let from) = trajectory.from, agent(from) == nil {
            return "A trajetória parte de um agente que não existe: “\(from.rawValue)”."
        }
        return nil
    }

    private func incompatibility(from: EmitterID, produced: Set<PayloadKind>, to: AgentID, received: Set<PayloadKind>) -> String {
        let origin = produced.isEmpty
            ? "\(name(of: from)) não produz nada que siga adiante"
            : "\(name(of: from)) produz \(Self.list(produced))"
        let destination = received.isEmpty
            ? "\(name(of: to)) não recebe eventos por trajetória"
            : "\(name(of: to)) só recebe \(Self.list(received))"
        return "\(origin); \(destination)."
    }

    /// O caminho de volta ao começo quando a ligação fecha um ciclo entre agentes: [A, B, …, A].
    public func cycle(through trajectory: Trajectory, in list: [Trajectory]) -> [EmitterID]? {
        guard case .agent(let start) = trajectory.from else { return nil }
        var next: [AgentID: [AgentID]] = [:]
        for edge in list {
            if case .agent(let from) = edge.from { next[from, default: []].append(edge.to) }
        }
        // Busca em largura do destino até a origem: o caminho mais curto dá a explicação mais clara.
        var previous: [AgentID: AgentID] = [:]
        var queue = [trajectory.to]
        var seen: Set<AgentID> = [trajectory.to]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            if node == start {
                var path = [start]
                var cursor = start
                while cursor != trajectory.to, let back = previous[cursor] {
                    path.append(back)
                    cursor = back
                }
                return [.agent(start)] + path.reversed().map { .agent($0) }
            }
            for neighbour in next[node] ?? [] where seen.insert(neighbour).inserted {
                previous[neighbour] = node
                queue.append(neighbour)
            }
        }
        return nil
    }

    // MARK: Nomes

    public func name(of emitter: EmitterID) -> String {
        switch emitter {
        case .source(.whatsapp): "WhatsApp"
        case .source(.claudeCode): "Claude Code"
        case .source(.system): "Sistema"
        case .source(let source): source.rawValue
        case .agent(let id): name(of: id)
        case .lume: "Lume"
        case .user: "Você"
        }
    }

    public func name(of id: AgentID) -> String {
        agent(id)?.planet ?? id.rawValue
    }

    /// "alerta", "alerta e tarefa", "mensagem, alerta e tarefa", na ordem de `PayloadKind`.
    public static func list(_ kinds: Set<PayloadKind>) -> String {
        let names = PayloadKind.allCases.filter(kinds.contains).map(\.singularName)
        guard let last = names.last else { return "nada" }
        return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " e " + last
    }
}

// MARK: Manifesto que muda (fase 9)

/// Uma ligação que muda porque o manifesto de um agente mudou: o editor avisa antes de salvar.
public enum TrajectoryChange: Sendable, Hashable {
    case added(Trajectory)
    case removed(Trajectory)
    /// Continua, sem os tipos de `dropped`.
    case narrowed(Trajectory, dropped: Set<PayloadKind>)
}

extension TrajectoryRules {
    /// As ligações depois de o manifesto de um agente mudar de `old` para o que está em `agents`
    /// (`CONTRACTS.md` seção 3). Só mexe quando muda o que o agente recebe, o que ele produz ou as
    /// fontes dele: uma troca de modelo não tira uma ligação gravada antes das regras.
    /// - A fonte tirada leva a ligação que sai dela para o agente.
    /// - A ligação que entra no agente ou sai dele fica só com os tipos que a origem produz e o
    ///   destino recebe agora; sem tipo, sai.
    /// - A fonte nova ganha a ligação do lançamento (`newTrajectory`), se ainda não há uma.
    ///
    /// A ordem da lista se mantém, e as ligações novas vão para o fim.
    public func reconcile(_ list: [Trajectory], changing old: AgentManifest) -> [Trajectory] {
        let id = old.id
        guard let new = agents.first(where: { $0.id == id }) else { return list }
        let before = TrajectoryRules(agents: agents.map { $0.id == id ? old : $0 })
        let oldSources = Self.sources(of: old)
        let newSources = Self.sources(of: new)
        guard Set(oldSources) != Set(newSources)
            || before.receives(id) != receives(id)
            || before.produces(.agent(id)) != produces(.agent(id)) else { return list }

        var result: [Trajectory] = []
        for var trajectory in list {
            guard trajectory.to == id || trajectory.from == .agent(id) else {
                result.append(trajectory)
                continue
            }
            if trajectory.to == id, case .source(let source) = trajectory.from,
               oldSources.contains(source), !newSources.contains(source) { continue }
            trajectory.carries.formIntersection(produces(trajectory.from).intersection(receives(trajectory.to)))
            if !trajectory.carries.isEmpty { result.append(trajectory) }
        }
        for source in newSources where !oldSources.contains(source) {
            guard !result.contains(where: { $0.from == .source(source) && $0.to == id }),
                  let trajectory = newTrajectory(from: .source(source), to: id) else { continue }
            result.append(trajectory)
        }
        return result
    }

    /// O que muda de `current` para `next`, na ordem de `current` e depois as que entram.
    public static func changes(from current: [Trajectory], to next: [Trajectory]) -> [TrajectoryChange] {
        var changes: [TrajectoryChange] = []
        for trajectory in current {
            guard let kept = next.first(where: { $0.id == trajectory.id }) else {
                changes.append(.removed(trajectory))
                continue
            }
            let dropped = trajectory.carries.subtracting(kept.carries)
            if !dropped.isEmpty { changes.append(.narrowed(kept, dropped: dropped)) }
        }
        let known = Set(current.map(\.id))
        changes += next.filter { !known.contains($0.id) }.map { .added($0) }
        return changes
    }

    /// "Entra a ligação WhatsApp → Kepler · mensagem", "Sai a ligação Kepler → Galileo · tarefa",
    /// "A ligação Proxima → Kepler deixa de levar alerta". Os nomes são os de `agents`.
    public func text(for change: TrajectoryChange) -> String {
        switch change {
        case .added(let trajectory):
            "Entra a ligação \(route(of: trajectory)) · \(Self.list(trajectory.carries))"
        case .removed(let trajectory):
            "Sai a ligação \(route(of: trajectory)) · \(Self.list(trajectory.carries))"
        case .narrowed(let trajectory, let dropped):
            "A ligação \(route(of: trajectory)) deixa de levar \(Self.list(dropped))"
        }
    }

    private func route(of trajectory: Trajectory) -> String {
        "\(name(of: trajectory.from)) → \(name(of: trajectory.to))"
    }

    /// As fontes do manifesto, sem repetir, na ordem em que aparecem.
    private static func sources(of manifest: AgentManifest) -> [SourceID] {
        var sources: [SourceID] = []
        for ref in manifest.sources where !sources.contains(ref.source) { sources.append(ref.source) }
        return sources
    }
}

extension PayloadKind {
    /// Nome do tipo no singular, para rótulos e explicações ("alerta · 2").
    public var singularName: String {
        switch self {
        case .message: "mensagem"
        case .task: "tarefa"
        case .alert: "alerta"
        case .metric: "métrica"
        case .summary: "resumo"
        case .codePrompt: "prompt"
        case .tick: "tique"
        case .action: "ação"
        }
    }
}
