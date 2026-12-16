import Foundation
import OrbitaCore

/// A ordem em que o usuário arrumou a equipe na barra lateral. É preferência de tela: fica nas
/// preferências do app, não vai ao Helper e não muda a ordem da equipe nos prompts nem as vagas
/// do céu, que seguem a ordem de criação.
struct TeamOrder: Equatable, Sendable {
    /// Os agentes na ordem escolhida. Vazia: a ordem de criação. Pode trazer quem já saiu da
    /// equipe e não trazer quem chegou depois da última arrumação.
    var ids: [AgentID] = []

    var isCustom: Bool { !ids.isEmpty }

    /// `items` na ordem escolhida: primeiro os que estão em `ids`, nessa ordem; depois os outros
    /// (quem chegou depois), na ordem em que vieram.
    func sorted<Item>(_ items: [Item], by id: (Item) -> AgentID) -> [Item] {
        guard isCustom else { return items }
        let rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let placed = items.compactMap { item in rank[id(item)].map { (rank: $0, item: item) } }
            .sorted { $0.rank < $1.rank }
            .map(\.item)
        return placed + items.filter { rank[id($0)] == nil }
    }

    /// Leva `agent` para a posição `index` de `shown` (a equipe como está na tela) e passa a
    /// guardar a lista inteira. Fora da lista, ou sem sair do lugar, nada muda.
    mutating func move(_ agent: AgentID, to index: Int, in shown: [AgentID]) {
        guard let from = shown.firstIndex(of: agent) else { return }
        var next = shown
        next.remove(at: from)
        next.insert(agent, at: min(max(index, 0), next.count))
        guard next != shown else { return }
        ids = next
    }

    // MARK: O arrasto na barra lateral

    /// A posição em que a linha arrastada cai: `source` mais quantas linhas (`stride` é a altura
    /// de uma, com o espaço) o mouse andou, sem sair da lista.
    static func landing(from source: Int, translation: CGFloat, stride: CGFloat, count: Int) -> Int {
        guard stride > 0, count > 0 else { return source }
        return min(max(source + Int((translation / stride).rounded()), 0), count - 1)
    }

    /// Quanto a linha `index` sai do lugar durante o arrasto: a arrastada segue o mouse, sem
    /// passar das pontas da lista, e as que ficam entre ela e o destino abrem o espaço.
    static func shift(of index: Int, source: Int, target: Int, translation: CGFloat, stride: CGFloat, count: Int) -> CGFloat {
        if index == source { return min(max(translation, -CGFloat(source) * stride), CGFloat(count - 1 - source) * stride) }
        if source < target, (source + 1...target).contains(index) { return -stride }
        if target < source, (target..<source).contains(index) { return stride }
        return 0
    }

    // MARK: Onde fica

    static let defaultsKey = "equipe.ordem"

    /// Cada órbita tem a ordem dela; a original guarda na chave de sempre.
    static func defaultsKey(for orbit: OrbitID) -> String { orbit == .origin ? defaultsKey : "\(defaultsKey).\(orbit.rawValue)" }

    static func load(from defaults: UserDefaults, key: String = defaultsKey) -> TeamOrder {
        TeamOrder(ids: (defaults.stringArray(forKey: key) ?? []).map { AgentID($0) })
    }

    func save(to defaults: UserDefaults, key: String = defaultsKey) {
        if isCustom {
            defaults.set(ids.map(\.rawValue), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
